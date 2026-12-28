import Foundation
import GRDB

struct ContactChannelType: Identifiable, Codable, Hashable, FetchableRecord, TableRecord, Sendable {
    static let databaseTableName = "contact_channel_types"

    var id: String { code }
    var code: String
    var title: String
    var icon: String
    var urlTemplate: String
    var matchRegex: String?
    var sortOrder: Int
    var isActive: Bool

    enum CodingKeys: String, CodingKey {
        case code, title, icon
        case urlTemplate = "url_template"
        case matchRegex = "match_regex"
        case sortOrder = "sort_order"
        case isActive = "is_active"
    }
}

struct ContactChannel: Identifiable, Codable, Hashable, FetchableRecord, MutablePersistableRecord, Sendable {
    static let databaseTableName = "contact_channels"

    var id: Int64?
    var contactId: Int64
    var typeCode: String
    var value: String
    var isPrimary: Bool
    var sortOrder: Int
    var createdAt: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case contactId = "contact_id"
        case typeCode = "type_code"
        case value
        case isPrimary = "is_primary"
        case sortOrder = "sort_order"
        case createdAt = "created_at"
    }

    init(id: Int64? = nil, contactId: Int64, typeCode: String, value: String,
         isPrimary: Bool = false, sortOrder: Int = 0,
         createdAt: Int64 = Int64(Date().timeIntervalSince1970)) {
        self.id = id
        self.contactId = contactId
        self.typeCode = typeCode
        self.value = value
        self.isPrimary = isPrimary
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
