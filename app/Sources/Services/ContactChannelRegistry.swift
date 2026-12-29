import Foundation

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
