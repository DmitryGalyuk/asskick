import Foundation
import SwiftUI

struct CountryEntry: Identifiable, Hashable, Sendable {
    let alpha2: String
    let alpha3: String
    let nameRU: String
    let nameEN: String
    let dialCodes: [String]
    let aliases: [String]
    let foldedNameRU: String
    let foldedNameEN: String
    let foldedAliases: [String]
    let foldedDialCodes: [String]
    var id: String { alpha2 }
    var flag: String { CountryCatalog.flag(for: alpha2) }
}

enum CountryCatalog {
    private static let alpha3ByAlpha2: [String: String] = [
        "AD": "AND",
        "AE": "ARE",
        "AF": "AFG",
        "AG": "ATG",
        "AI": "AIA",
        "AL": "ALB",
        "AM": "ARM",
        "AO": "AGO",
        "AQ": "ATA",
        "AR": "ARG",
        "AS": "ASM",
        "AT": "AUT",
        "AU": "AUS",
        "AW": "ABW",
        "AX": "ALA",
        "AZ": "AZE",
        "BA": "BIH",
        "BB": "BRB",
        "BD": "BGD",
        "BE": "BEL",
        "BF": "BFA",
        "BG": "BGR",
        "BH": "BHR",
        "BI": "BDI",
        "BJ": "BEN",
        "BL": "BLM",
        "BM": "BMU",
        "BN": "BRN",
        "BO": "BOL",
        "BQ": "BES",
        "BR": "BRA",
        "BS": "BHS",
        "BT": "BTN",
        "BV": "BVT",
        "BW": "BWA",
        "BY": "BLR",
        "BZ": "BLZ",
        "CA": "CAN",
        "CC": "CCK",
        "CD": "COD",
        "CF": "CAF",
        "CG": "COG",
        "CH": "CHE",
        "CI": "CIV",
        "CK": "COK",
        "CL": "CHL",
        "CM": "CMR",
        "CN": "CHN",
        "CO": "COL",
        "CR": "CRI",
        "CU": "CUB",
        "CV": "CPV",
        "CW": "CUW",
        "CX": "CXR",
        "CY": "CYP",
        "CZ": "CZE",
        "DE": "DEU",
        "DJ": "DJI",
        "DK": "DNK",
        "DM": "DMA",
        "DO": "DOM",
        "DZ": "DZA",
        "EC": "ECU",
        "EE": "EST",
        "EG": "EGY",
        "EH": "ESH",
        "ER": "ERI",
        "ES": "ESP",
        "ET": "ETH",
        "FI": "FIN",
        "FJ": "FJI",
        "FK": "FLK",
        "FM": "FSM",
        "FO": "FRO",
        "FR": "FRA",
        "GA": "GAB",
        "GB": "GBR",
        "GD": "GRD",
        "GE": "GEO",
        "GF": "GUF",
        "GG": "GGY",
        "GH": "GHA",
        "GI": "GIB",
        "GL": "GRL",
        "GM": "GMB",
        "GN": "GIN",
        "GP": "GLP",
        "GQ": "GNQ",
        "GR": "GRC",
        "GS": "SGS",
        "GT": "GTM",
        "GU": "GUM",
        "GW": "GNB",
        "GY": "GUY",
        "HK": "HKG",
        "HM": "HMD",
        "HN": "HND",
        "HR": "HRV",
        "HT": "HTI",
        "HU": "HUN",
        "ID": "IDN",
        "IE": "IRL",
        "IL": "ISR",
        "IM": "IMN",
        "IN": "IND",
        "IO": "IOT",
        "IQ": "IRQ",
        "IR": "IRN",
        "IS": "ISL",
        "IT": "ITA",
        "JE": "JEY",
        "JM": "JAM",
        "JO": "JOR",
        "JP": "JPN",
        "KE": "KEN",
        "KG": "KGZ",
        "KH": "KHM",
        "KI": "KIR",
        "KM": "COM",
        "KN": "KNA",
        "KP": "PRK",
        "KR": "KOR",
        "KW": "KWT",
        "KY": "CYM",
        "KZ": "KAZ",
        "LA": "LAO",
        "LB": "LBN",
        "LC": "LCA",
        "LI": "LIE",
        "LK": "LKA",
        "LR": "LBR",
        "LS": "LSO",
        "LT": "LTU",
        "LU": "LUX",
        "LV": "LVA",
        "LY": "LBY",
        "MA": "MAR",
        "MC": "MCO",
        "MD": "MDA",
        "ME": "MNE",
        "MF": "MAF",
        "MG": "MDG",
        "MH": "MHL",
        "MK": "MKD",
        "ML": "MLI",
        "MM": "MMR",
        "MN": "MNG",
        "MO": "MAC",
        "MP": "MNP",
        "MQ": "MTQ",
        "MR": "MRT",
        "MS": "MSR",
        "MT": "MLT",
        "MU": "MUS",
        "MV": "MDV",
        "MW": "MWI",
        "MX": "MEX",
        "MY": "MYS",
        "MZ": "MOZ",
        "NA": "NAM",
        "NC": "NCL",
        "NE": "NER",
        "NF": "NFK",
        "NG": "NGA",
        "NI": "NIC",
        "NL": "NLD",
        "NO": "NOR",
        "NP": "NPL",
        "NR": "NRU",
        "NU": "NIU",
        "NZ": "NZL",
        "OM": "OMN",
        "PA": "PAN",
        "PE": "PER",
        "PF": "PYF",
        "PG": "PNG",
        "PH": "PHL",
        "PK": "PAK",
        "PL": "POL",
        "PM": "SPM",
        "PN": "PCN",
        "PR": "PRI",
        "PS": "PSE",
        "PT": "PRT",
        "PW": "PLW",
        "PY": "PRY",
        "QA": "QAT",
        "RE": "REU",
        "RO": "ROU",
        "RS": "SRB",
        "RU": "RUS",
        "RW": "RWA",
        "SA": "SAU",
        "SB": "SLB",
        "SC": "SYC",
        "SD": "SDN",
        "SE": "SWE",
        "SG": "SGP",
        "SH": "SHN",
        "SI": "SVN",
        "SJ": "SJM",
        "SK": "SVK",
        "SL": "SLE",
        "SM": "SMR",
        "SN": "SEN",
        "SO": "SOM",
        "SR": "SUR",
        "SS": "SSD",
        "ST": "STP",
        "SV": "SLV",
        "SX": "SXM",
        "SY": "SYR",
        "SZ": "SWZ",
        "TC": "TCA",
        "TD": "TCD",
        "TF": "ATF",
        "TG": "TGO",
        "TH": "THA",
        "TJ": "TJK",
        "TK": "TKL",
        "TL": "TLS",
        "TM": "TKM",
        "TN": "TUN",
        "TO": "TON",
        "TR": "TUR",
        "TT": "TTO",
        "TV": "TUV",
        "TW": "TWN",
        "TZ": "TZA",
        "UA": "UKR",
        "UG": "UGA",
        "UM": "UMI",
        "US": "USA",
        "UY": "URY",
        "UZ": "UZB",
        "VA": "VAT",
        "VC": "VCT",
        "VE": "VEN",
        "VG": "VGB",
        "VI": "VIR",
        "VN": "VNM",
        "VU": "VUT",
        "WF": "WLF",
        "WS": "WSM",
        "YE": "YEM",
        "YT": "MYT",
        "ZA": "ZAF",
        "ZM": "ZMB",
        "ZW": "ZWE",
]

