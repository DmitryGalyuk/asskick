import Foundation
import GRDB

/// Timeline interaction or touch record (`interactions` table).
struct Interaction: Identifiable, Codable, Hashable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "interactions"

    var id: Int64?
    var contactId: Int64
    var source: String
    var type: String
    var content: String
    var happenedAt: Int64
    var isMeaningfulTouch: Bool
    var externalHash: String?

    enum CodingKeys: String, CodingKey {
        case id
        case contactId = "contact_id"
        case source
        case type
        case content
        case happenedAt = "happened_at"
        case isMeaningfulTouch = "is_meaningful_touch"
        case externalHash = "external_hash"
    }

    init(
        id: Int64? = nil,
        contactId: Int64,
        source: String,
        type: String,
        content: String,
        happenedAt: Int64 = Int64(Date().timeIntervalSince1970),
        isMeaningfulTouch: Bool = true,
        externalHash: String? = nil
    ) {
        self.id = id
        self.contactId = contactId
        self.source = source
        self.type = type
        self.content = content
        self.happenedAt = happenedAt
        self.isMeaningfulTouch = isMeaningfulTouch
        self.externalHash = externalHash
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
