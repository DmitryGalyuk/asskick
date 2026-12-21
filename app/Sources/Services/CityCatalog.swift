import Foundation
import SwiftUI

struct CityRecord: Decodable, Hashable, Sendable {
    let country: String
    let en: String
    let ru: String
    let aliases: [String]
}

struct CitySuggestion: Identifiable, Hashable, Sendable {
    let record: CityRecord?
    let city: String
    let country: String?
    let existingCount: Int

    var id: String {
        [country ?? "", city].joined(separator: "|")
    }
}

enum CityCatalog {
    private struct PrecomputedCity: Hashable, Sendable {
        let record: CityRecord
        let foldedEN: String
        let foldedRU: String
        let foldedAliases: [String]
    }

    private static let records: [PrecomputedCity] = {
        let url = Bundle.main.url(forResource: "cities", withExtension: "json")
            ?? Bundle.allBundles.compactMap { $0.url(forResource: "cities", withExtension: "json") }.first
        guard let url else {
            AppLog.warning("City catalog resource is missing", category: .app)
            return []
        }
        do {
            let data = try Data(contentsOf: url)
            let decoded = try JSONDecoder().decode([CityRecord].self, from: data)
            return decoded.map { record in
                PrecomputedCity(
                    record: record,
                    foldedEN: searchFold(record.en),
                    foldedRU: searchFold(record.ru),
                    foldedAliases: record.aliases.map(searchFold)
                )
            }
        } catch {
            AppLog.warning("City catalog resource could not be loaded", category: .app)
            return []
        }
    }()

    private static let recordsByFoldedName: [String: [PrecomputedCity]] = {
        var result: [String: [PrecomputedCity]] = [:]
        for city in records {
            for value in [city.foldedEN, city.foldedRU] + city.foldedAliases {
                result[value, default: []].append(city)
            }
            for value in [city.record.en, city.record.ru] + city.record.aliases {
                let lookupKey = value.lowercased()
                    .replacingOccurrences(of: "ł", with: "l")
                    .replacingOccurrences(of: "ß", with: "ss")
                    .replacingOccurrences(of: "ё", with: "е")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                result[lookupKey, default: []].append(city)
            }
        }
        return result
    }()

    private static let allRecordsSortedByEN: [PrecomputedCity] = records.sorted {
        $0.record.en.localizedCaseInsensitiveCompare($1.record.en) == .orderedAscending
    }

    private static let recordsByCountry: [String: [PrecomputedCity]] = {
        var result: [String: [PrecomputedCity]] = [:]
        for city in allRecordsSortedByEN {
            result[city.record.country, default: []].append(city)
        }
        return result
    }()

    static func searchFold(_ raw: String) -> String {
        var result = raw.lowercased()
        result = result.replacingOccurrences(of: "ł", with: "l")
        result = result.replacingOccurrences(of: "Ł", with: "l")
        result = result.replacingOccurrences(of: "ß", with: "ss")
        result = result.replacingOccurrences(of: "ё", with: "е")
        result = result.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func search(
        _ query: String,
        preferredCountry: String?,
        existingCities: [(city: String, country: String?, count: Int)],
        limit: Int = 30
    ) -> [CitySuggestion] {
        let normalizedQuery = searchFold(query)
        var suggestions: [CitySuggestion] = []
        var seen = Set<String>()
        let preferred = preferredCountry?.uppercased()

        let orderedExisting = existingCities.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.city.localizedCaseInsensitiveCompare($1.city) == .orderedAscending
        }
        for existing in orderedExisting {
            guard normalizedQuery.isEmpty || matches(normalizedQuery, city: existing.city, country: existing.country) else { continue }
            let canonical = canonicalize(existing.city, countryCode: existing.country)
            let key = "\(canonical.country ?? "")|\(searchFold(canonical.city))"
            guard seen.insert(key).inserted else { continue }
            if let preferred, existing.country?.uppercased() != preferred { continue }
            suggestions.append(CitySuggestion(record: nil, city: canonical.city, country: canonical.country, existingCount: existing.count))
            if suggestions.count >= max(0, limit) { break }
        }

        let matching: [PrecomputedCity]
        if normalizedQuery.isEmpty {
            matching = preferred.flatMap { recordsByCountry[$0] } ?? allRecordsSortedByEN
        } else {
            matching = records.filter { city in
                if let preferred, city.record.country.uppercased() != preferred { return false }
                return matches(normalizedQuery, record: city)
            }.sorted { lhs, rhs in
                let lhsPreferred = preferred != nil && lhs.record.country.uppercased() == preferred
                let rhsPreferred = preferred != nil && rhs.record.country.uppercased() == preferred
                if lhsPreferred != rhsPreferred { return lhsPreferred }
                let lhsPrefix = isPrefixMatch(normalizedQuery, record: lhs)
                let rhsPrefix = isPrefixMatch(normalizedQuery, record: rhs)
                if lhsPrefix != rhsPrefix { return lhsPrefix }
                return lhs.record.en.localizedCaseInsensitiveCompare(rhs.record.en) == .orderedAscending
            }
        }

        for city in matching {
            let record = city.record
            let key = "\(record.country)|\(city.foldedEN)"
            guard seen.insert(key).inserted else { continue }
            suggestions.append(CitySuggestion(
                record: record,
                city: record.en,
                country: record.country,
                existingCount: 0
            ))
            if suggestions.count >= max(0, limit) { break }
        }
        return suggestions
    }

