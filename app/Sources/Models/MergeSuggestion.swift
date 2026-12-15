import Foundation
import GRDB

/// Batch-detected potential duplicate pair (`merge_suggestions` table).
struct MergeSuggestion: Identifiable, Codable, Hashable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "merge_suggestions"

    var id: Int64?
    var contactIdA: Int64
    var contactIdB: Int64
    var confidence: Int
    var matchReason: String
    var status: MergeSuggestionStatus
    var createdAt: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case contactIdA = "contact_id_a"
        case contactIdB = "contact_id_b"
        case confidence
        case matchReason = "match_reason"
        case status
        case createdAt = "created_at"
    }

    init(
        id: Int64? = nil,
        contactIdA: Int64,
        contactIdB: Int64,
        confidence: Int,
        matchReason: String,
        status: MergeSuggestionStatus = .pending,
        createdAt: Int64 = Int64(Date().timeIntervalSince1970)
    ) {
        self.id = id
        self.contactIdA = contactIdA
        self.contactIdB = contactIdB
        self.confidence = confidence
        self.matchReason = matchReason
        self.status = status
        self.createdAt = createdAt
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
