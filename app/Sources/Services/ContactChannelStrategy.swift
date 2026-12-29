import Foundation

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
