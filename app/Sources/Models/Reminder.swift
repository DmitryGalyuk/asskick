import Foundation
import GRDB

/// Actionable follow-up task or reminder (`reminders` table).
struct Reminder: Identifiable, Codable, Hashable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "reminders"

    var id: Int64?
    var contactId: Int64
    var dueAt: Int64
    var title: String
    var isDone: Bool
    var source: String
    var createdAt: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case contactId = "contact_id"
        case dueAt = "due_at"
        case title
        case isDone = "is_done"
        case source
        case createdAt = "created_at"
    }

    init(
        id: Int64? = nil,
        contactId: Int64,
        dueAt: Int64,
        title: String,
        isDone: Bool = false,
        source: String = "manual",
        createdAt: Int64 = Int64(Date().timeIntervalSince1970)
    ) {
        self.id = id
        self.contactId = contactId
        self.dueAt = dueAt
        self.title = title
        self.isDone = isDone
        self.source = source
        self.createdAt = createdAt
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
