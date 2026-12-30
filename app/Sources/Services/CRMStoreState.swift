import Foundation

/// Navigation target selected in the left sidebar.
enum SidebarSelection: Hashable, Sendable {
    case todayTasks
    case upcomingBirthdays
    case mergeSuggestions
    case event(Int64)
    case allContacts
    case smartList(Int64)
}

/// One-shot request to scroll the contact list to an anchored row after Back/Forward navigation.
struct ListScrollRequest: Equatable, Sendable {
    let contactId: Int64
    let token: Int
}

/// Snapshot emitted by `CRMStore`'s main GRDB `ValueObservation`.
struct MainSnapshot {
    let channelsByContactId: [Int64: [ContactChannel]]
    let events: [Event]
    let participantsByEventId: [Int64: [EventParticipant]]
    let reminders: [Reminder]
    let pendingSuggestions: [MergeSuggestion]
    let touchesTodayCount: Int
    let smartLists: [SmartList]
    let smartListContactIDsById: [Int64: [Int64]]
    let smartListErrorsById: [Int64: String]
}