    private static let dialCodesByAlpha2: [String: [String]] = [
        "AD": ["376"],
        "AE": ["971"],
        "AF": ["93"],
        "AG": ["1"],
        "AI": ["1"],
        "AL": ["355"],
        "AM": ["374"],
        "AO": ["244"],
        "AR": ["54"],
        "AS": ["1"],
        "AT": ["43"],
        "AU": ["61"],
        "AW": ["297"],
        "AX": ["358"],
        "AZ": ["994"],
        "BA": ["387"],
        "BB": ["1"],
        "BD": ["880"],
        "BE": ["32"],
        "BF": ["226"],
        "BG": ["359"],
        "BH": ["973"],
        "BI": ["257"],
        "BJ": ["229"],
        "BL": ["590"],
        "BM": ["1"],
        "BN": ["673"],
        "BO": ["591"],
        "BQ": ["599"],
        "BR": ["55"],
        "BS": ["1"],
        "BT": ["975"],
        "BW": ["267"],
        "BY": ["375"],
        "BZ": ["501"],
        "CA": ["1"],
        "CC": ["61"],
        "CD": ["243"],
        "CF": ["236"],
        "CG": ["242"],
        "CH": ["41"],
        "CI": ["225"],
        "CK": ["682"],
        "CL": ["56"],
        "CM": ["237"],
        "CN": ["86"],
        "CO": ["57"],
        "CR": ["506"],
        "CU": ["53"],
        "CV": ["238"],
        "CW": ["599"],
        "CX": ["61"],
        "CY": ["357"],
        "CZ": ["420"],
        "DE": ["49"],
        "DJ": ["253"],
        "DK": ["45"],
        "DM": ["1"],
        "DO": ["1"],
        "DZ": ["213"],
        "EC": ["593"],
        "EE": ["372"],
        "EG": ["20"],
        "EH": ["212"],
        "ER": ["291"],
        "ES": ["34"],
        "ET": ["251"],
        "FI": ["358"],
        "FJ": ["679"],
        "FK": ["500"],
        "FM": ["691"],
        "FO": ["298"],
        "FR": ["33"],
        "GA": ["241"],
        "GB": ["44"],
        "GD": ["1"],
        "GE": ["995"],
        "GF": ["594"],
        "GG": ["44"],
        "GH": ["233"],
        "GI": ["350"],
        "GL": ["299"],
        "GM": ["220"],
        "GN": ["224"],
        "GP": ["590"],
        "GQ": ["240"],
        "GR": ["30"],
        "GT": ["502"],
        "GU": ["1"],
        "GW": ["245"],
        "GY": ["592"],
        "HK": ["852"],
        "HN": ["504"],
        "HR": ["385"],
        "HT": ["509"],
        "HU": ["36"],
        "ID": ["62"],
        "IE": ["353"],
        "IL": ["972"],
        "IM": ["44"],
        "IN": ["91"],
        "IO": ["246"],
        "IQ": ["964"],
        "IR": ["98"],
        "IS": ["354"],
        "IT": ["39"],
        "JE": ["44"],
        "JM": ["1"],
        "JO": ["962"],
        "JP": ["81"],
        "KE": ["254"],
        "KG": ["996"],
        "KH": ["855"],
        "KI": ["686"],
        "KM": ["269"],
        "KN": ["1"],
        "KP": ["850"],
        "KR": ["82"],
        "KW": ["965"],
        "KY": ["1"],
        "KZ": ["7"],
        "LA": ["856"],
        "LB": ["961"],
        "LC": ["1"],
        "LI": ["423"],
        "LK": ["94"],
        "LR": ["231"],
        "LS": ["266"],
        "LT": ["370"],
        "LU": ["352"],
        "LV": ["371"],
        "LY": ["218"],
        "MA": ["212"],
        "MC": ["377"],
        "MD": ["373"],
        "ME": ["382"],
        "MF": ["590"],
        "MG": ["261"],
        "MH": ["692"],
        "MK": ["389"],
        "ML": ["223"],
        "MM": ["95"],
        "MN": ["976"],
        "MO": ["853"],
        "MP": ["1"],
        "MQ": ["596"],
        "MR": ["222"],
        "MS": ["1"],
        "MT": ["356"],
        "MU": ["230"],
        "MV": ["960"],
        "MW": ["265"],
        "MX": ["52"],
        "MY": ["60"],
        "MZ": ["258"],
        "NA": ["264"],
        "NC": ["687"],
        "NE": ["227"],
        "NF": ["672"],
        "NG": ["234"],
        "NI": ["505"],
        "NL": ["31"],
        "NO": ["47"],
        "NP": ["977"],
        "NR": ["674"],
        "NU": ["683"],
        "NZ": ["64"],
        "OM": ["968"],
        "PA": ["507"],
        "PE": ["51"],
        "PF": ["689"],
        "PG": ["675"],
        "PH": ["63"],
        "PK": ["92"],
        "PL": ["48"],
        "PM": ["508"],
        "PR": ["1"],
        "PS": ["970"],
        "PT": ["351"],
        "PW": ["680"],
        "PY": ["595"],
        "QA": ["974"],
        "RE": ["262"],
        "RO": ["40"],
        "RS": ["381"],
        "RU": ["7"],
        "RW": ["250"],
        "SA": ["966"],
        "SB": ["677"],
        "SC": ["248"],
        "SD": ["249"],
        "SE": ["46"],
        "SG": ["65"],
        "SH": ["290"],
        "SI": ["386"],
        "SJ": ["47"],
        "SK": ["421"],
        "SL": ["232"],
        "SM": ["378"],
        "SN": ["221"],
        "SO": ["252"],
        "SR": ["597"],
        "SS": ["211"],
        "ST": ["239"],
        "SV": ["503"],
        "SX": ["1"],
        "SY": ["963"],
        "SZ": ["268"],
        "TC": ["1"],
        "TD": ["235"],
        "TG": ["228"],
        "TH": ["66"],
        "TJ": ["992"],
        "TK": ["690"],
        "TL": ["670"],
        "TM": ["993"],
        "TN": ["216"],
        "TO": ["676"],
        "TR": ["90"],
        "TT": ["1"],
        "TV": ["688"],
        "TW": ["886"],
        "TZ": ["255"],
        "UA": ["380"],
        "UG": ["256"],
        "US": ["1"],
        "UY": ["598"],
        "UZ": ["998"],
        "VA": ["39"],
        "VC": ["1"],
        "VE": ["58"],
        "VG": ["1"],
        "VI": ["1"],
        "VN": ["84"],
        "VU": ["678"],
        "WF": ["681"],
        "WS": ["685"],
        "YE": ["967"],
        "YT": ["262"],
        "ZA": ["27"],
        "ZM": ["260"],
        "ZW": ["263"],
]

