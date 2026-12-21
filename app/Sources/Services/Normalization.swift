import Foundation

enum SocialPlatform: String, CaseIterable, Identifiable {
    case telegram
    case instagram
    case tiktok
    case linkedin
    case facebook

    var id: String { rawValue }

    var title: String {
        switch self {
        case .telegram: return "Telegram"
        case .instagram: return "Instagram"
        case .tiktok: return "TikTok"
        case .linkedin: return "LinkedIn"
        case .facebook: return "Facebook"
        }
    }
}

enum SocialHandleNormalizer {
    static func parseURL(_ raw: String) -> (platform: SocialPlatform, handle: String)? {
        guard let components = urlComponents(from: raw),
              let host = components.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")),
              let platform = platform(forHost: host),
              let handle = extractHandle(from: components, for: platform) else {
            return nil
        }
        return (platform, handle)
    }

    static func normalize(_ raw: String, for platform: SocialPlatform) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }

        if let parsed = parseURL(value) {
            guard parsed.platform == platform else { return nil }
            return platform == .telegram || platform == .instagram
                ? parsed.handle.lowercased()
                : parsed.handle
        }

        if platform == .linkedin, value.lowercased().hasPrefix("company/") {
            let companyName = String(value.dropFirst("company/".count))
            guard let normalizedCompany = cleanBareHandle(companyName) else { return nil }
            return "company/\(normalizedCompany)"
        }
        if platform == .facebook, value.lowercased().hasPrefix("profile.php?id=") {
            return normalizeFacebookProfilePath(value)
        }

        let looksLikeURL = value.contains("://")
            || value.contains("/")
            || value.contains("?")
            || value.contains("#")
            || value.lowercased().hasPrefix("www.")
        guard !looksLikeURL else { return nil }

        guard let handle = cleanBareHandle(value) else { return nil }
        if platform == .telegram || platform == .instagram {
            return handle.lowercased()
        }
        if platform == .facebook, isReservedFacebookPath(handle) {
            return nil
        }
        return handle
    }

    static func profileURL(for platform: SocialPlatform, handle: String) -> URL? {
        if platform == .facebook && (handle.hasPrefix("http://") || handle.hasPrefix("https://")) {
            return URL(string: handle)
        }
        guard let normalized = normalize(handle, for: platform) else { return nil }

        var components = URLComponents()
        components.scheme = "https"
        switch platform {
        case .telegram:
            components.host = "t.me"
            components.path = "/\(normalized)"
        case .instagram:
            components.host = "www.instagram.com"
            components.path = "/\(normalized)/"
        case .tiktok:
            components.host = "www.tiktok.com"
            components.path = "/@\(normalized)"
        case .linkedin:
            components.host = "www.linkedin.com"
            components.path = normalized.hasPrefix("company/") ? "/\(normalized)" : "/in/\(normalized)"
        case .facebook:
            components.host = "www.facebook.com"
            if normalized.hasPrefix("profile.php?id=") {
                components.path = "/profile.php"
                let id = String(normalized.dropFirst("profile.php?id=".count))
                components.queryItems = [URLQueryItem(name: "id", value: id)]
            } else {
                components.path = "/\(normalized)"
            }
        }
        return components.url
    }

    static func displayHandle(for platform: SocialPlatform, handle: String) -> String {
        guard let normalized = normalize(handle, for: platform) else { return handle }
        if platform == .facebook, normalized.hasPrefix("profile.php?id=") {
            return "id:\(normalized.dropFirst("profile.php?id=".count))"
        }
        switch platform {
        case .telegram, .instagram, .tiktok:
            return "@\(normalized)"
        case .linkedin, .facebook:
            return normalized
        }
    }

    static func isUnsupportedTikTokShareURL(_ raw: String) -> Bool {
        guard let host = urlComponents(from: raw)?.host?.lowercased() else { return false }
        return host == "vm.tiktok.com" || host == "vt.tiktok.com"
    }

    private static func cleanBareHandle(_ value: String) -> String? {
        var handle = value.removingPercentEncoding ?? value
        while handle.hasPrefix("@") {
            handle.removeFirst()
        }
        handle = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !handle.isEmpty, !handle.contains(where: \.isWhitespace) else { return nil }
        return handle
    }

    private static func urlComponents(from raw: String) -> URLComponents? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        let candidate = value.contains("://") ? value : "https://\(value)"
        return URLComponents(string: candidate)
    }

    private static func platform(forHost host: String) -> SocialPlatform? {
        if host == "t.me" || host == "telegram.me" {
            return .telegram
        }
        if host == "instagram.com" || host.hasSuffix(".instagram.com") {
            return .instagram
        }
        if host == "tiktok.com" || host.hasSuffix(".tiktok.com") {
            guard host != "vm.tiktok.com", host != "vt.tiktok.com" else { return nil }
            return .tiktok
        }
        if host == "linkedin.com" || host.hasSuffix(".linkedin.com") {
            return .linkedin
        }
        if host == "facebook.com" || host.hasSuffix(".facebook.com")
            || host == "fb.com" || host.hasSuffix(".fb.com") {
            return .facebook
        }
        return nil
    }

    private static func extractHandle(from components: URLComponents, for platform: SocialPlatform) -> String? {
        let path = components.path.removingPercentEncoding ?? components.path
        let segments = path.split(separator: "/").map(String.init)
        guard let first = segments.first else { return nil }

        switch platform {
        case .telegram:
            return cleanedPathHandle(first)
        case .instagram:
            guard !["p", "reel", "reels", "stories"].contains(first.lowercased()),
                  segments.count == 1 else { return nil }
            return cleanedPathHandle(first)
        case .tiktok:
            guard first.hasPrefix("@") else { return nil }
            return cleanedPathHandle(first)
        case .linkedin:
            guard segments.count >= 2 else { return nil }
            let type = first.lowercased()
            guard type == "in" || type == "company" else { return nil }
            let value = cleanedPathHandle(segments[1])
            guard let value else { return nil }
            return type == "company" ? "company/\(value)" : value
        case .facebook:
            if first.lowercased() == "profile.php" {
                guard let id = components.queryItems?.first(where: { $0.name == "id" })?.value,
                      !id.isEmpty else { return nil }
                return "profile.php?id=\(id)"
            }
            guard !isReservedFacebookPath(first) else { return nil }
            return cleanedPathHandle(first)
        }
    }

    private static func cleanedPathHandle(_ value: String) -> String? {
        let decoded = value.removingPercentEncoding ?? value
        let handle = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        guard !handle.isEmpty, !handle.contains(where: \.isWhitespace) else { return nil }
        return handle
    }

    private static func isReservedFacebookPath(_ value: String) -> Bool {
        ["share", "sharer", "watch", "groups"].contains(value.lowercased())
    }

    private static func normalizeFacebookProfilePath(_ value: String) -> String? {
        guard let components = URLComponents(string: "https://www.facebook.com/\(value)"),
              let id = components.queryItems?.first(where: { $0.name == "id" })?.value,
              !id.isEmpty else { return nil }
        return "profile.php?id=\(id)"
    }
}

