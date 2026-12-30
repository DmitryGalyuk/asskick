import Foundation
import GRDB
import Observation

struct PendingContactSelection {
    let contactId: Int64?
    let listAnchorContactId: Int64?
    let filterState: ContactListFilterState?
    let openedFromSearch: Bool
    let historyTargetIndex: Int?
    let recordsHistory: Bool

    init(
        contactId: Int64?,
        listAnchorContactId: Int64? = nil,
        filterState: ContactListFilterState? = nil,
        openedFromSearch: Bool = false,
        historyTargetIndex: Int? = nil,
        recordsHistory: Bool = true
    ) {
        self.contactId = contactId
        self.listAnchorContactId = listAnchorContactId
        self.filterState = filterState
        self.openedFromSearch = openedFromSearch
        self.historyTargetIndex = historyTargetIndex
        self.recordsHistory = recordsHistory
    }
}

@Observable
final class InspectorStore {
    let databaseManager: DatabaseManager

    var selectedContactId: Int64?
    var hasUnsavedContactChanges = false
    private(set) var contact: Contact?
    private(set) var channels: [ContactChannel] = []
    private(set) var interactions: [Interaction] = []
    private(set) var reminders: [Reminder] = []
    private(set) var eventParticipants: [EventParticipant] = []
    private(set) var contactEvents: [Event] = []
    private(set) var referredByContact: Contact?
    private(set) var referredContacts: [Contact] = []
    var lastErrorMessage: String?

    private var pendingContactSelection: PendingContactSelection?
    private var loadTask: Task<Void, Never>?
    private var generation: UInt = 0

    init(databaseManager: DatabaseManager) {
        self.databaseManager = databaseManager
    }

    func selectContact(_ id: Int64?) {
        guard selectedContactId != id else { return }
        selectedContactId = id
        loadContactDetails(for: id)
    }

    func reloadSelectedContact() {
        loadContactDetails(for: selectedContactId)
    }

    func updateContact(_ contact: Contact) {
        guard contact.id == selectedContactId else { return }
        self.contact = contact
    }

    func updateChannels(_ channels: [ContactChannel]) {
        self.channels = channels
    }

    var isContactSelectionPending: Bool {
        pendingContactSelection != nil
    }

    func requestContactSelection(
        _ contactId: Int64?,
        listAnchorContactId: Int64? = nil,
        filterState: ContactListFilterState? = nil,
        openedFromSearch: Bool = false,
        historyTargetIndex: Int? = nil,
        recordsHistory: Bool = true
    ) {
        pendingContactSelection = PendingContactSelection(
            contactId: contactId,
            listAnchorContactId: listAnchorContactId,
            filterState: filterState,
            openedFromSearch: openedFromSearch,
            historyTargetIndex: historyTargetIndex,
            recordsHistory: recordsHistory
        )
    }

    func takePendingContactSelection() -> PendingContactSelection? {
        defer { pendingContactSelection = nil }
        return pendingContactSelection
    }

    func cancelPendingContactSelection() {
        pendingContactSelection = nil
    }

    private func loadContactDetails(for contactId: Int64?) {
        loadTask?.cancel()
        generation &+= 1
        let currentGeneration = generation

        guard let contactId else {
            contact = nil
            channels = []
            interactions = []
            reminders = []
            eventParticipants = []
            contactEvents = []
            referredByContact = nil
            referredContacts = []
            return
        }

        contact = nil
        channels = []
        interactions = []
        reminders = []
        eventParticipants = []
        contactEvents = []
        referredByContact = nil
        referredContacts = []

        loadTask = Task.detached { [weak self, databaseManager] in
            do {
                let snapshot = try await databaseManager.dbWriter.read { db -> InspectorSnapshot in
                    let contact = try Contact.fetchOne(db, key: contactId)
                    let channels = try databaseManager.fetchChannels(for: contactId, in: db)
                    let interactions = try Interaction
                        .filter(Column("contact_id") == contactId)
                        .order(Column("happened_at").desc, Column("id").desc)
                        .fetchAll(db)
                    let reminders = try Reminder
                        .filter(Column("contact_id") == contactId)
                        .order(Column("is_done").asc, Column("due_at").asc)
                        .fetchAll(db)
                    let eventParticipants = try EventParticipant
                        .filter(Column("contact_id") == contactId)
                        .fetchAll(db)
                    let eventIds = eventParticipants.map(\.eventId)
                    let contactEvents = try Event
                        .filter(eventIds.contains(Column("id")))
                        .fetchAll(db)
                        .sorted { lhs, rhs in
                            if lhs.isPast != rhs.isPast {
                                return !lhs.isPast
                            }
                            let lhsDate = lhs.startsAt ?? 0
                            let rhsDate = rhs.startsAt ?? 0
                            return lhs.isPast ? lhsDate > rhsDate : lhsDate < rhsDate
                        }

                    var referredByContact: Contact?
                    if let referredByContactId = contact?.referredByContactId {
                        referredByContact = try Contact.fetchOne(db, key: referredByContactId)
                    }
                    let referredContacts = try Contact
                        .filter(Column("referred_by_contact_id") == contactId)
                        .order(Column("full_name").asc)
                        .fetchAll(db)

                    return InspectorSnapshot(
                        contact: contact,
                        channels: channels,
                        interactions: interactions,
                        reminders: reminders,
                        eventParticipants: eventParticipants,
                        contactEvents: contactEvents,
                        referredByContact: referredByContact,
                        referredContacts: referredContacts
                    )
                }

                await MainActor.run {
                    guard let self,
                          self.generation == currentGeneration,
                          self.selectedContactId == contactId else { return }
                    self.contact = snapshot.contact
                    self.channels = snapshot.channels
                    self.interactions = snapshot.interactions
                    self.reminders = snapshot.reminders
                    self.eventParticipants = snapshot.eventParticipants
                    self.contactEvents = snapshot.contactEvents
                    self.referredByContact = snapshot.referredByContact
                    self.referredContacts = snapshot.referredContacts
                }
            } catch {
                await MainActor.run {
                    guard let self,
                          self.generation == currentGeneration else { return }
                    self.lastErrorMessage = error.localizedDescription
                }
            }
        }
    }
}

private struct InspectorSnapshot {
    let contact: Contact?
    let channels: [ContactChannel]
    let interactions: [Interaction]
    let reminders: [Reminder]
    let eventParticipants: [EventParticipant]
    let contactEvents: [Event]
    let referredByContact: Contact?
    let referredContacts: [Contact]
}