    static let entries: [CountryEntry] = Locale.isoRegionCodes.compactMap { code in
        guard let alpha3 = alpha3ByAlpha2[code] else { return nil }
        let ru = Locale(identifier: "ru_RU").localizedString(forRegionCode: code) ?? code
        let en = Locale(identifier: "en_US").localizedString(forRegionCode: code) ?? code
        let dialCodes = dialCodesByAlpha2[code] ?? []
        let aliases = aliases(for: code)
        return CountryEntry(
            alpha2: code,
            alpha3: alpha3,
            nameRU: ru,
            nameEN: en,
            dialCodes: dialCodes,
            aliases: aliases,
            foldedNameRU: searchFold(ru),
            foldedNameEN: searchFold(en),
            foldedAliases: aliases.map(searchFold),
            foldedDialCodes: dialCodes.map(searchFold)
        )
    }.sorted { $0.nameRU.localizedCaseInsensitiveCompare($1.nameRU) == .orderedAscending }

    private static let entryByAlpha2: [String: CountryEntry] = Dictionary(
        uniqueKeysWithValues: entries.map { ($0.alpha2, $0) }
    )
    private static let entryByAlpha3: [String: CountryEntry] = Dictionary(
        uniqueKeysWithValues: entries.map { ($0.alpha3, $0) }
    )
    private static let entryByNormalizedName: [String: [CountryEntry]] = {
        var result: [String: [CountryEntry]] = [:]
        for entry in entries {
            for value in [entry.foldedNameRU, entry.foldedNameEN] + entry.foldedAliases {
                result[value, default: []].append(entry)
            }
            for value in [entry.nameRU, entry.nameEN] + entry.aliases + [entry.alpha2, entry.alpha3] {
                let lookupKey = value.lowercased()
                    .replacingOccurrences(of: "ł", with: "l")
                    .replacingOccurrences(of: "ß", with: "ss")
                    .replacingOccurrences(of: "ё", with: "е")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                result[lookupKey, default: []].append(entry)
            }
        }
        return result
    }()
    private static let dialCodeLookup: [String: String] = {
        var result: [String: String] = [:]
        for entry in entries {
            for dialCode in entry.dialCodes where result[dialCode] == nil {
                result[dialCode] = entry.alpha2
            }
        }
        return result
    }()
    private static let emptySearchEntries: [CountryEntry] = {
        let popular = ["PL", "BY", "UA", "DE", "LT", "LV", "EE", "GE", "KZ", "RU", "US", "GB"]
        let popularEntries = popular.compactMap { entryByAlpha2[$0] }
        let remainder = entries.filter { !popular.contains($0.alpha2) }
        return popularEntries + remainder
    }()

