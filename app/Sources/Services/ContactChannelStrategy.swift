import Foundation
import GRDB

struct NormalizedChannelInput: Equatable {
    let typeCode: String
    let value: String
}

struct ChannelValidationError: Error, Equatable, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct ChannelCommand: Identifiable, Hashable {
    let id: String
    let title: String
    let symbolName: String
    let isDestructive: Bool
}

struct DerivedChannelChip: Identifiable, Hashable {
    let id: String
    let typeCode: String
    let title: String
    let value: String
}

protocol ContactChannelStrategy {
    var typeCode: String { get }
    var supportsQuickHandleButton: Bool { get }
    func matches(_ raw: String, meta: ContactChannelType) -> Bool
    func parseAndNormalize(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError>
    func parseManualHandle(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError>
    func displayTitle(for channel: ContactChannel, meta: ContactChannelType) -> String
    func openURL(for channel: ContactChannel, meta: ContactChannelType) -> URL?
    func fallbackOpenURL(for channel: ContactChannel, meta: ContactChannelType) -> URL?
    func copyValue(for channel: ContactChannel, meta: ContactChannelType) -> String
    func commands(for channel: ContactChannel, meta: ContactChannelType) -> [ChannelCommand]
    func derivedChips(from channel: ContactChannel, existingTypeCodes: Set<String>) -> [DerivedChannelChip]
}

extension ContactChannelStrategy {
    var supportsQuickHandleButton: Bool { false }
    func parseManualHandle(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        parseAndNormalize(raw, meta: meta)
    }
    func displayTitle(for channel: ContactChannel, meta: ContactChannelType) -> String { meta.title }
    func copyValue(for channel: ContactChannel, meta: ContactChannelType) -> String { channel.value }
    func derivedChips(from channel: ContactChannel, existingTypeCodes: Set<String>) -> [DerivedChannelChip] { [] }
    func openURL(for channel: ContactChannel, meta: ContactChannelType) -> URL? {
        let lowercasedValue = channel.value.lowercased()
        if lowercasedValue.hasPrefix("http://") || lowercasedValue.hasPrefix("https://") {
            return URL(string: channel.value)
        }
        return URL(string: meta.urlTemplate.replacingOccurrences(of: "{value}", with: channel.value))
    }
    func fallbackOpenURL(for channel: ContactChannel, meta: ContactChannelType) -> URL? { nil }
    func commands(for channel: ContactChannel, meta: ContactChannelType) -> [ChannelCommand] {
        var commands = [
            ChannelCommand(id: "open", title: "Открыть", symbolName: "arrow.up.right", isDestructive: false),
            ChannelCommand(id: "copyValue", title: "Копировать значение", symbolName: "doc.on.doc", isDestructive: false),
            ChannelCommand(id: "edit", title: "Редактировать", symbolName: "pencil", isDestructive: false),
            ChannelCommand(id: "delete", title: "Удалить", symbolName: "trash", isDestructive: true)
        ]
        if let url = fallbackOpenURL(for: channel, meta: meta) ?? openURL(for: channel, meta: meta),
           url.absoluteString != copyValue(for: channel, meta: meta) {
            commands.insert(
                ChannelCommand(id: "copyURL", title: "Копировать ссылку", symbolName: "link", isDestructive: false),
                at: 2
            )
        }
        if !channel.isPrimary {
            let insertIndex = min(3, commands.count - 1)
            commands.insert(
                ChannelCommand(id: "setPrimary", title: "Сделать основным", symbolName: "star", isDestructive: false),
                at: insertIndex
            )
        }
        return commands
    }
}

enum ChannelValidation {
    static func trim(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func formattedPhoneLike(_ value: String) -> String {
        let trimmed = trim(value)
        guard !trimmed.isEmpty, trimmed.allSatisfy(\.isNumber) else {
            return value
        }
        return "+\(trimmed)"
    }
    static func handle(_ raw: String) -> String? {
        var value = trim(raw)
        while value.hasPrefix("@") { value.removeFirst() }
        value = trim(value)
        guard !value.isEmpty, !value.contains(where: \.isWhitespace),
              !value.contains("://"), !value.contains("/") else { return nil }
        return value
    }
    static func normalizedURL(_ raw: String) -> String? {
        let value = trim(raw)
        guard !value.isEmpty, !value.contains(where: \.isWhitespace) else { return nil }
        let lower = value.lowercased()
        guard !lower.hasPrefix("javascript:"), !lower.hasPrefix("file:"),
              !lower.hasPrefix("mailto:"), !lower.hasPrefix("data:") else { return nil }
        let candidate = value.contains("://") ? value : "https://\(value)"
        guard var components = URLComponents(string: candidate),
              let host = components.host?.lowercased(),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              host.contains("."),
              let tld = host.split(separator: ".").last,
              tld.count >= 2,
              tld.unicodeScalars.allSatisfy({
                  ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122)
              }) else { return nil }
        components.scheme = components.scheme?.lowercased()
        components.host = host
        if components.path.hasSuffix("/") && components.path != "/" {
            components.path.removeLast()
        }
        if components.path == "/" && components.query == nil && components.fragment == nil {
            components.path = ""
        }
        return components.url?.absoluteString
    }
}

struct PhoneChannelStrategy: ContactChannelStrategy {
    let typeCode = "phone"
    func matches(_ raw: String, meta: ContactChannelType) -> Bool { Normalization.normalizePhone(raw) != nil }
    func parseAndNormalize(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        guard let phone = Normalization.normalizePhone(raw) else {
            return .failure(ChannelValidationError(message: "Введите корректный телефон"))
        }
        return .success(NormalizedChannelInput(typeCode: typeCode, value: phone.digits))
    }
    func displayTitle(for channel: ContactChannel, meta: ContactChannelType) -> String { "+\(channel.value)" }
    func copyValue(for channel: ContactChannel, meta: ContactChannelType) -> String { "+\(channel.value)" }
    func openURL(for channel: ContactChannel, meta: ContactChannelType) -> URL? { URL(string: "tel:+\(channel.value)") }
    func derivedChips(from channel: ContactChannel, existingTypeCodes: Set<String>) -> [DerivedChannelChip] {
        [
            existingTypeCodes.contains("whatsapp") ? nil : DerivedChannelChip(id: "whatsapp:\(channel.value)", typeCode: "whatsapp", title: "WhatsApp", value: channel.value),
            existingTypeCodes.contains("viber") ? nil : DerivedChannelChip(id: "viber:\(channel.value)", typeCode: "viber", title: "Viber", value: channel.value),
            existingTypeCodes.contains("telegram") ? nil : DerivedChannelChip(id: "telegram:\(channel.value)", typeCode: "telegram", title: "Telegram", value: "+\(channel.value)")
        ].compactMap { $0 }
    }
}

struct EmailChannelStrategy: ContactChannelStrategy {
    let typeCode = "email"
    func matches(_ raw: String, meta: ContactChannelType) -> Bool { parseAndNormalize(raw, meta: meta).isSuccess }
    func parseAndNormalize(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        let value = ChannelValidation.trim(raw).lowercased()
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2,
              !parts[0].isEmpty,
              !value.contains("://"),
              !value.contains("/"),
              !value.contains(where: \.isWhitespace),
              parts[1].split(separator: ".").count >= 2,
              parts[1].split(separator: ".").allSatisfy({ !$0.isEmpty }) else {
            return .failure(ChannelValidationError(message: "Введите корректный email"))
        }
        return .success(NormalizedChannelInput(typeCode: typeCode, value: value))
    }
}

struct HandleChannelStrategy: ContactChannelStrategy {
    let typeCode: String
    var supportsQuickHandleButton: Bool { true }
    let hostHints: [String]
    func matches(_ raw: String, meta: ContactChannelType) -> Bool { parseAndNormalize(raw, meta: meta).isSuccess }
    func parseAndNormalize(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        let value = ChannelValidation.trim(raw)
        let hasURLShape = value.contains("://") || value.hasPrefix("www.") || value.contains("/")
        if hasURLShape,
           let components = URLComponents(string: value.contains("://") ? value : "https://\(value)"),
           let host = components.host?.lowercased(),
           hostHints.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
            let parts = components.path.split(separator: "/").map(String.init)
            switch typeCode {
            case "telegram":
                if let first = parts.first, let handle = ChannelValidation.handle(first) {
                    return .success(.init(typeCode: typeCode, value: handle.lowercased()))
                }
            case "instagram":
                if parts.count == 1, !["p", "reel", "reels", "stories"].contains(parts[0].lowercased()),
                   let handle = ChannelValidation.handle(parts[0]) {
                    return .success(.init(typeCode: typeCode, value: handle.lowercased()))
                }
            case "tiktok":
                if let first = parts.first, first.hasPrefix("@"),
                   let handle = ChannelValidation.handle(first) {
                    return .success(.init(typeCode: typeCode, value: handle.lowercased()))
                }
            case "facebook":
                if parts.first?.lowercased() == "profile.php",
                   let id = components.queryItems?.first(where: { $0.name == "id" })?.value, !id.isEmpty {
                    return .success(.init(typeCode: typeCode, value: "profile.php?id=\(id)"))
                }
                if let first = parts.first,
                   !["share", "sharer", "watch", "groups"].contains(first.lowercased()),
                   let handle = ChannelValidation.handle(first) {
                    return .success(.init(typeCode: typeCode, value: handle.lowercased()))
                }
            case "linkedin":
                if parts.count >= 2, parts[0].lowercased() == "in",
                   let handle = ChannelValidation.handle(parts[1]) {
                    return .success(.init(typeCode: typeCode, value: handle.lowercased()))
                }
                return .success(.init(typeCode: "link", value: ChannelValidation.normalizedURL(value) ?? value))
            default:
                break
            }
            return .failure(ChannelValidationError(message: "Не удалось распознать профиль"))
        }
        guard let handle = ChannelValidation.handle(value) else {
            return .failure(ChannelValidationError(message: "Введите корректный хендл"))
        }
        return .success(NormalizedChannelInput(typeCode: typeCode, value: handle.lowercased()))
    }
    func parseManualHandle(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        guard let handle = ChannelValidation.handle(raw) else {
            return .failure(ChannelValidationError(message: "Введите корректный хендл"))
        }
        return .success(NormalizedChannelInput(typeCode: typeCode, value: handle.lowercased()))
    }
}

struct TelegramChannelStrategy: ContactChannelStrategy {
    let typeCode = "telegram"
    var supportsQuickHandleButton: Bool { true }
    private let helper = HandleChannelStrategy(typeCode: "telegram", hostHints: ["t.me", "telegram.me"])

