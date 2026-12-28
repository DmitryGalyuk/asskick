import Foundation

/// Utilities for phone numbers, optional strings, and FTS5 queries.
enum Normalization {
    struct NormalizedPhone: Equatable {
        let e164: String
        let digits: String
    }

    /// Normalizes a raw phone string into digits-only and E.164-like representation.
    /// Returns `nil` when the input contains fewer than 5 digits.
    static func normalizePhone(_ raw: String) -> NormalizedPhone? {
        let digits = raw.unicodeScalars
            .filter { CharacterSet.decimalDigits.contains($0) }
            .map(String.init)
            .joined()
        guard digits.count >= 5 else { return nil }
        return NormalizedPhone(e164: "+\(digits)", digits: digits)
    }

    static func nilIfBlank(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Builds a safe FTS5 MATCH query from free-form text.
    static func buildFTSPrefixQuery(from rawQuery: String, operator joinOperator: String = "AND") -> String? {
        let tokens = rawQuery
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }
        return tokens
            .map { "\"\($0.replacingOccurrences(of: "\"", with: ""))\"*" }
            .joined(separator: " \(joinOperator) ")
    }
}
