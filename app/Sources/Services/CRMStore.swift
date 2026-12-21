import Foundation
import GRDB
import Observation

/// Navigation target selected in the left sidebar.
enum SidebarSelection: Hashable, Sendable {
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
    private static let sortOptionDefaultsKey = "contacts.sortOption"
    private static let sortAscendingDefaultsKey = "contacts.sortAscending"

    let databaseManager: DatabaseManager
    let deduplicationService: DeduplicationService
    let inspectorStore: InspectorStore

    var sidebarSelection: SidebarSelection = .allContacts {
        didSet {
            guard sidebarSelection != oldValue else { return }
            flushPendingListRefreshIfNeeded()
        }
    }
    var sortOption: ContactSortOption {
        didSet {
            guard sortOption != oldValue else { return }
            sortAscending = sortOption.defaultAscending
            UserDefaults.standard.set(sortOption.rawValue, forKey: Self.sortOptionDefaultsKey)
            flushPendingListRefreshIfNeeded()
        }
    }
    var sortAscending: Bool {
        didSet {
            guard sortAscending != oldValue else { return }
            UserDefaults.standard.set(sortAscending, forKey: Self.sortAscendingDefaultsKey)
            flushPendingListRefreshIfNeeded()
        }
    }

    private(set) var allContacts: [ContactListItem] = []
    private(set) var contactListRevision = 0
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
    var lastErrorMessage: String?

    @ObservationIgnored private(set) var hasPendingListRefresh = false
    @ObservationIgnored private var mainCancellable: AnyDatabaseCancellable?

    init(databaseManager: DatabaseManager = .shared) {
        let defaults = UserDefaults.standard
        if let rawValue = defaults.string(forKey: Self.sortOptionDefaultsKey),
           let savedOption = ContactSortOption(rawValue: rawValue) {
            sortOption = savedOption
            sortAscending = defaults.object(forKey: Self.sortAscendingDefaultsKey) as? Bool
                ?? savedOption.defaultAscending
        } else {
            sortOption = .lastTouch
            sortAscending = ContactSortOption.lastTouch.defaultAscending
        }
        self.databaseManager = databaseManager
        self.deduplicationService = DeduplicationService(databaseManager: databaseManager)
        self.inspectorStore = InspectorStore(databaseManager: databaseManager)
        startMainObservation()
    }

    static func sortedContacts(
        _ contacts: [ContactListItem],
        option: ContactSortOption,
        ascending: Bool
    ) -> [ContactListItem] {
        contacts.sorted { lhs, rhs in
            switch option {
            case .lastTouch:
                if let comparison = compareOptionalDates(
                    lhs.lastInteractionAt,
                    rhs.lastInteractionAt,
                    ascending: ascending
                ) {
                    return comparison
                }
            case .nextReminder:
                if let comparison = compareOptionalDates(
                    lhs.nextReminderAt,
                    rhs.nextReminderAt,
                    ascending: ascending
                ) {
                    return comparison
                }
            case .stage:
                if lhs.stage.sortOrder != rhs.stage.sortOrder {
                    return ascending
                        ? lhs.stage.sortOrder < rhs.stage.sortOrder
                        : lhs.stage.sortOrder > rhs.stage.sortOrder
                }
            case .relationship:
                if lhs.relationshipLevel.sortOrder != rhs.relationshipLevel.sortOrder {
                    return ascending
                        ? lhs.relationshipLevel.sortOrder < rhs.relationshipLevel.sortOrder
                        : lhs.relationshipLevel.sortOrder > rhs.relationshipLevel.sortOrder
                }
            case .name:
                let comparison = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
                if comparison != .orderedSame {
                    return ascending
                        ? comparison == .orderedAscending
                        : comparison == .orderedDescending
                }
            case .createdAt:
                if lhs.createdAt != rhs.createdAt {
                    return ascending ? lhs.createdAt < rhs.createdAt : lhs.createdAt > rhs.createdAt
                }
            }

            let nameComparison = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if nameComparison != .orderedSame {
                return nameComparison == .orderedAscending
            }
            return lhs.id < rhs.id
        }
    }