    func matches(_ raw: String, meta: ContactChannelType) -> Bool {
        helper.matches(raw, meta: meta)
    }

    func parseAndNormalize(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        helper.parseAndNormalize(raw, meta: meta)
    }

    func parseManualHandle(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        helper.parseManualHandle(raw, meta: meta)
    }

    // Intentionally ignores meta.urlTemplate to prefer the native tg:// scheme with https:// fallback.
    func openURL(for channel: ContactChannel, meta: ContactChannelType) -> URL? {
        let trimmed = ChannelValidation.trim(channel.value)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return URL(string: trimmed)
        }
        if trimmed.hasPrefix("+") || trimmed.allSatisfy(\.isNumber) {
            let digits = trimmed.filter(\.isNumber)
            guard !digits.isEmpty else { return nil }
            return URL(string: "tg://resolve?phone=\(digits)")
        }
        guard let handle = ChannelValidation.handle(trimmed) else { return nil }
        var components = URLComponents()
        components.scheme = "tg"
        components.host = "resolve"
        components.queryItems = [URLQueryItem(name: "domain", value: handle)]
        return components.url
    }

    func fallbackOpenURL(for channel: ContactChannel, meta: ContactChannelType) -> URL? {
        let trimmed = ChannelValidation.trim(channel.value)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return nil
        }
        if trimmed.hasPrefix("+") || trimmed.allSatisfy(\.isNumber) {
            let digits = trimmed.filter(\.isNumber)
            guard !digits.isEmpty else { return nil }
            return URL(string: "https://t.me/+\(digits)")
        }
        guard let handle = ChannelValidation.handle(trimmed) else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "t.me"
        components.path = "/\(handle)"
        return components.url
    }
}

