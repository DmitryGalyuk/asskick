import Foundation
import Security

public enum CoralConfig {
    public static let language = "pl"
    public static let country = "PL"
    public static let origin = URL(string: "https://pl.coral.club")!
    public static let applicationToken = "1ec82603-8332-6dd2-9af6-4309c012a93e"
    public static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36"
    public static let acceptLanguage = "en-GB,en-US;q=0.9,en;q=0.8,ru;q=0.7"
    public static let requestTimeout: TimeInterval = 30
    public static let resourceTimeout: TimeInterval = 60
    public static let tokenSafetyMargin: TimeInterval = 60
    public static let tokenIdleTimeout: TimeInterval = 15 * 60
}

public struct CoralCredentials: Equatable {
    public let login: String
    public let password: String

    public init(login: String, password: String) {
        self.login = login
        self.password = password
    }
}

public protocol CoralCredentialsStore {
    func save(login: String, password: String) throws
    func load() throws -> CoralCredentials?
    func delete() throws
}

public enum CoralError: LocalizedError, Equatable {
    case missingCredentials
    case invalidCredentials
    case invalidApplicationToken
    case authFailed
    case unauthorized
    case httpError(statusCode: Int)
    case invalidResponse
    case decodingFailed
    case credentialsStoreFailure

    public var errorDescription: String? {
        switch self {
        case .missingCredentials:
            return "В связке ключей не найдены учётные данные Coral Club."
        case .invalidCredentials:
            return "Не удалось войти в Coral Club: проверьте логин и пароль."
        case .invalidApplicationToken:
            return "Coral Club отклонил идентификатор приложения."
        case .authFailed:
            return "Не удалось авторизоваться в Coral Club."
        case .unauthorized:
            return "Сессия Coral Club недействительна."
        case .httpError(let statusCode):
            return "Coral Club вернул HTTP-ошибку \(statusCode)."
        case .invalidResponse:
            return "Coral Club вернул ответ в неподдерживаемом формате."
        case .decodingFailed:
            return "Не удалось разобрать ответ Coral Club."
        case .credentialsStoreFailure:
            return "Не удалось получить доступ к учётным данным Coral Club в связке ключей."
        }
    }
}

public final class KeychainCoralCredentialsStore: CoralCredentialsStore {
    private let service = "com.galyuk.asskick.coral.credentials"
    private let account = "coral-club"
    private let keychain: SecKeychain

    public init(keychainPath: String = "\(NSHomeDirectory())/Library/Keychains/login.keychain-db") throws {
        var openedKeychain: SecKeychain?
        let status = SecKeychainOpen(keychainPath, &openedKeychain)
        guard status == errSecSuccess, let openedKeychain else {
            throw CoralError.credentialsStoreFailure
        }
        keychain = openedKeychain
    }

    public func save(login: String, password: String) throws {
        let credentials = CoralCredentials(login: login, password: password)
        let data: Data
        do {
            data = try JSONEncoder().encode(CredentialsPayload(credentials: credentials))
        } catch {
            throw CoralError.credentialsStoreFailure
        }

        let query = baseQuery
        let attributes = [kSecValueData as String: data] as CFDictionary
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes)
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw CoralError.credentialsStoreFailure
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        guard SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess else {
            throw CoralError.credentialsStoreFailure
        }
    }

    public func load() throws -> CoralCredentials? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw CoralError.credentialsStoreFailure
        }

        do {
            return try JSONDecoder().decode(CredentialsPayload.self, from: data).credentials
        } catch {
            throw CoralError.credentialsStoreFailure
        }
    }

    public func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CoralError.credentialsStoreFailure
        }
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseKeychain as String: keychain
        ]
    }

    private struct CredentialsPayload: Codable {
        let login: String
        let password: String

        init(credentials: CoralCredentials) {
            login = credentials.login
            password = credentials.password
        }

        var credentials: CoralCredentials {
            CoralCredentials(login: login, password: password)
        }
    }
}

public enum CoralJSON {
    public static func normalize(_ data: Data) throws -> Data {
        guard var text = String(data: data, encoding: .utf8) else {
            throw CoralError.invalidResponse
        }

        let scriptPattern = #"(?is)^\s*<script\b[^>]*>.*?</script\s*>\s*"#
        while let range = text.range(of: scriptPattern, options: .regularExpression) {
            text.removeSubrange(range)
        }

        guard let normalized = text.data(using: .utf8) else {
            throw CoralError.invalidResponse
        }
        do {
            _ = try JSONSerialization.jsonObject(with: normalized, options: [.fragmentsAllowed])
        } catch {
            throw CoralError.invalidResponse
        }
        return normalized
    }
}