    static func entry(for alpha2: String) -> CountryEntry? {
        let normalized = alpha2.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return entryByAlpha2[normalized]
    }

    static func flag(for alpha2: String) -> String {
        guard alpha2.count == 2 else { return "" }
        var result = ""
        for scalar in alpha2.unicodeScalars {
            let value = scalar.value
            if let regional = UnicodeScalar(0x1F1E6 + value - 65) { result.append(Character(String(regional))) }
        }
        return result
    }

    static func search(_ query: String, limit: Int = 30) -> [CountryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return Array(emptySearchEntries.prefix(max(0, limit)))
        }
        let folded = searchFold(trimmed)
        let dialQuery = trimmed.replacingOccurrences(of: "+", with: "")
        return entries.compactMap { entry -> (entry: CountryEntry, exactCode: Bool)? in
            let exactCode = entry.alpha2.lowercased() == folded || entry.alpha3.lowercased() == folded
            let values = [entry.foldedNameRU, entry.foldedNameEN, entry.alpha2.lowercased(), entry.alpha3.lowercased()] + entry.foldedAliases + entry.dialCodes
            guard values.contains(where: { $0.contains(folded) || (!dialQuery.isEmpty && $0.hasSuffix(dialQuery)) }) else { return nil }
            return (entry, exactCode)
        }.sorted { lhs, rhs in
            if lhs.exactCode != rhs.exactCode { return lhs.exactCode }
            return lhs.entry.nameRU.localizedCaseInsensitiveCompare(rhs.entry.nameRU) == .orderedAscending
        }.prefix(max(0, limit)).map(\.entry)
    }

    static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let upper = trimmed.uppercased()
        if upper.hasPrefix("+") { return detectCountry(fromPhone: upper) }
        if upper.count == 2, let direct = entryByAlpha2[upper] { return direct.alpha2 }
        if upper.count == 3, let direct = entryByAlpha3[upper] { return direct.alpha2 }
        let lookupKey = trimmed.lowercased()
            .replacingOccurrences(of: "ł", with: "l")
            .replacingOccurrences(of: "ß", with: "ss")
            .replacingOccurrences(of: "ё", with: "е")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if lookupKey == "польша" || lookupKey == "poland" { return "PL" }
        var matches = entryByNormalizedName[lookupKey] ?? []
        if matches.isEmpty {
            matches = entries.filter { entry in
                ([entry.nameRU, entry.nameEN] + entry.aliases).contains { value in
                    value.lowercased()
                        .replacingOccurrences(of: "ł", with: "l")
                        .replacingOccurrences(of: "ß", with: "ss")
                        .replacingOccurrences(of: "ё", with: "е")
                        .trimmingCharacters(in: .whitespacesAndNewlines) == lookupKey
                }
            }
        }
        return matches.count == 1 ? matches[0].alpha2 : nil
    }

    static func detectCountry(fromPhone raw: String) -> String? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("00") { cleaned = "+" + String(cleaned.dropFirst(2)) }
        guard cleaned.hasPrefix("+") else { return nil }
        let digits = cleaned.dropFirst().unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }.map(String.init).joined()
        guard !digits.isEmpty else { return nil }
        if digits.hasPrefix("1") { return "US" }
        if digits.hasPrefix("44") { return "GB" }
        if digits.hasPrefix("76") || digits.hasPrefix("77") { return "KZ" }
        if digits == "7" { return nil }
        if digits.hasPrefix("7") {
            let second = digits.dropFirst().prefix(1)
            return (second == "6" || second == "7") ? "KZ" : "RU"
        }
        var longestCountry: String?
        for length in stride(from: digits.count, through: 1, by: -1) {
            let prefix = String(digits.prefix(length))
            if let country = dialCodeLookup[prefix] {
                longestCountry = country
                break
            }
        }
        return longestCountry
    }

    static func searchFold(_ raw: String) -> String {
        var result = raw.lowercased().replacingOccurrences(of: "ł", with: "l").replacingOccurrences(of: "Ł", with: "l").replacingOccurrences(of: "ß", with: "ss").replacingOccurrences(of: "ё", with: "е")
        result = result.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func aliases(for code: String) -> [String] {
        switch code {
        case "BY": return ["рб"]
        case "US": return ["сша", "америка", "usa"]
        case "GB": return ["великобритания", "англия", "uk", "британия"]
        case "AE": return ["оаэ", "эмираты"]
        case "NL": return ["голландия", "нидерланды"]
        case "CZ": return ["чехия"]
        case "KZ": return ["кз"]
        case "RU": return ["рф"]
        default: return []
        }
    }
}

struct CountryPickerField: View {
    @Binding var selection: String
    @State private var searchText = ""
    @State private var isPresented = false
    @State private var suggestions: [CountryEntry] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                isPresented.toggle()
                if isPresented {
                    suggestions = CountryCatalog.search(searchText)
                }
            } label: {
                HStack {
                    if let entry = CountryCatalog.entry(for: selection) { Text("\(entry.flag) \(entry.nameRU)") } else { Text("Выбрать страну") }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down")
                }.frame(maxWidth: .infinity)
            }.buttonStyle(.bordered).popover(isPresented: $isPresented) {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Поиск страны", text: $searchText)
                        .textFieldStyle(.roundedBorder)
                        .onChange(of: searchText) { _, newValue in
                            suggestions = CountryCatalog.search(newValue)
                        }
                    Button("Очистить") { selection = ""; isPresented = false }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(suggestions) { entry in
                            Button { selection = entry.alpha2; isPresented = false } label: { Text("\(entry.flag) \(entry.nameRU) · \(entry.alpha2)").frame(maxWidth: .infinity, alignment: .leading) }.buttonStyle(.plain).padding(.vertical, 3)
                        }
                    } }.frame(height: 280)
                }.padding(10).frame(width: 260)
            }
        }
    }
}