struct InstagramChannelStrategy: ContactChannelStrategy {
    let typeCode = "instagram"
    var supportsQuickHandleButton: Bool { true }
    private let helper = HandleChannelStrategy(typeCode: "instagram", hostHints: ["instagram.com"])

    func matches(_ raw: String, meta: ContactChannelType) -> Bool {
        helper.matches(raw, meta: meta)
    }

    func parseAndNormalize(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        helper.parseAndNormalize(raw, meta: meta)
    }

    func parseManualHandle(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        helper.parseManualHandle(raw, meta: meta)
    }
}

struct TikTokChannelStrategy: ContactChannelStrategy {
    let typeCode = "tiktok"
    var supportsQuickHandleButton: Bool { true }
    private let helper = HandleChannelStrategy(typeCode: "tiktok", hostHints: ["tiktok.com"])

    func matches(_ raw: String, meta: ContactChannelType) -> Bool {
        parseAndNormalize(raw, meta: meta).isSuccess
    }

    func parseAndNormalize(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        let lower = raw.lowercased()
        if lower.contains("vm.tiktok.com") || lower.contains("vt.tiktok.com") {
            return .failure(.init(message: "Короткие ссылки TikTok не поддерживаются"))
        }
        return helper.parseAndNormalize(raw, meta: meta)
    }

