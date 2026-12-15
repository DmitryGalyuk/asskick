import Foundation
import GRDB
import Observation

/// Navigation target selected in the left sidebar.
enum SidebarSelection: Hashable {
    case todayTasks
    case upcomingBirthdays
    case mergeSuggestions
    case event(Int64)
    case allContacts
    case warmProduct
    case warmBusiness
    case clients
    case partners
    case stale30Days
    case smartList(Int64)
}

/// Reactive application store backed by GRDB `ValueObservation`.
@Observable
final class CRMStore {
    let databaseManager: DatabaseManager
    let deduplicationService: DeduplicationService
    let inspectorStore: InspectorStore

    var sidebarSelection: SidebarSelection = .allContacts

    private(set) var contacts: [Contact] = []
    private(set) var contactsById: [Int64: Contact] = [:]
    private(set) var phonesByContactId: [Int64: [ContactPhone]] = [:]
    private(set) var events: [Event] = []
    private(set) var participantsByEventId: [Int64: [EventParticipant]] = [:]
    private(set) var reminders: [Reminder] = []
    private(set) var pendingSuggestions: [MergeSuggestion] = []
    private(set) var touchesTodayCount: Int = 0
    private(set) var upcomingBirthdays: [UpcomingBirthday] = []
    private(set) var smartLists: [SmartList] = []
    private(set) var smartListContactIDsById: [Int64: [Int64]] = [:]
    private(set) var smartListErrorsById: [Int64: String] = [:]
    private(set) var offerReactionsByContactId: [Int64: Set<OfferReaction>] = [:]
    private(set) var contactsWithOffers: Set<Int64> = []

    var lastErrorMessage: String?

    @ObservationIgnored private var mainCancellable: AnyDatabaseCancellable?

    init(databaseManager: DatabaseManager = .shared) {
        self.databaseManager = databaseManager
        self.deduplicationService = DeduplicationService(databaseManager: databaseManager)
        self.inspectorStore = InspectorStore(databaseManager: databaseManager)
        startMainObservation()
    }

    // MARK: - Derived Lookups

    var selectedContactId: Int64? {
        inspectorStore.selectedContactId
    }

    var upcomingBirthdayContactIDs: Set<Int64> {
        Set(upcomingBirthdays.compactMap { $0.contact.id })
    }

