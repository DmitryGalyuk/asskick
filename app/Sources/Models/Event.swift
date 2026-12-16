import Foundation
import GRDB

/// Event or marathon record (`events` table).
struct Event: Identifiable, Codable, Hashable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "events"

    var id: Int64?
    var title: String
    var eventType: EventType
    var format: EventFormat
    var countryCode: String?
    var city: String?
    var startsAt: Int64?
    var endsAt: Int64?
    var description: String?
    var isActive: Bool
    var createdAt: Int64

    var isPast: Bool {
        guard let timestamp = endsAt ?? startsAt else { return false }
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        let endOfEventDay = Calendar.current.startOfDay(for: date).addingTimeInterval(86_400)
        return endOfEventDay <= Date()
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case eventType = "event_type"
        case format
        case countryCode = "country_code"
        case city
        case startsAt = "starts_at"
        case endsAt = "ends_at"
        case description
        case isActive = "is_active"
        case createdAt = "created_at"
    }

    init(
        id: Int64? = nil,
        title: String,
        eventType: EventType,
        format: EventFormat = .online,
        countryCode: String? = nil,
        city: String? = nil,
        startsAt: Int64? = nil,
        endsAt: Int64? = nil,
        description: String? = nil,
        isActive: Bool = true,
        createdAt: Int64 = Int64(Date().timeIntervalSince1970)
    ) {
        self.id = id
        self.title = title
        self.eventType = eventType
        self.format = format
        self.countryCode = countryCode
        self.city = city
        self.startsAt = startsAt
        self.endsAt = endsAt
        self.description = description
        self.isActive = isActive
        self.createdAt = createdAt
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// Join record linking a contact to an event (`event_participants` table).
struct EventParticipant: Codable, Hashable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "event_participants"

    var eventId: Int64
    var contactId: Int64
    var status: String
    var updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case eventId = "event_id"
        case contactId = "contact_id"
        case status
        case updatedAt = "updated_at"
    }

    init(
        eventId: Int64,
        contactId: Int64,
        status: String = ParticipantStatus.candidate.rawValue,
        updatedAt: Int64 = Int64(Date().timeIntervalSince1970)
    ) {
        self.eventId = eventId
        self.contactId = contactId
        self.status = status
        self.updatedAt = updatedAt
    }
}