    func parseManualHandle(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        helper.parseManualHandle(raw, meta: meta)
    }
}

struct LinkedInChannelStrategy: ContactChannelStrategy {
    let typeCode = "linkedin"
    var supportsQuickHandleButton: Bool { true }
    private let helper = HandleChannelStrategy(typeCode: "linkedin", hostHints: ["linkedin.com"])

    func matches(_ raw: String, meta: ContactChannelType) -> Bool {
        helper.matches(raw, meta: meta)
    }

    func parseAndNormalize(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        helper.parseAndNormalize(raw, meta: meta)
    }

    func parseManualHandle(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        helper.parseManualHandle(raw, meta: meta)
    }
}

struct FacebookChannelStrategy: ContactChannelStrategy {
    let typeCode = "facebook"
    var supportsQuickHandleButton: Bool { true }
    private let helper = HandleChannelStrategy(typeCode: "facebook", hostHints: ["facebook.com", "fb.com"])

    func matches(_ raw: String, meta: ContactChannelType) -> Bool {
        helper.matches(raw, meta: meta)
    }

    func parseAndNormalize(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        helper.parseAndNormalize(raw, meta: meta)
    }

    func parseManualHandle(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        helper.parseManualHandle(raw, meta: meta)
    }
}

struct ThreadsChannelStrategy: ContactChannelStrategy {
    let typeCode = "threads"
    var supportsQuickHandleButton: Bool { true }

    func matches(_ raw: String, meta: ContactChannelType) -> Bool {
        parseAndNormalize(raw, meta: meta).isSuccess
    }

    func parseAndNormalize(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        let trimmed = ChannelValidation.trim(raw)
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        if let components = URLComponents(string: candidate),
           let host = components.host?.lowercased(),
           ["threads.net", "www.threads.net", "threads.com", "www.threads.com"].contains(host),
           let segment = components.path.split(separator: "/").first {
            let handle = String(segment)
                .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
                .lowercased()
            return .success(.init(typeCode: typeCode, value: handle))
        }
        guard let handle = ChannelValidation.handle(trimmed) else {
            return .failure(.init(message: "Введите корректный хендл"))
        }
        return .success(.init(typeCode: typeCode, value: handle.lowercased()))
    }

    func parseManualHandle(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        parseAndNormalize(raw, meta: meta)
    }
}

