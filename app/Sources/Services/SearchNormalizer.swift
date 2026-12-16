import Foundation

enum SearchNormalizer {
    static func indexableText(from text: String) -> String {
        let normalized = normalizeCharacters(text)
        var variants = Set<String>()
        addVariants(normalized, to: &variants)

        for base in Array(variants) {
            for transliteration in transliteratedVariants(of: base) {
                addVariants(transliteration, to: &variants)
            }
        }

        return variants.sorted().joined(separator: " ")
    }

    static func queryTokens(from query: String) -> [String] {
        query
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet.punctuationCharacters))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { token -> String in
                let normalized = normalizeCharacters(token)
                let latin = cyrillicToLatin(normalized)
                return phoneticKey(latin)
            }
    }

    private static func addVariants(_ text: String, to variants: inout Set<String>) {
        let cleaned = text
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        variants.insert(cleaned)
        for word in cleaned.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }) {
            let token = String(word)
            guard !token.isEmpty else { continue }
            variants.insert(token)
            let key = phoneticKey(token)
            variants.insert(key)
            variants.insert(key.replacingOccurrences(of: "j", with: "z"))
            variants.insert(key.replacingOccurrences(of: "z", with: "i"))
            if key.hasPrefix("v"), key.count > 1 {
                variants.insert(String(key.dropFirst()))
            }
        }
    }

    private static func transliteratedVariants(of text: String) -> [String] {
        [cyrillicToLatin(text), latinToCyrillic(text)]
    }

    private static func normalizeCharacters(_ text: String) -> String {
        var result = text.lowercased()
        let replacements: [String: String] = [
            "ł": "l", "ў": "u", "є": "ye", "ї": "yi", "ґ": "g",
            "ә": "a", "ө": "o", "ұ": "u", "ү": "u", "қ": "k", "ғ": "g",
            "ң": "ng", "һ": "h", "і": "i", "ı": "i", "i̇": "i",
            "ё": "e", "ъ": "", "ь": "", "ʼ": "", "’": "", "'": ""
        ]
        for (from, to) in replacements {
            result = result.replacingOccurrences(of: from, with: to)
        }
        return result
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func cyrillicToLatin(_ text: String) -> String {
        let map: [Character: String] = [
            "а": "a", "б": "b", "в": "v", "г": "h", "д": "d", "е": "e", "ж": "zh",
            "з": "z", "и": "i", "й": "i", "к": "k", "л": "l", "м": "m", "н": "n",
            "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f",
            "х": "kh", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "shch", "ы": "y",
            "э": "e", "ю": "yu", "я": "ya"
        ]
        return text.reduce(into: "") { output, character in
            output += map[character] ?? String(character)
        }
    }

    private static func latinToCyrillic(_ text: String) -> String {
        var remaining = text.lowercased()
        let digraphs: [String: String] = [
            "shch": "щ", "zh": "ж", "kh": "х", "ts": "ц", "ch": "ч", "sh": "ш",
            "gh": "г", "ph": "ф", "ia": "я", "ya": "я", "yu": "ю", "ye": "е"
        ]
        for (from, to) in digraphs.sorted(by: { $0.key.count > $1.key.count }) {
            remaining = remaining.replacingOccurrences(of: from, with: to)
        }

        let map: [Character: String] = [
            "a": "а", "b": "б", "c": "ц", "d": "д", "e": "е", "f": "ф", "g": "г",
            "h": "г", "i": "и", "j": "ж", "k": "к", "l": "л", "m": "м", "n": "н",
            "o": "о", "p": "п", "q": "к", "r": "р", "s": "с", "t": "т", "u": "у",
            "v": "в", "w": "в", "x": "кс", "y": "й", "z": "з"
        ]
        return remaining.reduce(into: "") { output, character in
            output += map[character] ?? String(character)
        }
    }

    private static func phoneticKey(_ input: String) -> String {
        var key = input.lowercased()

        let digraphs: [(String, String)] = [
            ("shch", "s"), ("sh", "s"), ("ch", "c"), ("zh", "z"), ("ts", "c"),
            ("gh", "g"), ("kh", "g")
        ]
        for (from, to) in digraphs {
            key = key.replacingOccurrences(of: from, with: to)
        }

        key = key.replacingOccurrences(of: "dz", with: "d")
        key = key.replacingOccurrences(of: "h", with: "g")
        key = key.replacingOccurrences(of: "q", with: "k")
        key = key.replacingOccurrences(of: "w", with: "v")
        key = key.replacingOccurrences(of: "yu", with: "iu")
        key = key.replacingOccurrences(of: "ю", with: "iu")
        key = key.replacingOccurrences(of: "я", with: "ia")
        key = key.replacingOccurrences(of: "є", with: "ie")

        key = key.replacingOccurrences(of: "y", with: "i")
        key = key.replacingOccurrences(of: "j", with: "z")
        key = key.replacingOccurrences(of: "й", with: "i")
        key = key.replacingOccurrences(of: "ы", with: "i")
        key = key.replacingOccurrences(of: "и", with: "i")
        key = key.replacingOccurrences(of: "і", with: "i")
        key = key.replacingOccurrences(of: "ї", with: "i")

        if key.hasPrefix("siar") {
            key = "ser" + String(key.dropFirst(4))
        }
        if key.hasPrefix("oleks") {
            key = "aleks" + String(key.dropFirst(5))
        }
        if key.hasPrefix("aliaks") || key.hasPrefix("alyaks") {
            key = "aleks" + String(key.dropFirst(key.hasPrefix("aliaks") ? 6 : 6))
        }
        if key.hasPrefix("alexander") {
            key = "aleksandr"
        }
        if key.hasPrefix("alex") {
            key = "alek" + String(key.dropFirst(4))
        }
        if key.hasPrefix("oles") || key.hasPrefix("alena") || key.hasPrefix("elena") || key.hasPrefix("olena") {
            key = "alena"
        }
        if key == "lukasz" || key == "lukash" {
            key = "lukas"
        }
        if key == "olga" {
            key = "volga"
        }
        if key.hasPrefix("ierzan") || key.hasPrefix("yerzan") {
            key = "erzan"
        }
        if key.hasPrefix("igar") || key.hasPrefix("igor") {
            key = "igor" + String(key.dropFirst(4))
        }
        if key.hasSuffix("ei") {
            key = String(key.dropLast(2)) + "i"
        }

        for letter in ["s", "i", "n", "l", "t", "m", "k"] {
            key = key.replacingOccurrences(of: letter + letter, with: letter)
        }
        return key
    }
}
