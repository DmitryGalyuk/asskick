import Foundation
import GRDB

/// Quick interest filter options used in ContactsTableView and SQL generation.
enum InterestQuickFilter: CaseIterable, Hashable, Sendable {
    case all
    case productYes
    case businessYes
    case eitherYes

    var title: String {
        switch self {
        case .all: return "Интерес: Все"
        case .productYes: return "Продукт: Да"
        case .businessYes: return "Бизнес: Да"
        case .eitherYes: return "Продукт или Бизнес"
        }
    }
}

/// Validation and execution errors for custom Smart List SQL queries.
enum SmartListSQLError: LocalizedError, Equatable {
    case emptyQuery
    case multipleStatements
    case mustStartWithSelectOrWith
    case forbiddenKeyword(String)
    case invalidColumnCount(Int)
    case invalidColumnType
    case sqliteError(String)

    var errorDescription: String? {
        switch self {
        case .emptyQuery:
            return "Введите SQL-запрос."
        case .multipleStatements:
            return "Разрешён только один SQL-запрос (символ ';' внутри запроса запрещён)."
        case .mustStartWithSelectOrWith:
            return "Разрешены только read-only запросы, начинающиеся с SELECT или WITH."
        case .forbiddenKeyword(let keyword):
            return "Запрещённая операция «\(keyword)»: разрешены только read-only запросы (SELECT / WITH)."
        case .invalidColumnCount(let count):
            return "Запрос должен возвращать ровно 1 столбец с ID контакта (сейчас столбцов: \(count))."
        case .invalidColumnType:
            return "Столбец результата должен содержать целочисленные ID контактов (Int64)."
        case .sqliteError(let detail):
            return "Ошибка SQL: \(detail)"
        }
    }
}

/// Validates and executes read-only SQL queries for custom Smart Lists and builds SQL from UI filters.
enum SmartListSQLService {
    private static let forbiddenKeywords: Set<String> = [
        "INSERT",
        "UPDATE",
        "DELETE",
        "DROP",
        "ALTER",
        "ATTACH",
        "DETACH",
        "PRAGMA",
        "REPLACE",
        "CREATE",
        "VACUUM",
        "REINDEX",
        "ANALYZE",
        "TRIGGER",
        "BEGIN",
        "COMMIT",
        "ROLLBACK",
        "SAVEPOINT",
        "RELEASE"
    ]