struct WhatsAppChannelStrategy: ContactChannelStrategy {
    let typeCode = "whatsapp"

    func matches(_ raw: String, meta: ContactChannelType) -> Bool {
        parseAndNormalize(raw, meta: meta).isSuccess
    }

    func parseAndNormalize(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        let value = ChannelValidation.trim(raw)
        let candidate = value.contains("://") ? value : "https://\(value)"
        if let components = URLComponents(string: candidate),
           let host = components.host?.lowercased(),
           host == "wa.me" || host == "www.wa.me" || host == "api.whatsapp.com" {
            let phone = host == "api.whatsapp.com"
                ? components.queryItems?.first(where: { $0.name == "phone" })?.value ?? ""
                : components.path
            let digits = phone.filter(\.isNumber)
            if !digits.isEmpty {
                return .success(.init(typeCode: typeCode, value: digits))
            }
        }
        if let phone = Normalization.normalizePhone(value) {
            return .success(.init(typeCode: typeCode, value: phone.digits))
        }
        return .failure(.init(message: "Введите номер WhatsApp"))
    }

    // Intentionally ignores meta.urlTemplate to prefer the native whatsapp:// scheme with https:// fallback.
    func openURL(for channel: ContactChannel, meta: ContactChannelType) -> URL? {
        let trimmed = ChannelValidation.trim(channel.value)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return URL(string: trimmed)
        }
        let digits = trimmed.filter(\.isNumber)
        guard !digits.isEmpty else { return nil }
        return URL(string: "whatsapp://send?phone=\(digits)")
    }

    func fallbackOpenURL(for channel: ContactChannel, meta: ContactChannelType) -> URL? {
        let trimmed = ChannelValidation.trim(channel.value)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return nil
        }
        let digits = trimmed.filter(\.isNumber)
        guard !digits.isEmpty else { return nil }
        return URL(string: "https://wa.me/\(digits)")
    }

    func copyValue(for channel: ContactChannel, meta: ContactChannelType) -> String {
        ChannelValidation.formattedPhoneLike(channel.value)
    }
}

struct ViberChannelStrategy: ContactChannelStrategy {
    let typeCode = "viber"

    func matches(_ raw: String, meta: ContactChannelType) -> Bool {
        parseAndNormalize(raw, meta: meta).isSuccess
    }

    func parseAndNormalize(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        let trimmed = ChannelValidation.trim(raw)
        if trimmed.lowercased().hasPrefix("viber://"),
           let components = URLComponents(string: trimmed),
           let number = components.queryItems?.first(where: { $0.name == "number" })?.value,
           let phone = Normalization.normalizePhone(number) {
            return .success(.init(typeCode: typeCode, value: phone.digits))
        }
        if let phone = Normalization.normalizePhone(trimmed) {
            return .success(.init(typeCode: typeCode, value: phone.digits))
        }
        return .failure(.init(message: "Введите номер Viber"))
    }

    // Intentionally ignores meta.urlTemplate to prefer the native viber:// scheme.
    func openURL(for channel: ContactChannel, meta: ContactChannelType) -> URL? {
        let trimmed = ChannelValidation.trim(channel.value)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return URL(string: trimmed)
        }
        let digits = trimmed.filter(\.isNumber)
        guard !digits.isEmpty else { return nil }
        return URL(string: "viber://chat?number=%2B\(digits)")
    }

    func copyValue(for channel: ContactChannel, meta: ContactChannelType) -> String {
        ChannelValidation.formattedPhoneLike(channel.value)
    }
}

struct YouTubeChannelStrategy: ContactChannelStrategy {
    let typeCode = "youtube"
    var supportsQuickHandleButton: Bool { true }

    func matches(_ raw: String, meta: ContactChannelType) -> Bool {
        parseAndNormalize(raw, meta: meta).isSuccess
    }

