import Foundation
import GRDB

/// Saved custom SQL smart list (`smart_lists` table).
struct SmartList: Identifiable, Codable, Hashable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "smart_lists"

    var id: Int64?
    var title: String
    var icon: String
    var sqlQuery: String
    var sortOrder: Int
    var createdAt: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case icon
        case sqlQuery = "sql_query"
        case sortOrder = "sort_order"
        case createdAt = "created_at"
    }

    init(
        id: Int64? = nil,
        title: String,
        icon: String = "line.3.horizontal.decrease.circle",
        sqlQuery: String,
        sortOrder: Int = 0,
        createdAt: Int64 = Int64(Date().timeIntervalSince1970)
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.sqlQuery = sqlQuery
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