public actor CoralSession {
    public typealias Sleeper = (Duration) async throws -> Void

    private struct TokenState {
        let accessToken: String
        let issuedAt: Date
        let hardExpiresAt: Date
        var lastUsedAt: Date

        func isValid(at date: Date, idleTimeout: TimeInterval) -> Bool {
            date < min(hardExpiresAt, lastUsedAt.addingTimeInterval(idleTimeout))
        }
    }

    private struct AuthorizedResponse {
        let data: Data
        let response: HTTPURLResponse
        let token: String
    }

    private typealias AuthenticationResult = (state: TokenState, generation: Int)

    private let configuration: URLSessionConfiguration
    private let credentialsStore: CoralCredentialsStore
    private let now: () -> Date
    private let sleep: Sleeper
    private let session: URLSession

    private var tokenState: TokenState?
    private var authenticationTask: Task<AuthenticationResult, Error>?
    private var generation = 0

    public init(
        configuration: URLSessionConfiguration = .ephemeral,
        credentialsStore: CoralCredentialsStore,
        now: @escaping () -> Date = Date.init,
        sleep: @escaping Sleeper = { try await Task.sleep(for: $0) }
    ) {
        let ephemeralConfiguration = configuration
        ephemeralConfiguration.httpCookieStorage = configuration.httpCookieStorage
            ?? URLSessionConfiguration.ephemeral.httpCookieStorage
        ephemeralConfiguration.httpShouldSetCookies = true
        ephemeralConfiguration.httpCookieAcceptPolicy = .always
        ephemeralConfiguration.timeoutIntervalForRequest = CoralConfig.requestTimeout
        ephemeralConfiguration.timeoutIntervalForResource = CoralConfig.resourceTimeout
        self.configuration = ephemeralConfiguration
        self.credentialsStore = credentialsStore
        self.now = now
        self.sleep = sleep
        session = URLSession(configuration: ephemeralConfiguration)
    }

    public func requestData(
        path: String,
        method: String = "GET",
        queryItems: [URLQueryItem] = [],
        body: Data? = nil,
        headers: [String: String] = [:],
        acceptedStatusCodes: Set<Int> = []
    ) async throws -> (Data, HTTPURLResponse) {
        let result = try await performAuthorizedRequest(
            path: path,
            method: method,
            queryItems: queryItems,
            body: body,
            headers: headers,
            acceptedStatusCodes: acceptedStatusCodes
        )
        return (result.data, result.response)
    }

    public func requestJSON<T: Decodable>(
        _ type: T.Type,
        path: String,
        method: String = "GET",
        queryItems: [URLQueryItem] = [],
        body: Data? = nil,
        headers: [String: String] = [:],
        decoder: JSONDecoder = JSONDecoder()
    ) async throws -> T {
        var result = try await performAuthorizedRequest(
            path: path,
            method: method,
            queryItems: queryItems,
            body: body,
            headers: headers
        )

        for attempt in 0...1 {
            do {
                let normalized = try CoralJSON.normalize(result.data)
                do {
                    return try decoder.decode(type, from: normalized)
                } catch {
                    throw CoralError.decodingFailed
                }
            } catch CoralError.invalidResponse where attempt == 0 {
                _ = try await refreshToken(failingToken: result.token)
                result = try await performAuthorizedRequest(
                    path: path,
                    method: method,
                    queryItems: queryItems,
                    body: body,
                    headers: headers
                )
            }
        }
        throw CoralError.invalidResponse
    }

    public func invalidate() async {
        generation += 1
        tokenState = nil
        authenticationTask?.cancel()
        authenticationTask = nil
        clearCookies()
    }

    private func performAuthorizedRequest(
        path: String,
        method: String,
        queryItems: [URLQueryItem],
        body: Data?,
        headers: [String: String],
        acceptedStatusCodes: Set<Int> = []
    ) async throws -> AuthorizedResponse {
        var token = try await ensureToken().accessToken
        for attempt in 0...1 {
            let request = try makeAPIRequest(
                path: path,
                method: method,
                queryItems: queryItems,
                body: body,
                headers: headers,
                token: token
            )
            let (data, response) = try await sendWithRetry(request, retryLimit: 2)

            if response.statusCode == 401 {
                guard attempt == 0 else {
                    throw CoralError.unauthorized
                }
                token = try await refreshToken(failingToken: token).accessToken
                continue
            }
            guard (200..<300).contains(response.statusCode)
                    || acceptedStatusCodes.contains(response.statusCode) else {
                throw CoralError.httpError(statusCode: response.statusCode)
            }

            if tokenState?.accessToken == token {
                tokenState?.lastUsedAt = now()
            }
            return AuthorizedResponse(data: data, response: response, token: token)
        }
        throw CoralError.unauthorized
    }

    private func ensureToken() async throws -> TokenState {
        while true {
            if let tokenState, tokenState.isValid(at: now(), idleTimeout: CoralConfig.tokenIdleTimeout) {
                return tokenState
            }

            if let authenticationTask {
                let authenticated = try await authenticationTask.value
                if generation == authenticated.generation {
                    tokenState = authenticated.state
                    self.authenticationTask = nil
                    return authenticated.state
                }
                continue
            }

            let currentGeneration = generation
            clearCookies()
            let task = Task {
                try await self.authenticate(generation: currentGeneration)
            }
            authenticationTask = task
            do {
                let authenticated = try await task.value
                if generation == currentGeneration {
                    tokenState = authenticated.state
                    authenticationTask = nil
                    return authenticated.state
                }
            } catch {
                if generation == currentGeneration {
                    authenticationTask = nil
                }
                throw error
            }
        }
    }

    private func refreshToken(failingToken: String) async throws -> TokenState {
        if let tokenState,
           tokenState.accessToken != failingToken,
           tokenState.isValid(at: now(), idleTimeout: CoralConfig.tokenIdleTimeout) {
            return tokenState
        }
        if tokenState?.accessToken == failingToken {
            tokenState = nil
            generation += 1
            clearCookies()
        }
        return try await ensureToken()
    }

    private func authenticate(generation: Int) async throws -> (state: TokenState, generation: Int) {
        guard let credentials = try credentialsStore.load() else {
            throw CoralError.missingCredentials
        }

        var warmup = try makeRequest(path: "/", method: "GET")
        warmup.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        let (_, warmupResponse) = try await sendWithRetry(warmup, retryLimit: 2)
        try requireSuccess(warmupResponse)

        let loginBody = try JSONSerialization.data(
            withJSONObject: ["login": credentials.login, "password": credentials.password],
            options: [.sortedKeys]
        )
        var loginRequest = try makeRequest(path: "/ajax/modalAuth.php", method: "POST")
        loginRequest.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        loginRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        loginRequest.setValue(CoralConfig.origin.absoluteString, forHTTPHeaderField: "Origin")
        loginRequest.setValue(CoralConfig.origin.appendingPathComponent("/").absoluteString, forHTTPHeaderField: "Referer")
        loginRequest.setValue("u=1, i", forHTTPHeaderField: "Priority")
        loginRequest.httpBody = loginBody
        let (loginData, loginResponse) = try await sendWithRetry(
            loginRequest,
            retryLimit: 1,
            isLoginRequest: true
        )
        let loginObject: [String: Any]?
        do {
            loginObject = try parseJSONObject(loginData)
        } catch {
            guard !(200..<300).contains(loginResponse.statusCode) else {
                throw error
            }
            loginObject = nil
        }
        if loginObject?["TYPE"] as? String == "ERROR" {
            throw CoralError.invalidCredentials
        }
        try requireSuccess(loginResponse)
        guard loginObject?["ACTION"] as? String == "reload" else {
            throw CoralError.authFailed
        }

        let exchangeBody = try JSONSerialization.data(withJSONObject: [
            "language": CoralConfig.language,
            "applicationToken": CoralConfig.applicationToken,
            "country": CoralConfig.country
        ], options: [.sortedKeys])
        var exchangeRequest = try makeRequest(path: "/restApi/proxyCC4/auth/session", method: "POST")
        exchangeRequest.setValue("*/*", forHTTPHeaderField: "Accept")
        exchangeRequest.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        exchangeRequest.setValue(CoralConfig.origin.absoluteString, forHTTPHeaderField: "Origin")
        exchangeRequest.setValue(CoralConfig.origin.appendingPathComponent("/").absoluteString, forHTTPHeaderField: "Referer")
        exchangeRequest.setValue("u=1, i", forHTTPHeaderField: "Priority")
        exchangeRequest.httpBody = exchangeBody
        let (exchangeData, exchangeResponse) = try await sendWithRetry(exchangeRequest, retryLimit: 2)
        if [401, 403, 422].contains(exchangeResponse.statusCode) {
            throw CoralError.invalidApplicationToken
        }
        try requireSuccess(exchangeResponse)

        let exchangeObject = try parseJSONObject(exchangeData)
        guard exchangeObject["success"] as? Bool == true,
              let data = exchangeObject["data"] as? [String: Any],
              let accessToken = data["access_token"] as? String,
              !accessToken.isEmpty else {
            throw CoralError.authFailed
        }

        let issuedAt = now()
        let expiresIn = data["expires_in"] as? TimeInterval ?? 0
        let ttl = expiresIn > 0 ? expiresIn : jwtLifetime(accessToken) ?? 15 * 60
        let hardExpiresAt = issuedAt.addingTimeInterval(ttl - CoralConfig.tokenSafetyMargin)
        AppLog.info("Coral authentication completed", category: .sync)
        return (
            TokenState(
                accessToken: accessToken,
                issuedAt: issuedAt,
                hardExpiresAt: hardExpiresAt,
                lastUsedAt: issuedAt
            ),
            generation
        )
    }

    private func sendWithRetry(
        _ request: URLRequest,
        retryLimit: Int,
        isLoginRequest: Bool = false
    ) async throws -> (Data, HTTPURLResponse) {
        var retry = 0
        while true {
            do {
                let (data, response) = try await session.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse else {
                    throw CoralError.invalidResponse
                }
                let isRetryableStatus = isLoginRequest
                    ? (500..<600).contains(httpResponse.statusCode)
                    : [429, 502, 503, 504].contains(httpResponse.statusCode)
                if isRetryableStatus, retry < retryLimit {
                    retry += 1
                    AppLog.warning("Coral transport retry \(retry) after HTTP \(httpResponse.statusCode)", category: .sync)
                    try await sleep(backoff(forRetry: retry))
                    continue
                }
                return (data, httpResponse)
            } catch {
                guard retry < retryLimit, isRetryableNetworkError(error) else {
                    AppLog.error("Coral transport failed: \(String(describing: type(of: error)))", category: .sync)
                    throw error
                }
                retry += 1
                AppLog.warning("Coral transport retry \(retry) after network error", category: .sync)
                try await sleep(backoff(forRetry: retry))
            }
        }
    }

    private func isRetryableNetworkError(_ error: Error) -> Bool {
        let code = (error as? URLError)?.code
            ?? URLError.Code(rawValue: (error as NSError).code)
        let supportedCodes: Set<URLError.Code> = [
            .timedOut,
            .networkConnectionLost,
            .cannotConnectToHost,
            .dnsLookupFailed
        ]
        return supportedCodes.contains(code)
    }

    private func backoff(forRetry retry: Int) -> Duration {
        let baseSeconds = retry == 1 ? 1.0 : 3.0
        return .milliseconds(Int((baseSeconds + Double.random(in: 0...0.25)) * 1_000))
    }

    private func makeAPIRequest(
        path: String,
        method: String,
        queryItems: [URLQueryItem],
        body: Data?,
        headers: [String: String],
        token: String
    ) throws -> URLRequest {
        var request = try makeRequest(path: path, method: method, queryItems: queryItems)
        request.httpBody = body
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        if body != nil {
            request.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func makeRequest(
        path: String,
        method: String,
        queryItems: [URLQueryItem] = []
    ) throws -> URLRequest {
        guard var components = URLComponents(url: CoralConfig.origin, resolvingAgainstBaseURL: false) else {
            throw CoralError.invalidResponse
        }
        components.path = path.hasPrefix("/") ? path : "/\(path)"
        if !queryItems.isEmpty {
            components.queryItems = (components.queryItems ?? []) + queryItems
        }
        guard let finalURL = components.url else {
            throw CoralError.invalidResponse
        }

        var request = URLRequest(url: finalURL)
        request.httpMethod = method
        request.setValue(CoralConfig.acceptLanguage, forHTTPHeaderField: "Accept-Language")
        request.setValue(CoralConfig.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("u=1, i", forHTTPHeaderField: "Priority")
        if path != "/" {
            request.setValue(CoralConfig.origin.absoluteString, forHTTPHeaderField: "Origin")
            request.setValue(CoralConfig.origin.appendingPathComponent("/").absoluteString, forHTTPHeaderField: "Referer")
        }
        return request
    }

    private func parseJSONObject(_ data: Data) throws -> [String: Any] {
        let normalized = try CoralJSON.normalize(data)
        guard let object = try JSONSerialization.jsonObject(with: normalized) as? [String: Any] else {
            throw CoralError.invalidResponse
        }
        return object
    }

    private func requireSuccess(_ response: HTTPURLResponse) throws {
        guard (200..<300).contains(response.statusCode) else {
            throw CoralError.httpError(statusCode: response.statusCode)
        }
    }

    private func jwtLifetime(_ token: String) -> TimeInterval? {
        let segments = token.split(separator: ".")
        guard segments.count > 1 else {
            return nil
        }
        var payload = String(segments[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let expiry = claims["exp"] as? TimeInterval,
              let issued = claims["iat"] as? TimeInterval,
              expiry > issued else {
            return nil
        }
        return expiry - issued
    }

    private func clearCookies() {
        guard let cookieStorage = configuration.httpCookieStorage else {
            return
        }
        for cookie in cookieStorage.cookies ?? [] {
            cookieStorage.deleteCookie(cookie)
        }
    }
}