    private static func compareOptionalDates(
        _ lhs: Int64?,
        _ rhs: Int64?,
        ascending: Bool
    ) -> Bool? {
        switch (lhs, rhs) {
        case (.none, .none):
            return nil
        case (.none, .some):
            return false
        case (.some, .none):
            return true
        case (.some(let lhsValue), .some(let rhsValue)):
            if lhsValue == rhsValue {
                return nil
            }
            return ascending ? lhsValue < rhsValue : lhsValue > rhsValue
        }
    }

    // MARK: - Derived Lookups

    var selectedContactId: Int64? {
        inspectorStore.selectedContactId
    }

    func contactListItem(id: Int64) -> ContactListItem? {
        allContacts.first { $0.id == id }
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
        guard !inspectorStore.hasUnsavedContactChanges else {
            inspectorStore.requestContactSelection(id)
            return
        }
        inspectorStore.selectContact(id)
    }

    @discardableResult
    func completePendingContactSelection(
        saveChanges: Bool = false,
        contact: Contact? = nil
    ) -> Bool {
        guard let request = inspectorStore.takePendingContactSelection() else { return false }
        if saveChanges {
            guard let contact, updateContact(contact) else { return false }
        }
        inspectorStore.hasUnsavedContactChanges = false
        inspectorStore.selectContact(request.contactId)
        return true
    }

    func cancelPendingContactSelection() {
        inspectorStore.cancelPendingContactSelection()
    }

