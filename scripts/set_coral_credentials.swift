import Darwin
import Foundation
import Security

private let service = "com.galyuk.asskick.coral.credentials"
private let account = "coral-club"

private struct CredentialsPayload: Encodable {
    let login: String
    let password: String
}

private func readHidden(_ prompt: String) -> String? {
    guard isatty(STDIN_FILENO) == 1 else {
        fputs("Требуется интерактивный терминал.\n", stderr)
        return nil
    }

    var original = termios()
    guard tcgetattr(STDIN_FILENO, &original) == 0 else {
        fputs("Не удалось настроить ввод в терминале.\n", stderr)
        return nil
    }

    var hidden = original
    hidden.c_lflag &= ~tcflag_t(ECHO)

    guard tcsetattr(STDIN_FILENO, TCSAFLUSH, &hidden) == 0 else {
        fputs("Не удалось настроить ввод в терминале.\n", stderr)
        return nil
    }

    fputs(prompt, stderr)
    fflush(stderr)
    let value = readLine()
    let restoreStatus = tcsetattr(STDIN_FILENO, TCSAFLUSH, &original)
    fputs("\n", stderr)
    guard restoreStatus == 0 else {
        fputs("Не удалось восстановить настройки терминала.\n", stderr)
        return nil
    }
    return value
}

private func fail(_ message: String, status: OSStatus? = nil) -> Never {
    if let status {
        fputs("\(message) (OSStatus \(status)).\n", stderr)
    } else {
        fputs("\(message)\n", stderr)
    }
    exit(EXIT_FAILURE)
}

guard CommandLine.arguments.count == 2 else {
    fail("Использование: set_coral_credentials.swift ПУТЬ_К_СВЯЗКЕ")
}

let keychainPath = CommandLine.arguments[1]
guard FileManager.default.fileExists(atPath: keychainPath) else {
    fail("Указанная связка ключей не найдена.")
}
fputs("Ввод логина и пароля скрыт. Введите значение и нажмите Enter для каждого поля.\n", stderr)
let login = readHidden("Логин Coral Club: ")
guard let login, !login.isEmpty else {
    fail("Логин обязателен.")
}
let password = readHidden("Пароль Coral Club: ")
guard let password, !password.isEmpty else {
    fail("Пароль обязателен.")
}

let payload: Data
do {
    payload = try JSONEncoder().encode(CredentialsPayload(login: login, password: password))
} catch {
    fail("Не удалось подготовить учётные данные Coral Club.")
}

var keychain: SecKeychain?
let openStatus = keychainPath.withCString { SecKeychainOpen($0, &keychain) }
guard openStatus == errSecSuccess, let keychain else {
    fail("Не удалось открыть указанную классическую связку ключей.", status: openStatus)
}

var openedPathLength = UInt32(4096)
var openedPath = [CChar](repeating: 0, count: Int(openedPathLength))
let pathStatus = openedPath.withUnsafeMutableBufferPointer { buffer -> OSStatus in
    guard let baseAddress = buffer.baseAddress else {
        return errSecParam
    }
    return SecKeychainGetPath(keychain, &openedPathLength, baseAddress)
}
guard pathStatus == errSecSuccess else {
    fail("Не удалось проверить путь открытой связки ключей.", status: pathStatus)
}
let requestedPath = URL(fileURLWithPath: keychainPath).resolvingSymlinksInPath().standardizedFileURL.path
let actualPath = URL(fileURLWithPath: String(cString: openedPath)).resolvingSymlinksInPath().standardizedFileURL.path
guard requestedPath == actualPath else {
    fail("Открыта не та связка ключей.")
}

let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: service,
    kSecAttrAccount as String: account,
    kSecUseKeychain as String: keychain
]
let attributes = [kSecValueData as String: payload] as CFDictionary
let updateStatus = SecItemUpdate(query as CFDictionary, attributes)

if updateStatus == errSecSuccess {
    print("Учётные данные Coral Club обновлены.")
    exit(EXIT_SUCCESS)
}

if updateStatus == errSecUserCanceled {
    fail("Обновление в связке ключей отменено.", status: updateStatus)
}
if updateStatus == errSecAuthFailed {
    fail("Доступ к связке ключей запрещён.", status: updateStatus)
}
guard updateStatus == errSecItemNotFound else {
    fail("Не удалось обновить учётные данные Coral Club.", status: updateStatus)
}

var addQuery = query
addQuery[kSecValueData as String] = payload
let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
guard addStatus == errSecSuccess else {
    if addStatus == errSecUserCanceled {
        fail("Добавление в связку ключей отменено.", status: addStatus)
    }
    if addStatus == errSecAuthFailed {
        fail("Доступ к связке ключей запрещён.", status: addStatus)
    }
    fail("Не удалось добавить учётные данные Coral Club.", status: addStatus)
}

print("Учётные данные Coral Club сохранены.")