    var activeTodayOrOverdueRemindersCount: Int {
        let endOfToday = Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: Date()) ?? Date()
        let cutoff = Int64(endOfToday.timeIntervalSince1970)
        return reminders.filter { !$0.isDone && $0.dueAt <= cutoff }.count
    }

    // MARK: - Selection & Detail Observation

    func selectContact(_ id: Int64?) {
        guard selectedContactId != id else { return }
        inspectorStore.selectContact(id)
    }

    private func startMainObservation() {
        let observation = ValueObservation.tracking { db -> MainSnapshot in
            let contacts = try Contact
                .order(Column("updated_at").desc, Column("full_name").asc)
                .fetchAll(db)

            let phones = try ContactPhone.fetchAll(db)
            let phonesGrouped = Dictionary(grouping: phones, by: \.contactId)

            let events = try Event
                .filter(Column("is_active") == true)
                .order(Column("starts_at").asc, Column("created_at").desc)
                .fetchAll(db)

            let participants = try EventParticipant
                .order(Column("updated_at").desc)
                .fetchAll(db)
            let participantsGrouped = Dictionary(grouping: participants, by: \.eventId)

            let reminders = try Reminder
                .order(Column("is_done").asc, Column("due_at").asc)
                .fetchAll(db)

            let suggestions = try MergeSuggestion
                .filter(Column("status") == MergeSuggestionStatus.pending.rawValue)
                .order(Column("confidence").desc, Column("created_at").desc)
                .fetchAll(db)

            let startOfToday = Int64(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970)
            let touchesToday = try Interaction
                .filter(Column("happened_at") >= startOfToday && Column("is_meaningful_touch") == true)
                .fetchCount(db)

            let offers = try Offer.fetchAll(db)
            var reactionsByContact: [Int64: Set<OfferReaction>] = [:]
            var withOffers: Set<Int64> = []
            for offer in offers {
                withOffers.insert(offer.contactId)
                reactionsByContact[offer.contactId, default: []].insert(offer.reaction)
            }

            let smartLists = try SmartList
                .order(Column("sort_order").asc, Column("id").asc)
                .fetchAll(db)

            var smartListIDs: [Int64: [Int64]] = [:]
            var smartListErrors: [Int64: String] = [:]
            for list in smartLists {
                guard let listId = list.id else { continue }
                do {
                    smartListIDs[listId] = try SmartListSQLService.execute(sql: list.sqlQuery, in: db)
                } catch {
                    smartListErrors[listId] = error.localizedDescription
                }
            }

            return MainSnapshot(
                contacts: contacts,
                phonesByContactId: phonesGrouped,
                events: events,
                participantsByEventId: participantsGrouped,
                reminders: reminders,
                pendingSuggestions: suggestions,
                touchesTodayCount: touchesToday,
                smartLists: smartLists,
                smartListContactIDsById: smartListIDs,
                smartListErrorsById: smartListErrors,
                offerReactionsByContactId: reactionsByContact,
                contactsWithOffers: withOffers
            )
        }

        mainCancellable = observation.start(
            in: databaseManager.dbWriter,
            scheduling: .immediate,
            onError: { [weak self] error in
                DispatchQueue.main.async {
                    self?.lastErrorMessage = error.localizedDescription
                }
            },
            onChange: { [weak self] snapshot in
                guard let self else { return }
                let birthdays = (try? self.deduplicationService.fetchUpcomingBirthdays(withinDays: 14)) ?? []
                DispatchQueue.main.async {
                    self.contacts = snapshot.contacts
                    self.contactsById = Dictionary(uniqueKeysWithValues: snapshot.contacts.compactMap { contact in
                        guard let id = contact.id else { return nil }
                        return (id, contact)
                    })
                    self.phonesByContactId = snapshot.phonesByContactId
                    self.events = snapshot.events
                    self.participantsByEventId = snapshot.participantsByEventId
                    self.reminders = snapshot.reminders
                    self.pendingSuggestions = snapshot.pendingSuggestions
                    self.touchesTodayCount = snapshot.touchesTodayCount
                    self.upcomingBirthdays = birthdays
                    self.smartLists = snapshot.smartLists
                    self.smartListContactIDsById = snapshot.smartListContactIDsById
                    self.smartListErrorsById = snapshot.smartListErrorsById
                    self.offerReactionsByContactId = snapshot.offerReactionsByContactId
                    self.contactsWithOffers = snapshot.contactsWithOffers
                }
            }
        )
    }


    // MARK: - Search

    func searchContactIDs(query: String) -> Set<Int64> {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        do {
            let ids = try databaseManager.dbWriter.read { db in
                try databaseManager.searchContactIDs(query: trimmed, in: db)
            }
            return Set(ids)
        } catch {
            lastErrorMessage = error.localizedDescription
            return []
        }
    }

    // MARK: - Contact Actions

    func updateContact(_ contact: Contact) {
        do {
            _ = try databaseManager.saveContact(contact)
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func addPhone(_ rawPhone: String, label: String = "mobile", to contactId: Int64) {
        do {
            _ = try databaseManager.addPhone(rawPhone, label: label, to: contactId)
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func deletePhone(_ phone: ContactPhone) {
        guard let phoneId = phone.id else { return }
        do {
            try databaseManager.dbWriter.write { db in
                _ = try ContactPhone.deleteOne(db, key: phoneId)
                try databaseManager.syncContactSearchIndex(contactId: phone.contactId, in: db)
            }
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Interactions & Offers

    func addInteraction(
        contactId: Int64,
        source: InteractionSource = .manual,
        type: InteractionType,
        content: String,
        isMeaningfulTouch: Bool
    ) {
        guard let cleaned = Normalization.nilIfBlank(content) else { return }
        let interaction = Interaction(
            contactId: contactId,
            source: source.rawValue,
            type: type.rawValue,
            content: cleaned,
            happenedAt: Int64(Date().timeIntervalSince1970),
            isMeaningfulTouch: isMeaningfulTouch
        )
        do {
            _ = try databaseManager.recordInteraction(interaction)
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func addOffer(contactId: Int64, topic: String, reaction: OfferReaction, note: String?) {
        guard let cleanedTopic = Normalization.nilIfBlank(topic) else { return }
        do {
            try databaseManager.dbWriter.write { db in
                var offer = Offer(
                    contactId: contactId,
                    offeredAt: Int64(Date().timeIntervalSince1970),
                    topic: cleanedTopic,
                    reaction: reaction,
                    note: Normalization.nilIfBlank(note)
                )
                try offer.insert(db)
            }
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Reminders & ICS Export

    func addReminder(contactId: Int64, title: String, dueAt: Date) {
        guard let cleanedTitle = Normalization.nilIfBlank(title) else { return }
        do {
            try databaseManager.dbWriter.write { db in
                var reminder = Reminder(
                    contactId: contactId,
                    dueAt: Int64(dueAt.timeIntervalSince1970),
                    title: cleanedTitle,
                    isDone: false,
                    source: "manual"
                )
                try reminder.insert(db)
            }
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func toggleReminderDone(_ reminder: Reminder) {
        do {
            try databaseManager.dbWriter.write { db in
                var updated = reminder
                updated.isDone.toggle()
                try updated.update(db)
            }
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func deleteReminder(_ reminder: Reminder) {
        guard let id = reminder.id else { return }
        do {
            try databaseManager.dbWriter.write { db in
                _ = try Reminder.deleteOne(db, key: id)
            }
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func exportReminderToCalendar(_ reminder: Reminder) {
        guard let contact = contactsById[reminder.contactId] else { return }
        let phones = phonesByContactId[reminder.contactId] ?? []
        do {
            _ = try CalendarExportService.exportReminder(reminder, contact: contact, phones: phones, openInCalendar: true)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Events & Participants

    @discardableResult
    func createEvent(
        title: String,
        eventType: EventType,
        format: EventFormat,
        countryCode: String?,
        city: String?,
        startsAt: Date?,
        description: String?
    ) -> Event? {
        guard let cleanedTitle = Normalization.nilIfBlank(title) else { return nil }
        do {
            let created = try databaseManager.dbWriter.write { db -> Event in
                var event = Event(
                    title: cleanedTitle,
                    eventType: eventType,
                    format: format,
                    countryCode: Normalization.nilIfBlank(countryCode)?.uppercased(),
                    city: Normalization.nilIfBlank(city),
                    startsAt: startsAt.map { Int64($0.timeIntervalSince1970) },
                    description: Normalization.nilIfBlank(description),
                    isActive: true
                )
                try event.insert(db)
                return event
            }
            if let eventId = created.id {
                sidebarSelection = .event(eventId)
            }
            return created
        } catch {
            lastErrorMessage = error.localizedDescription
            return nil
        }
    }

    func addParticipant(contactId: Int64, to eventId: Int64, status: ParticipantStatus = .candidate) {
        do {
            try databaseManager.dbWriter.write { db in
                let participant = EventParticipant(
                    eventId: eventId,
                    contactId: contactId,
                    status: status.rawValue,
                    updatedAt: Int64(Date().timeIntervalSince1970)
                )
                try participant.save(db)
            }
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func updateParticipantStatus(eventId: Int64, contactId: Int64, status: ParticipantStatus) {
        do {
            try databaseManager.dbWriter.write { db in
                let participant = EventParticipant(
                    eventId: eventId,
                    contactId: contactId,
                    status: status.rawValue,
                    updatedAt: Int64(Date().timeIntervalSince1970)
                )
                try participant.update(db)
            }
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func removeParticipant(eventId: Int64, contactId: Int64) {
        do {
            try databaseManager.dbWriter.write { db in
                try db.execute(
                    sql: "DELETE FROM event_participants WHERE event_id = ? AND contact_id = ?",
                    arguments: [eventId, contactId]
                )
            }
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Merge Suggestions

    func mergeSuggestion(_ suggestion: MergeSuggestion) {
        do {
            try databaseManager.dbWriter.write { db in
                guard var primary = try Contact.fetchOne(db, key: suggestion.contactIdA),
                      let secondary = try Contact.fetchOne(db, key: suggestion.contactIdB) else {
                    var updatedSuggestion = suggestion
                    updatedSuggestion.status = .dismissed
                    try updatedSuggestion.update(db)
                    return
                }

                // Fill empty fields from secondary into primary
                primary.tgUsername = Normalization.nilIfBlank(primary.tgUsername) ?? secondary.tgUsername
                primary.tgId = Normalization.nilIfBlank(primary.tgId) ?? secondary.tgId
                primary.waJid = Normalization.nilIfBlank(primary.waJid) ?? secondary.waJid
                primary.igHandle = Normalization.nilIfBlank(primary.igHandle) ?? secondary.igHandle
                primary.fbUrl = Normalization.nilIfBlank(primary.fbUrl) ?? secondary.fbUrl
                primary.ccClubId = Normalization.nilIfBlank(primary.ccClubId) ?? secondary.ccClubId
                primary.countryCode = Normalization.nilIfBlank(primary.countryCode) ?? secondary.countryCode
                primary.city = Normalization.nilIfBlank(primary.city) ?? secondary.city
                if let secDossier = Normalization.nilIfBlank(secondary.dossierSummary) {
                    if let primDossier = Normalization.nilIfBlank(primary.dossierSummary) {
                        primary.dossierSummary = "\(primDossier)\n\(secDossier)"
                    } else {
                        primary.dossierSummary = secDossier
                    }
                }
                if primary.birthDay == nil && primary.birthMonth == nil {
                    primary.birthDay = secondary.birthDay
                    primary.birthMonth = secondary.birthMonth
                    primary.birthYear = primary.birthYear ?? secondary.birthYear
                }

                // Reassign child records from secondary to primary
                try db.execute(
                    sql: "UPDATE OR IGNORE contact_phones SET contact_id = ? WHERE contact_id = ?",
                    arguments: [suggestion.contactIdA, suggestion.contactIdB]
                )
                try db.execute(
                    sql: "UPDATE interactions SET contact_id = ? WHERE contact_id = ?",
                    arguments: [suggestion.contactIdA, suggestion.contactIdB]
                )
                try db.execute(
                    sql: "UPDATE offers SET contact_id = ? WHERE contact_id = ?",
                    arguments: [suggestion.contactIdA, suggestion.contactIdB]
                )
                try db.execute(
                    sql: "UPDATE reminders SET contact_id = ? WHERE contact_id = ?",
                    arguments: [suggestion.contactIdA, suggestion.contactIdB]
                )
                try db.execute(
                    sql: "UPDATE OR IGNORE event_participants SET contact_id = ? WHERE contact_id = ?",
                    arguments: [suggestion.contactIdA, suggestion.contactIdB]
                )
                try db.execute(
                    sql: "UPDATE contacts SET referred_by_contact_id = ? WHERE referred_by_contact_id = ?",
                    arguments: [suggestion.contactIdA, suggestion.contactIdB]
                )

                var updatedSuggestion = suggestion
                updatedSuggestion.status = .merged
                try updatedSuggestion.update(db)

                _ = try databaseManager.saveContact(primary, in: db)
                _ = try Contact.deleteOne(db, key: suggestion.contactIdB)
                try databaseManager.removeSearchIndex(forContactId: suggestion.contactIdB, in: db)
                try databaseManager.syncContactSearchIndex(contactId: suggestion.contactIdA, in: db)
            }

            if selectedContactId == suggestion.contactIdB {
                selectContact(suggestion.contactIdA)
            }
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func dismissSuggestion(_ suggestion: MergeSuggestion) {
        do {
            try databaseManager.dbWriter.write { db in
                var updated = suggestion
                updated.status = .dismissed
                try updated.update(db)
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Smart Lists

    /// Validates and runs a Smart List SQL query without modifying the database.
    func previewSmartListSQL(_ rawSQL: String) throws -> [Int64] {
        try databaseManager.dbWriter.read { db in
            try SmartListSQLService.execute(sql: rawSQL, in: db)
        }
    }

    @discardableResult
    func createSmartList(title: String, icon: String, sqlQuery: String) throws -> SmartList {
        guard let cleanedTitle = Normalization.nilIfBlank(title) else {
            throw NSError(
                domain: "AssKick.SmartList",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Введите название списка."]
            )
        }

        let cleanedSQL = try SmartListSQLService.validateAndNormalize(sqlQuery)
        let normalizedIcon = Normalization.nilIfBlank(icon) ?? "line.3.horizontal.decrease.circle"

        let created = try databaseManager.dbWriter.write { db -> SmartList in
            _ = try SmartListSQLService.execute(sql: cleanedSQL, in: db)
            let maxOrder = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sort_order), -1) FROM smart_lists") ?? -1
            var list = SmartList(
                title: cleanedTitle,
                icon: normalizedIcon,
                sqlQuery: cleanedSQL,
                sortOrder: maxOrder + 1
            )
            try list.insert(db)
            return list
        }

        if let listId = created.id {
            sidebarSelection = .smartList(listId)
        }
        return created
    }

    func updateSmartList(_ smartList: SmartList, title: String, icon: String, sqlQuery: String) throws {
        guard let cleanedTitle = Normalization.nilIfBlank(title) else {
            throw NSError(
                domain: "AssKick.SmartList",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Введите название списка."]
            )
        }

        let cleanedSQL = try SmartListSQLService.validateAndNormalize(sqlQuery)
        let normalizedIcon = Normalization.nilIfBlank(icon) ?? "line.3.horizontal.decrease.circle"

        try databaseManager.dbWriter.write { db in
            _ = try SmartListSQLService.execute(sql: cleanedSQL, in: db)
            var updated = smartList
            updated.title = cleanedTitle
            updated.icon = normalizedIcon
            updated.sqlQuery = cleanedSQL
            try updated.update(db)
        }
    }

    func deleteSmartList(_ smartList: SmartList) {
        guard let id = smartList.id else { return }
        do {
            try databaseManager.dbWriter.write { db in
                _ = try SmartList.deleteOne(db, key: id)
            }
            if sidebarSelection == .smartList(id) {
                sidebarSelection = .allContacts
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Demo Data

    func loadDemoData() {
        do {
            try DemoDataService.loadDemoData(into: databaseManager)
            if selectedContactId == nil, let firstId = contacts.first?.id {
                selectContact(firstId)
            } else {
                inspectorStore.reloadSelectedContact()
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }
}

@Observable
final class InspectorStore {
    let databaseManager: DatabaseManager

    var selectedContactId: Int64?
    private(set) var contact: Contact?
    private(set) var phones: [ContactPhone] = []
    private(set) var interactions: [Interaction] = []
    private(set) var offers: [Offer] = []
    private(set) var reminders: [Reminder] = []
    private(set) var eventParticipants: [EventParticipant] = []
    private(set) var referredByContact: Contact?
    private(set) var referredContacts: [Contact] = []
    var lastErrorMessage: String?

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

    private func loadContactDetails(for contactId: Int64?) {
        loadTask?.cancel()
        generation &+= 1
        let currentGeneration = generation

        guard let contactId else {
            contact = nil
            phones = []
            interactions = []
            offers = []
            reminders = []
            eventParticipants = []
            referredByContact = nil
            referredContacts = []
            return
        }

        contact = nil
        phones = []
        interactions = []
        offers = []
        reminders = []
        eventParticipants = []
        referredByContact = nil
        referredContacts = []

        loadTask = Task.detached { [weak self, databaseManager] in
            do {
                let snapshot = try await databaseManager.dbWriter.read { db -> InspectorSnapshot in
                    let contact = try Contact.fetchOne(db, key: contactId)
                    let phones = try ContactPhone
                        .filter(Column("contact_id") == contactId)
                        .fetchAll(db)
                    let interactions = try Interaction
                        .filter(Column("contact_id") == contactId)
                        .order(Column("happened_at").desc, Column("id").desc)
                        .fetchAll(db)
                    let offers = try Offer
                        .filter(Column("contact_id") == contactId)
                        .order(Column("offered_at").desc, Column("id").desc)
                        .fetchAll(db)
                    let reminders = try Reminder
                        .filter(Column("contact_id") == contactId)
                        .order(Column("is_done").asc, Column("due_at").asc)
                        .fetchAll(db)
                    let eventParticipants = try EventParticipant
                        .filter(Column("contact_id") == contactId)
                        .fetchAll(db)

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
                        phones: phones,
                        interactions: interactions,
                        offers: offers,
                        reminders: reminders,
                        eventParticipants: eventParticipants,
                        referredByContact: referredByContact,
                        referredContacts: referredContacts
                    )
                }

                await MainActor.run {
                    guard let self,
                          self.generation == currentGeneration,
                          self.selectedContactId == contactId else { return }
                    self.contact = snapshot.contact
                    self.phones = snapshot.phones
                    self.interactions = snapshot.interactions
                    self.offers = snapshot.offers
                    self.reminders = snapshot.reminders
                    self.eventParticipants = snapshot.eventParticipants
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

private struct MainSnapshot {
    let contacts: [Contact]
    let phonesByContactId: [Int64: [ContactPhone]]
    let events: [Event]
    let participantsByEventId: [Int64: [EventParticipant]]
    let reminders: [Reminder]
    let pendingSuggestions: [MergeSuggestion]
    let touchesTodayCount: Int
    let smartLists: [SmartList]
    let smartListContactIDsById: [Int64: [Int64]]
    let smartListErrorsById: [Int64: String]
    let offerReactionsByContactId: [Int64: Set<OfferReaction>]
    let contactsWithOffers: Set<Int64>
}

private struct InspectorSnapshot {
    let contact: Contact?
    let phones: [ContactPhone]
    let interactions: [Interaction]
    let offers: [Offer]
    let reminders: [Reminder]
    let eventParticipants: [EventParticipant]
    let referredByContact: Contact?
    let referredContacts: [Contact]
}