    static func canonicalize(_ raw: String, countryCode: String?) -> (city: String, country: String?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", nil) }
        let lookupKey = trimmed.lowercased()
            .replacingOccurrences(of: "ł", with: "l")
            .replacingOccurrences(of: "ß", with: "ss")
            .replacingOccurrences(of: "ё", with: "е")
        if lookupKey == "kraków" || lookupKey == "krakow" || lookupKey == "cracow" || lookupKey == "краков" {
            return ("Krakow", "PL")
        }
        if lookupKey == "lodz" || lookupKey == "lod" || lookupKey == "lodź" || lookupKey == "lódź" || lookupKey == "lodz'" || lookupKey == "лодзь" || lookupKey == "лодз" {
            return ("Lodz", "PL")
        }
        if lookupKey == "brest" {
            if let country = countryCode?.uppercased(), country == "BY" {
                return ("Brest", "BY")
            }
            if let country = countryCode?.uppercased(), country == "FR" {
                return ("Brest", "FR")
            }
            return ("Brest", nil)
        }
        var matches = recordsByFoldedName[lookupKey] ?? []
        if matches.isEmpty {
            matches = records.filter { city in
                ([city.record.en, city.record.ru] + city.record.aliases).contains { value in
                    value.lowercased()
                        .replacingOccurrences(of: "ł", with: "l")
                        .replacingOccurrences(of: "ß", with: "ss")
                        .replacingOccurrences(of: "ё", with: "е")
                        .trimmingCharacters(in: .whitespacesAndNewlines) == lookupKey
                } || [city.foldedEN, city.foldedRU].contains(lookupKey)
                    || city.foldedAliases.contains(lookupKey)
            }
        }
        if let countryCode = countryCode?.uppercased().trimmingCharacters(in: .whitespacesAndNewlines),
           !countryCode.isEmpty {
            let countryMatches = matches.filter { $0.record.country == countryCode }
            if !countryMatches.isEmpty { matches = countryMatches }
        }
        let unique = Set(matches.map(\.record))
        if unique.count == 1, let match = unique.first {
            return (match.en, match.country)
        }
        return (trimmed, CountryCatalog.normalize(countryCode ?? "") )
    }

    static func displayName(for rawCity: String, countryCode: String?) -> String {
        canonicalize(rawCity, countryCode: countryCode).city
    }

    private static func matches(_ foldedQuery: String, city: String, country: String?) -> Bool {
        let lookupKey = city.lowercased()
            .replacingOccurrences(of: "ł", with: "l")
            .replacingOccurrences(of: "ß", with: "ss")
            .replacingOccurrences(of: "ё", with: "е")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if lookupKey.contains(foldedQuery) { return true }
        return recordMatches(foldedQuery, country: country, city: city)
    }

    private static func matches(_ foldedQuery: String, record: PrecomputedCity) -> Bool {
        [record.foldedEN, record.foldedRU].contains {
            $0.hasPrefix(foldedQuery) || $0.contains(foldedQuery)
        } || record.foldedAliases.contains {
            let folded = $0
            return folded.hasPrefix(foldedQuery) || folded.contains(foldedQuery)
        }
    }

    private static func isPrefixMatch(_ foldedQuery: String, record: PrecomputedCity) -> Bool {
        [record.foldedEN, record.foldedRU].contains { $0.hasPrefix(foldedQuery) }
            || record.foldedAliases.contains { $0.hasPrefix(foldedQuery) }
    }

    private static func recordMatches(_ foldedQuery: String, country: String?, city: String) -> Bool {
        let lookupKey = city.lowercased()
            .replacingOccurrences(of: "ł", with: "l")
            .replacingOccurrences(of: "ß", with: "ss")
            .replacingOccurrences(of: "ё", with: "е")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return records.contains { record in
            (country == nil || record.record.country == country?.uppercased())
                && record.foldedEN == lookupKey
                && ([record.foldedEN, record.foldedRU] + record.foldedAliases).contains { $0.contains(foldedQuery) }
        }
    }
}

struct CityAutocompleteField: View {
    @Binding var text: String
    @Binding var countryCode: String
    var existingCities: [(city: String, country: String?, count: Int)] = []

    @State private var searchText = ""
    @State private var isPresented = false
    @State private var suggestions: [CitySuggestion] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField("Город", text: $text)
                .textFieldStyle(.roundedBorder)
                .onChange(of: text) { _, newValue in
                    searchText = newValue
                    isPresented = !newValue.isEmpty
                    suggestions = isPresented
                        ? CityCatalog.search(
                            searchText,
                            preferredCountry: CountryCatalog.normalize(countryCode),
                            existingCities: existingCities,
                            limit: 30
                        )
                        : []
                }
                .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(suggestions) { suggestion in
                                    Button {
                                        text = suggestion.city
                                        if countryCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                           let country = suggestion.country {
                                            countryCode = country
                                        }
                                        isPresented = false
                                    } label: {
                                        HStack(spacing: 6) {
                                            Text(suggestion.city)
                                            if let record = suggestion.record,
                                               record.ru != suggestion.city {
                                                Text("· \(record.ru)")
                                                    .foregroundStyle(.secondary)
                                            }
                                            if let country = suggestion.country,
                                               let entry = CountryCatalog.entry(for: country) {
                                                Text(entry.flag)
                                                Text(entry.nameRU)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.vertical, 3)
                                }
                            }
                        }
                        .frame(width: 310, height: 250)
                    }
                    .padding(8)
                }
        }
    }
}