/// Utilities for normalizing phone numbers, social handles, and FTS5 queries.
enum Normalization {
    struct NormalizedPhone: Equatable {
        let e164: String
        let digits: String
    }

    /// Normalizes a raw phone string into digits-only and E.164-like representation.
    /// Returns `nil` when the input contains fewer than 5 digits.
    static func normalizePhone(_ raw: String) -> NormalizedPhone? {
        let digits = raw.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }.map(String.init).joined()
        guard digits.count >= 5 else {
            return nil
        }
        return NormalizedPhone(e164: "+\(digits)", digits: digits)
    }

    /// Normalizes a Telegram/Instagram handle by trimming whitespace, stripping leading `@`, and lowercasing.
    static func normalizeHandle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("@") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Normalizes an optional string by trimming whitespace and returning `nil` if empty.
    static func nilIfBlank(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Builds a safe FTS5 MATCH query from free-form text (e.g. `"Анна"* AND "Ковалёва"*`).
    /// Quoted prefix tokens prevent syntax errors on punctuation or FTS5 keywords.
    static func buildFTSPrefixQuery(from rawQuery: String, operator joinOperator: String = "AND") -> String? {
        let tokens = rawQuery
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !tokens.isEmpty else {
            return nil
        }

        let escaped = tokens.map { token -> String in
            let safe = token.replacingOccurrences(of: "\"", with: "")
            return "\"\(safe)\"*"
        }
        return escaped.joined(separator: " \(joinOperator) ")
    }
}