    func parseAndNormalize(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        let value = ChannelValidation.trim(raw)
        let lower = value.lowercased()
        let isURLShape = lower.contains("youtube.com")
            || lower.contains("youtu.be")
            || lower.hasPrefix("http://")
            || lower.hasPrefix("https://")
            || lower.hasPrefix("www.")
        if isURLShape {
            let candidate = value.contains("://") ? value : "https://\(value)"
            guard var components = URLComponents(string: candidate),
                  let host = components.host?.lowercased(),
                  host == "youtu.be" || host.hasSuffix(".youtube.com") || host == "youtube.com" else {
                return .failure(.init(message: "Введите корректный YouTube URL"))
            }
            components.scheme = components.scheme?.lowercased()
            components.host = host
            guard let url = components.url else {
                return .failure(.init(message: "Введите корректный YouTube URL"))
            }
            return .success(.init(typeCode: typeCode, value: url.absoluteString))
        }
        guard let handle = ChannelValidation.handle(value) else {
            return .failure(.init(message: "Введите корректный YouTube хендл"))
        }
        return .success(.init(typeCode: typeCode, value: "https://www.youtube.com/@\(handle.lowercased())"))
    }

    func parseManualHandle(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        let trimmed = ChannelValidation.trim(raw)
        guard let handle = ChannelValidation.handle(trimmed) else {
            return .failure(.init(message: "Введите корректный YouTube хендл"))
        }
        return .success(.init(typeCode: typeCode, value: "https://www.youtube.com/@\(handle.lowercased())"))
    }
}

struct GenericLinkChannelStrategy: ContactChannelStrategy {
    let typeCode = "link"

    func matches(_ raw: String, meta: ContactChannelType) -> Bool {
        parseAndNormalize(raw, meta: meta).isSuccess
    }

    func parseAndNormalize(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        guard let value = ChannelValidation.normalizedURL(raw) else {
            return .failure(.init(message: "Введите корректную ссылку"))
        }
        return .success(.init(typeCode: typeCode, value: value))
    }

    func displayTitle(for channel: ContactChannel, meta: ContactChannelType) -> String {
        guard let host = URL(string: channel.value)?.host?.lowercased() else {
            return meta.title
        }
        return host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
    }
}

struct TemplateChannelStrategy: ContactChannelStrategy {
    let typeCode: String

    func matches(_ raw: String, meta: ContactChannelType) -> Bool {
        parseAndNormalize(raw, meta: meta).isSuccess
    }

    func parseAndNormalize(_ raw: String, meta: ContactChannelType) -> Result<NormalizedChannelInput, ChannelValidationError> {
        let trimmed = ChannelValidation.trim(raw)
        guard !trimmed.isEmpty else {
            return .failure(.init(message: "Введите значение"))
        }
        if let regex = meta.matchRegex,
           !regex.isEmpty,
           let compiled = try? NSRegularExpression(pattern: regex),
           compiled.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) == nil {
            return .failure(.init(message: "Введите корректное значение"))
        }
        return .success(.init(typeCode: typeCode, value: trimmed))
    }

    func openURL(for channel: ContactChannel, meta: ContactChannelType) -> URL? {
        let lowercasedValue = channel.value.lowercased()
        if lowercasedValue.hasPrefix("http://") || lowercasedValue.hasPrefix("https://") {
            return URL(string: channel.value)
        }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#/")
        let encoded = channel.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? channel.value
        return URL(string: meta.urlTemplate.replacingOccurrences(of: "{value}", with: encoded))
    }
}

enum ChannelRegistryDetection: Equatable {
    case channel(NormalizedChannelInput)
    case ambiguous([String])
    case error(String)
}

final class ContactChannelRegistry {
    private(set) var channelTypes: [ContactChannelType] = []
    private var strategies: [String: any ContactChannelStrategy] = [:]

    init(channelTypes: [ContactChannelType] = []) {
        setChannelTypes(channelTypes)
    }