    private func startMainObservation() {
        do {
            allContacts = try databaseManager.dbWriter.read { db in
                try databaseManager.fetchContactListItems(in: db)
            }
            contactListRevision &+= 1
        } catch {
            lastErrorMessage = error.localizedDescription
        }

        let observation = ValueObservation.tracking { db -> MainSnapshot in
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
                phonesByContactId: phonesGrouped,
                events: events,
                participantsByEventId: participantsGrouped,
                reminders: reminders,
                pendingSuggestions: suggestions,
                touchesTodayCount: touchesToday,
                smartLists: smartLists,
                smartListContactIDsById: smartListIDs,
                smartListErrorsById: smartListErrors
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
                }
            }
        )
    }


    // MARK: - Contact Actions

    @discardableResult
    func updateContact(_ contact: Contact) -> Bool {
        do {
            let isNewContact = contact.id == nil
            var normalized = contact
            normalized.countryCode = CountryCatalog.normalize(contact.countryCode ?? "")
            let canonicalCity = CityCatalog.canonicalize(
                Normalization.nilIfBlank(contact.city) ?? "",
                countryCode: normalized.countryCode
            )
            normalized.city = Normalization.nilIfBlank(canonicalCity.city)
            let saved = try databaseManager.saveContact(normalized)
            if let contactId = saved.id {
                if isNewContact {
                    refreshContactListItem(contactId: contactId)
                } else {
                    handleContactListMutation(for: contactId)
                }
            }
            inspectorStore.updateContact(saved)
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func setSocialHandle(_ rawValue: String?, for platform: SocialPlatform, to contactId: Int64) -> Bool {
        let normalized: String?
        if Normalization.nilIfBlank(rawValue) == nil {
            normalized = nil
        } else if let rawValue, let value = SocialHandleNormalizer.normalize(rawValue, for: platform) {
            normalized = value
        } else {
            lastErrorMessage = "Не удалось распознать хендл \(platform.title)."
            return false
        }

        do {
            let saved = try databaseManager.dbWriter.write { db -> Contact in
                guard var contact = try Contact.fetchOne(db, key: contactId) else {
                    throw DatabaseError.invalidContactID
                }
                switch platform {
                case .telegram:
                    contact.tgUsername = normalized
                case .instagram:
                    contact.igHandle = normalized
                case .tiktok:
                    contact.tiktokHandle = normalized
                case .linkedin:
                    contact.linkedinHandle = normalized
                case .facebook:
                    contact.fbUrl = normalized
                }
                return try databaseManager.saveContact(contact, in: db)
            }
            handleContactListMutation(for: contactId)
            inspectorStore.updateContact(saved)
            inspectorStore.hasUnsavedContactChanges = false
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    func addPhone(_ rawPhone: String, label: String = "mobile", to contactId: Int64) {
        do {
            _ = try databaseManager.dbWriter.write { db -> Void in
                _ = try databaseManager.addPhone(rawPhone, label: label, to: contactId, in: db)
                guard var contact = try Contact.fetchOne(db, key: contactId),
                      Normalization.nilIfBlank(contact.countryCode) == nil,
                      let detected = CountryCatalog.detectCountry(fromPhone: rawPhone) else {
                    return
                }
                contact.countryCode = detected
                _ = try databaseManager.saveContact(contact, in: db)
            }
            handleContactListMutation(for: contactId)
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
                try databaseManager.reindexContact(contactId: phone.contactId, in: db)
            }
            handleContactListMutation(for: phone.contactId)
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Interactions

    @discardableResult
    func addInteraction(
        contactId: Int64,
        source: InteractionSource = .manual,
        type: InteractionType,
        content: String
    ) -> Bool {
        guard let cleaned = Normalization.nilIfBlank(content) else { return false }
        let interaction = Interaction(
            contactId: contactId,
            source: source.rawValue,
            type: type.rawValue,
            content: cleaned,
            happenedAt: Int64(Date().timeIntervalSince1970),
            isMeaningfulTouch: type.isMeaningfulTouch
        )
        do {
            let result = try databaseManager.recordInteraction(interaction)
            if result.inserted {
                handleContactListMutation(for: contactId)
            }
            inspectorStore.reloadSelectedContact()
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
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
            handleContactListMutation(for: contactId)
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
            handleContactListMutation(for: reminder.contactId)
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
            handleContactListMutation(for: reminder.contactId)
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func exportReminderToCalendar(_ reminder: Reminder) {
        let phones = phonesByContactId[reminder.contactId] ?? []
        do {
            guard let contact = try databaseManager.dbWriter.read({ db in
                try Contact.fetchOne(db, key: reminder.contactId)
            }) else { return }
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
        endsAt: Date?,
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
                    endsAt: endsAt.map { Int64($0.timeIntervalSince1970) },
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

    func updateEvent(_ event: Event) {
        do {
            try databaseManager.dbWriter.write { db in
                try event.update(db)
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func addParticipant(contactId: Int64, to eventId: Int64, status: ParticipantStatus = .candidate) {
        do {
            try databaseManager.dbWriter.write { db in
                try db.execute(
                    sql: """
                    INSERT OR IGNORE INTO event_participants (event_id, contact_id, status, updated_at)
                    VALUES (?, ?, ?, ?)
                    """,
                    arguments: [eventId, contactId, status.rawValue, Int64(Date().timeIntervalSince1970)]
                )
            }
            if inspectorStore.selectedContactId == contactId {
                inspectorStore.reloadSelectedContact()
            }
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
                try databaseManager.reindexContact(contactId: suggestion.contactIdA, in: db)
            }

            refreshContactListItem(contactId: suggestion.contactIdA)
            refreshContactListItem(contactId: suggestion.contactIdB)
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
            refreshAllContacts()
            if selectedContactId == nil, let firstId = allContacts.first?.id {
                selectContact(firstId)
            } else {
                inspectorStore.reloadSelectedContact()
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    /// Refreshes the full list cache after an external or bulk import.
    func refreshAllContacts() {
        do {
            allContacts = try databaseManager.dbWriter.read { db in
                try databaseManager.fetchContactListItems(in: db)
            }
            contactListRevision &+= 1
            hasPendingListRefresh = false
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func flushPendingListRefreshIfNeeded() {
        guard hasPendingListRefresh else { return }
        refreshAllContacts()
    }

    func contactListQueryDidChange() {
        flushPendingListRefreshIfNeeded()
    }

    func refreshContactListItem(contactId: Int64) {
        do {
            let item = try databaseManager.dbWriter.read { db in
                try databaseManager.fetchContactListItem(id: contactId, in: db)
            }
            allContacts.removeAll { $0.id == contactId }
            guard let item else {
                contactListRevision &+= 1
                return
            }
            let insertionIndex = allContacts.firstIndex { existing in
                existing.updatedAt < item.updatedAt ||
                    (existing.updatedAt == item.updatedAt && existing.displayName.localizedCompare(item.displayName) == .orderedDescending)
            } ?? allContacts.endIndex
            allContacts.insert(item, at: insertionIndex)
            contactListRevision &+= 1
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    private func handleContactListMutation(for contactId: Int64) {
        if selectedContactId == contactId {
            hasPendingListRefresh = true
        } else {
            refreshContactListItem(contactId: contactId)
        }
    }

    func rebuildFullSearchIndex() {
        do {
            try databaseManager.rebuildFullSearchIndex()
            refreshAllContacts()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func saveQuickCapture(
        contactId: Int64?,
        newName: String?,
        handles: HudHandles,
        dossierFacts: String?,
        suggestedStage: ContactStage?,
        interactions: [HudInteractionDraft],
        source: String
    ) throws {
        let telegramHandle = try Self.normalizedSocialInput(handles.telegram, for: .telegram)
        let instagramHandle = try Self.normalizedSocialInput(handles.instagram, for: .instagram)
        let linkedinHandle = try Self.normalizedSocialInput(handles.linkedin, for: .linkedin)
        let now = Int64(Date().timeIntervalSince1970)
        let savedContactId = try databaseManager.dbWriter.write { db -> Int64 in
            var contact: Contact
            if let contactId {
                guard var existing = try Contact.fetchOne(db, key: contactId) else {
                    throw DatabaseError.invalidContactID
                }
                if let facts = Normalization.nilIfBlank(dossierFacts),
                   let existingFacts = Normalization.nilIfBlank(existing.dossierSummary),
                   !existingFacts.contains(facts) {
                    let existingFacts = Normalization.nilIfBlank(existing.dossierSummary)
                    existing.dossierSummary = [existingFacts, facts].compactMap { $0 }.joined(separator: "\n")
                } else if let facts = Normalization.nilIfBlank(dossierFacts),
                          Normalization.nilIfBlank(existing.dossierSummary) == nil {
                    existing.dossierSummary = facts
                }
                if let suggestedStage,
                   existing.stage == .new {
                    existing.stage = suggestedStage
                }
                existing.tgUsername = telegramHandle ?? existing.tgUsername
                existing.igHandle = instagramHandle ?? existing.igHandle
                existing.linkedinHandle = linkedinHandle ?? existing.linkedinHandle
                if let phone = handles.phone {
                    if Normalization.nilIfBlank(existing.countryCode) == nil,
                       let detected = CountryCatalog.detectCountry(fromPhone: phone) {
                        existing.countryCode = detected
                    }
                    _ = try databaseManager.addPhone(phone, to: contactId, in: db)
                }
                contact = try databaseManager.saveContact(existing, in: db)
            } else {
                let name = Normalization.nilIfBlank(newName) ?? "Новый контакт"
                var countryCode: String?
                if let phone = handles.phone,
                   let detected = CountryCatalog.detectCountry(fromPhone: phone) {
                    countryCode = detected
                }
                contact = Contact(
                    fullName: name,
                    tgUsername: telegramHandle,
                    igHandle: instagramHandle,
                    linkedinHandle: linkedinHandle,
                    countryCode: countryCode,
                    dossierSummary: dossierFacts,
                    stage: suggestedStage ?? .new,
                    createdAt: now,
                    updatedAt: now
                )
                contact = try databaseManager.saveContact(contact, in: db)
                guard let id = contact.id else { throw DatabaseError.invalidContactID }
                if let phone = handles.phone {
                    _ = try databaseManager.addPhone(phone, to: id, in: db)
                }
            }
            guard let id = contact.id else { throw DatabaseError.invalidContactID }

            var maxTimestamp: Int64 = 0
            for draft in interactions where draft.isSelected {
                let timestamp = Self.hudDateTimestamp(draft.date)
                if draft.type.isMeaningfulTouch {
                    maxTimestamp = max(maxTimestamp, timestamp)
                }
                let externalHash = "hud-\(id)-\(timestamp)-\(draft.summary.hashValue)"
                let interaction = Interaction(
                    contactId: id,
                    source: source,
                    type: draft.type.rawValue,
                    content: draft.summary,
                    happenedAt: timestamp,
                    isMeaningfulTouch: draft.type.isMeaningfulTouch,
                    externalHash: externalHash
                )
                _ = try databaseManager.recordInteraction(interaction, in: db)
            }
            if maxTimestamp > 0 {
                try db.execute(
                    sql: """
                    UPDATE contacts
                    SET last_interaction_at = MAX(COALESCE(last_interaction_at, 0), ?),
                        updated_at = ?
                    WHERE id = ?
                    """,
                    arguments: [maxTimestamp, now, id]
                )
                try databaseManager.reindexContact(contactId: id, in: db)
            }
            return id
        }

        if contactId != nil {
            handleContactListMutation(for: savedContactId)
        } else {
            refreshContactListItem(contactId: savedContactId)
        }
        if selectedContactId == savedContactId {
            inspectorStore.reloadSelectedContact()
        }
    }

    private static func hudDateTimestamp(_ value: String) -> Int64 {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd"
        return Int64((formatter.date(from: value) ?? Date()).timeIntervalSince1970)
    }

    private static func normalizedSocialInput(_ raw: String?, for platform: SocialPlatform) throws -> String? {
        guard Normalization.nilIfBlank(raw) != nil else { return nil }
        guard let raw, let normalized = SocialHandleNormalizer.normalize(raw, for: platform) else {
            throw DatabaseError.invalidSocialHandle(platform.title)
        }
        return normalized
    }
}

struct PendingContactSelection {
    let contactId: Int64?
}

@Observable
final class InspectorStore {
    let databaseManager: DatabaseManager

    var selectedContactId: Int64?
    var hasUnsavedContactChanges = false
    private(set) var contact: Contact?
    private(set) var phones: [ContactPhone] = []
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

    var isContactSelectionPending: Bool {
        pendingContactSelection != nil
    }

    func requestContactSelection(_ contactId: Int64?) {
        pendingContactSelection = PendingContactSelection(contactId: contactId)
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
            phones = []
            interactions = []
            reminders = []
            eventParticipants = []
            contactEvents = []
            referredByContact = nil
            referredContacts = []
            return
        }

        contact = nil
        phones = []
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
                    let phones = try ContactPhone
                        .filter(Column("contact_id") == contactId)
                        .fetchAll(db)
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
                        phones: phones,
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
                    self.phones = snapshot.phones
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

private struct MainSnapshot {
    let phonesByContactId: [Int64: [ContactPhone]]
    let events: [Event]
    let participantsByEventId: [Int64: [EventParticipant]]
    let reminders: [Reminder]
    let pendingSuggestions: [MergeSuggestion]
    let touchesTodayCount: Int
    let smartLists: [SmartList]
    let smartListContactIDsById: [Int64: [Int64]]
    let smartListErrorsById: [Int64: String]
}

private struct InspectorSnapshot {
    let contact: Contact?
    let phones: [ContactPhone]
    let interactions: [Interaction]
    let reminders: [Reminder]
    let eventParticipants: [EventParticipant]
    let contactEvents: [Event]
    let referredByContact: Contact?
    let referredContacts: [Contact]
}