    /// Validates that `rawSQL` is a single read-only SELECT/WITH query without mutating keywords.
    /// Returns normalized SQL ready for execution.
    @discardableResult
    static func validateAndNormalize(_ rawSQL: String) throws -> String {
        let trimmedRaw = rawSQL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRaw.isEmpty else {
            throw SmartListSQLError.emptyQuery
        }

        var sanitized = stripCommentsAndStringLiterals(from: trimmedRaw)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if sanitized.hasSuffix(";") {
            sanitized.removeLast()
            sanitized = sanitized.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if sanitized.contains(";") {
            throw SmartListSQLError.multipleStatements
        }

        let tokens = extractWordTokens(from: sanitized)
        guard let firstToken = tokens.first?.uppercased() else {
            throw SmartListSQLError.emptyQuery
        }

        for token in tokens {
            let upper = token.uppercased()
            if forbiddenKeywords.contains(upper) {
                throw SmartListSQLError.forbiddenKeyword(upper)
            }
        }

        guard firstToken == "SELECT" || firstToken == "WITH" else {
            throw SmartListSQLError.mustStartWithSelectOrWith
        }

        var executableSQL = trimmedRaw
        if executableSQL.hasSuffix(";") {
            executableSQL.removeLast()
            executableSQL = executableSQL.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return executableSQL
    }

    /// Executes a validated read-only SQL query and returns unique existing contact IDs in query order.
    static func execute(sql rawSQL: String, in db: Database) throws -> [Int64] {
        let cleanedSQL = try validateAndNormalize(rawSQL)

        do {
            let statement = try db.makeStatement(sql: cleanedSQL)
            guard statement.columnCount == 1 else {
                throw SmartListSQLError.invalidColumnCount(statement.columnCount)
            }

            let rows = try Row.fetchAll(statement)
            var orderedIDs: [Int64] = []
            var seen: Set<Int64> = []

            for row in rows {
                let dbValue: DatabaseValue = row[0]
                if dbValue.isNull {
                    continue
                }
                guard let contactID = Int64.fromDatabaseValue(dbValue) else {
                    throw SmartListSQLError.invalidColumnType
                }
                if seen.insert(contactID).inserted {
                    orderedIDs.append(contactID)
                }
            }

            let existingIDs = try Set(Int64.fetchAll(db, sql: "SELECT id FROM contacts"))
            return orderedIDs.filter { existingIDs.contains($0) }
        } catch let error as SmartListSQLError {
            throw error
        } catch let dbError as GRDB.DatabaseError {
            throw SmartListSQLError.sqliteError(dbError.message ?? dbError.localizedDescription)
        } catch {
            throw SmartListSQLError.sqliteError(error.localizedDescription)
        }
    }

    /// Builds an equivalent `SELECT c.id FROM contacts c ...` SQL query from active UI filters.
    static func buildFilterSQL(
        sidebarSelection: SidebarSelection = .allContacts,
        baseSmartListSQL: String? = nil,
        searchText: String = "",
        locationFilter: String = "",
        relationshipFilter: RelationshipLevel? = nil,
        stageFilter: ContactStage? = nil,
        interestFilter: InterestQuickFilter = .all,
        hideDoNotDisturb: Bool = false,
        locationSelection: FilterSelection<String> = .all,
        relationshipSelection: FilterSelection<RelationshipLevel> = .all,
        stageSelection: FilterSelection<ContactStage> = .all,
        interestSelection: FilterSelection<InterestQuickFilter> = .all
    ) -> String {
        var conditions: [String] = []

        switch sidebarSelection {
        case .warmProduct:
            conditions.append("c.interest_product = 'yes'")
        case .warmBusiness:
            conditions.append("c.interest_business = 'yes'")
        case .clients:
            conditions.append("c.stage = 'client'")
        case .partners:
            conditions.append("c.stage = 'partner'")
        case .stale30Days:
            conditions.append("(c.last_interaction_at IS NULL OR c.last_interaction_at < strftime('%s', 'now', '-30 days'))")
        case .smartList:
            if let baseSQL = Normalization.nilIfBlank(baseSmartListSQL),
               let normalizedBase = try? validateAndNormalize(baseSQL) {
                conditions.append("c.id IN (\(normalizedBase))")
            }
        default:
            break
        }

        if let ftsQuery = Normalization.buildFTSPrefixQuery(from: searchText) {
            let escapedFTS = escapeSQLLiteral(ftsQuery)
            conditions.append("c.id IN (SELECT DISTINCT contact_id FROM search_index WHERE search_index MATCH '\(escapedFTS)')")
        }

        let countryExpr = "TRIM(COALESCE(c.country_code, ''))"
        let cityExpr = "TRIM(COALESCE(c.city, ''))"
        let locationExpr = "TRIM(CASE WHEN \(countryExpr) != '' THEN \(countryExpr) ELSE '' END || CASE WHEN \(countryExpr) != '' AND \(cityExpr) != '' THEN ', ' ELSE '' END || CASE WHEN \(cityExpr) != '' THEN \(cityExpr) ELSE '' END)"
        if let trimmedLocation = Normalization.nilIfBlank(locationFilter) {
            let escapedRaw = escapeSQLLikeLiteral(trimmedLocation)
            let escapedLower = escapeSQLLikeLiteral(trimmedLocation.lowercased())
            if escapedRaw == escapedLower {
                conditions.append("(LOWER(\(locationExpr)) LIKE '%\(escapedLower)%' ESCAPE '\\')")
            } else {
                conditions.append("(\(locationExpr) LIKE '%\(escapedRaw)%' ESCAPE '\\' OR LOWER(\(locationExpr)) LIKE '%\(escapedLower)%' ESCAPE '\\')")
            }
        }

        if let condition = filterSelectionCondition(
            locationSelection,
            blankCondition: "\(locationExpr) = ''",
            valueCondition: { "\(locationExpr) = '\(escapeSQLLiteral($0))'" }
        ) {
            conditions.append(condition)
        }

        if let relationshipFilter {
            conditions.append("c.relationship_level = '\(escapeSQLLiteral(relationshipFilter.rawValue))'")
        }
        if let condition = filterSelectionCondition(
            relationshipSelection,
            blankCondition: "0",
            valueCondition: { "c.relationship_level = '\(escapeSQLLiteral($0.rawValue))'" }
        ) {
            conditions.append(condition)
        }

        if let stageFilter {
            conditions.append("c.stage = '\(escapeSQLLiteral(stageFilter.rawValue))'")
        }
        if let condition = filterSelectionCondition(
            stageSelection,
            blankCondition: "0",
            valueCondition: { "c.stage = '\(escapeSQLLiteral($0.rawValue))'" }
        ) {
            conditions.append(condition)
        }

        switch interestFilter {
        case .all:
            break
        case .productYes:
            conditions.append("c.interest_product = 'yes'")
        case .businessYes:
            conditions.append("c.interest_business = 'yes'")
        case .eitherYes:
            conditions.append("(c.interest_product = 'yes' OR c.interest_business = 'yes')")
        }
        if let condition = filterSelectionCondition(
            interestSelection,
            blankCondition: "c.interest_product = 'none' AND c.interest_business = 'none'",
            valueCondition: { filter in
                switch filter {
                case .all:
                    return "1"
                case .productYes:
                    return "c.interest_product = 'yes'"
                case .businessYes:
                    return "c.interest_business = 'yes'"
                case .eitherYes:
                    return "(c.interest_product = 'yes' OR c.interest_business = 'yes')"
                }
            }
        ) {
            conditions.append(condition)
        }

        if hideDoNotDisturb {
            conditions.append("c.do_not_disturb = 0")
        }

        if conditions.isEmpty {
            return "SELECT c.id\nFROM contacts c\nORDER BY c.updated_at DESC, c.full_name ASC"
        }

        let whereClause = conditions.joined(separator: "\n  AND ")
        return "SELECT c.id\nFROM contacts c\nWHERE \(whereClause)\nORDER BY c.updated_at DESC, c.full_name ASC"
    }

    // MARK: - Lexing Helpers

    private static func stripCommentsAndStringLiterals(from sql: String) -> String {
        var result = ""
        result.reserveCapacity(sql.count)

        let chars = Array(sql)
        var i = 0
        let count = chars.count

        while i < count {
            let c = chars[i]
            let next: Character? = (i + 1 < count) ? chars[i + 1] : nil

            // Single-quoted string literal ('...' with '' escape)
            if c == "'" {
                result.append(" ")
                i += 1
                while i < count {
                    if chars[i] == "'" {
                        if i + 1 < count && chars[i + 1] == "'" {
                            i += 2
                        } else {
                            i += 1
                            break
                        }
                    } else {
                        i += 1
                    }
                }
                continue
            }

            // Line comment (-- ...)
            if c == "-" && next == "-" {
                result.append(" ")
                i += 2
                while i < count && chars[i] != "\n" {
                    i += 1
                }
                continue
            }

            // Block comment (/* ... */)
            if c == "/" && next == "*" {
                result.append(" ")
                i += 2
                while i < count {
                    if chars[i] == "*" && i + 1 < count && chars[i + 1] == "/" {
                        i += 2
                        break
                    }
                    i += 1
                }
                continue
            }

            result.append(c)
            i += 1
        }

        return result
    }

    private static func extractWordTokens(from sql: String) -> [String] {
        var tokens: [String] = []
        var current = ""

        for scalar in sql.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "_" {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func escapeSQLLiteral(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "''")
    }

    private static func escapeSQLLikeLiteral(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
            .replacingOccurrences(of: "'", with: "''")
    }

    private static func filterSelectionCondition<Value: Hashable & Sendable>(
        _ selection: FilterSelection<Value>,
        blankCondition: String,
        valueCondition: (Value) -> String?
    ) -> String? {
        guard case .subset(let selectedValues) = selection else { return nil }
        guard !selectedValues.isEmpty else { return "0" }

        let conditions = selectedValues.compactMap { selectedValue -> String? in
            switch selectedValue {
            case .blank:
                return blankCondition
            case .value(let value):
                return valueCondition(value)
            }
        }
        guard !conditions.isEmpty else { return "0" }
        return "(\(conditions.joined(separator: " OR ")))"
    }
}