    func setChannelTypes(_ types: [ContactChannelType]) {
        channelTypes = types
            .filter(\.isActive)
            .sorted { $0.sortOrder < $1.sortOrder }
        strategies = [
            "phone": PhoneChannelStrategy(),
            "email": EmailChannelStrategy(),
            "telegram": TelegramChannelStrategy(),
            "whatsapp": WhatsAppChannelStrategy(),
            "viber": ViberChannelStrategy(),
            "instagram": InstagramChannelStrategy(),
            "threads": ThreadsChannelStrategy(),
            "youtube": YouTubeChannelStrategy(),
            "tiktok": TikTokChannelStrategy(),
            "linkedin": LinkedInChannelStrategy(),
            "facebook": FacebookChannelStrategy(),
            "link": GenericLinkChannelStrategy()
        ]
    }

    func meta(for code: String) -> ContactChannelType? {
        channelTypes.first { $0.code == code }
    }

    func strategy(for code: String) -> any ContactChannelStrategy {
        if let strategy = strategies[code] {
            return strategy
        }
        return TemplateChannelStrategy(typeCode: code)
    }

    func icon(for code: String) -> String {
        meta(for: code)?.icon ?? "link"
    }

    func evaluate(_ raw: String) -> ChannelRegistryDetection {
        let value = ChannelValidation.trim(raw)
        guard !value.isEmpty else {
            return .error("Введите способ связи")
        }

        let lower = value.lowercased()
        if lower.contains("vm.tiktok.com") || lower.contains("vt.tiktok.com") {
            return .error("Короткие ссылки TikTok не поддерживаются")
        }

        let isURLLike = value.contains("://") || value.hasPrefix("www.") || value.contains("/")
        if !isURLLike, EmailChannelStrategy().matches(value, meta: meta(for: "email") ?? emptyMeta("email")) {
            return parse(value, code: "email")
        }

        if isURLLike {
            let candidate = value.contains("://") ? value : "https://\(value)"
            let host = URLComponents(string: candidate)?.host?.lowercased() ?? ""
            if host == "wa.me" || host == "www.wa.me" || host == "api.whatsapp.com" {
                return parse(value, code: "whatsapp")
            }
            if lower.hasPrefix("viber://") {
                return parse(value, code: "viber")
            }

            let recognized: [(String, [String])] = [
                ("telegram", ["t.me", "telegram.me"]),
                ("instagram", ["instagram.com"]),
                ("threads", ["threads.net", "threads.com"]),
                ("youtube", ["youtube.com", "youtu.be"]),
                ("tiktok", ["tiktok.com"]),
                ("linkedin", ["linkedin.com"]),
                ("facebook", ["facebook.com", "fb.com"])
            ]
            for (code, domains) in recognized where domains.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) {
                let detected = parse(value, code: code)
                if case .error = detected, let linkMeta = meta(for: "link") {
                    return result(value, strategy: GenericLinkChannelStrategy(), meta: linkMeta)
                }
                return detected
            }
            return parse(value, code: "link")
        }

        if Normalization.normalizePhone(value) != nil {
            return parse(value, code: "phone")
        }

        let quickCodes = ["telegram", "instagram", "threads", "youtube", "tiktok", "linkedin", "facebook"]
        var choices = quickCodes
        if !value.hasPrefix("@"), ChannelValidation.normalizedURL(value) != nil {
            choices.append("link")
        }
        return .ambiguous(choices.filter { meta(for: $0) != nil })
    }

    private func parse(_ raw: String, code: String) -> ChannelRegistryDetection {
        guard let meta = meta(for: code) else {
            return .error("Неизвестный тип способа связи")
        }
        return result(raw, strategy: strategy(for: code), meta: meta)
    }

    private func emptyMeta(_ code: String) -> ContactChannelType {
        ContactChannelType(
            code: code,
            title: "",
            icon: "link",
            urlTemplate: "{value}",
            matchRegex: nil,
            sortOrder: 0,
            isActive: true
        )
    }

    private func result(
        _ raw: String,
        strategy: any ContactChannelStrategy,
        meta: ContactChannelType
    ) -> ChannelRegistryDetection {
        switch strategy.parseAndNormalize(raw, meta: meta) {
        case .success(let input):
            return .channel(input)
        case .failure(let error):
            return .error(error.message)
        }
    }
}

private extension Result {
    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}
