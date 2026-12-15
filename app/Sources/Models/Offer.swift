import Foundation
import GRDB

/// Pitched offer record (`offers` table).
struct Offer: Identifiable, Codable, Hashable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "offers"

    var id: Int64?
    var contactId: Int64
    var offeredAt: Int64
    var topic: String
    var reaction: OfferReaction
    var note: String?

    enum CodingKeys: String, CodingKey {
        case id
        case contactId = "contact_id"
        case offeredAt = "offered_at"
        case topic
        case reaction
        case note
    }

    init(
        id: Int64? = nil,
        contactId: Int64,
        offeredAt: Int64 = Int64(Date().timeIntervalSince1970),
        topic: String,
        reaction: OfferReaction = .neutral,
        note: String? = nil
    ) {
        self.id = id
        self.contactId = contactId
        self.offeredAt = offeredAt
        self.topic = topic
        self.reaction = reaction
        self.note = note
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
