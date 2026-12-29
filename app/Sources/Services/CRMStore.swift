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
    let channelRegistry: ContactChannelRegistry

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
    private(set) var channelsByContactId: [Int64: [ContactChannel]] = [:]
    private(set) var events: [Event] = []
    private(set) var participantsByEventId: [Int64: [EventParticipant]] = [:]
    private(set) var reminders: [Reminder] = []
    private(set) var pendingSuggestions: [MergeSuggestion] = []
    private(set) var touchesTodayCount: Int = 0
    private(set) var upcomingBirthdays: [UpcomingBirthday] = []
    private(set) var upcomingBirthdayContactIDs: Set<Int64> = []
    private(set) var upcomingBirthdaysByContactId: [Int64: UpcomingBirthday] = [:]
    private(set) var smartLists: [SmartList] = []
    private(set) var smartListContactIDsById: [Int64: [Int64]] = [:]
    private(set) var smartListErrorsById: [Int64: String] = [:]
    var lastErrorMessage: String?

    @ObservationIgnored private var pendingListRefreshContactIDs: Set<Int64> = []
    var hasPendingListRefresh: Bool { !pendingListRefreshContactIDs.isEmpty }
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
        do {
            let types = try databaseManager.dbWriter.read { db in
                try ContactChannelType
                    .filter(Column("is_active") == true)
                    .order(Column("sort_order").asc)
                    .fetchAll(db)
            }
            self.channelRegistry = ContactChannelRegistry(channelTypes: types)
        } catch {
            self.channelRegistry = ContactChannelRegistry()
            self.lastErrorMessage = error.localizedDescription
        }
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
            let channels = try ContactChannel.fetchAll(db)
            let channelsGrouped = Dictionary(grouping: channels, by: \.contactId)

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
                channelsByContactId: channelsGrouped,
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
                    self.channelsByContactId = snapshot.channelsByContactId
                    self.events = snapshot.events
                    self.participantsByEventId = snapshot.participantsByEventId
                    self.reminders = snapshot.reminders
                    self.pendingSuggestions = snapshot.pendingSuggestions
                    self.touchesTodayCount = snapshot.touchesTodayCount
                    let birthdaysByContactId = Dictionary(
                        birthdays.compactMap { entry in entry.contact.id.map { ($0, entry) } },
                        uniquingKeysWith: { first, _ in first }
                    )
                    self.upcomingBirthdays = birthdays
                    self.upcomingBirthdaysByContactId = birthdaysByContactId
                    self.upcomingBirthdayContactIDs = Set(birthdaysByContactId.keys)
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
    func addChannel(_ input: NormalizedChannelInput, to contactId: Int64) -> Bool {
        do {
            try databaseManager.dbWriter.write { db in
                let existing = try ContactChannel
                    .filter(Column("contact_id") == contactId
                            && Column("type_code") == input.typeCode
                            && Column("value") == input.value)
                    .fetchOne(db)
                guard existing == nil else {
                    throw DatabaseError.invalidDatabaseArgument("Такой способ связи уже добавлен.")
                }
                _ = try databaseManager.addChannel(input, to: contactId, in: db)
                guard input.typeCode == "phone" else { return }
                guard var contact = try Contact.fetchOne(db, key: contactId),
                      Normalization.nilIfBlank(contact.countryCode) == nil,
                      let detected = CountryCatalog.detectCountry(fromPhone: "+\(input.value)") else {
                    return
                }
                contact.countryCode = detected
                _ = try databaseManager.saveContact(contact, in: db)
            }
            handleContactListMutation(for: contactId)
            refreshInspectorChannels(for: contactId)
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func updateChannel(id: Int64, input: NormalizedChannelInput, contactId: Int64) -> Bool {
        do {
            try databaseManager.dbWriter.write { db in
                let duplicate = try ContactChannel
                    .filter(Column("contact_id") == contactId
                            && Column("type_code") == input.typeCode
                            && Column("value") == input.value
                            && Column("id") != id)
                    .fetchOne(db)
                guard duplicate == nil else {
                    throw DatabaseError.invalidDatabaseArgument("Такой способ связи уже добавлен.")
                }
                try db.execute(
                    sql: "UPDATE contact_channels SET type_code = ?, value = ? WHERE id = ? AND contact_id = ?",
                    arguments: [input.typeCode, input.value, id, contactId]
                )
                try databaseManager.reindexContact(contactId: contactId, in: db)
                guard input.typeCode == "phone" else { return }
                guard var contact = try Contact.fetchOne(db, key: contactId),
                      Normalization.nilIfBlank(contact.countryCode) == nil,
                      let detected = CountryCatalog.detectCountry(fromPhone: "+\(input.value)") else {
                    return
                }
                contact.countryCode = detected
                _ = try databaseManager.saveContact(contact, in: db)
            }
            handleContactListMutation(for: contactId)
            refreshInspectorChannels(for: contactId)
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func setPrimaryChannel(channelId: Int64, contactId: Int64) -> Bool {
        do {
            try databaseManager.setPrimaryChannel(channelId: channelId, contactId: contactId)
            handleContactListMutation(for: contactId)
            refreshInspectorChannels(for: contactId)
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func promoteChannelToPrimary(
        contactId: Int64,
        typeCode: String,
        value: String,
        sortOrder: Int = 0
    ) -> Bool {
        guard let meta = channelRegistry.meta(for: typeCode) else {
            lastErrorMessage = "Неизвестный тип способа связи."
            return false
        }
        let normalized: NormalizedChannelInput
        switch channelRegistry.strategy(for: typeCode).parseAndNormalize(value, meta: meta) {
        case .success(let input):
            normalized = input
        case .failure(let error):
            lastErrorMessage = error.localizedDescription
            return false
        }
        do {
            _ = try databaseManager.promoteChannelToPrimary(
                contactId: contactId,
                typeCode: normalized.typeCode,
                value: normalized.value,
                sortOrder: sortOrder
            )
            handleContactListMutation(for: contactId)
            refreshInspectorChannels(for: contactId)
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    func deleteChannel(_ channel: ContactChannel) {
        guard let channelId = channel.id else { return }
        do {
            try databaseManager.dbWriter.write { db in
                let existing = try ContactChannel.fetchOne(db, key: channelId)
                _ = try ContactChannel.deleteOne(db, key: channelId)
                if existing?.isPrimary == true {
                    let remaining = try databaseManager.fetchChannels(for: channel.contactId, in: db)
                    if let nextPrimary = remaining.first, let nextId = nextPrimary.id {
                        try db.execute(
                            sql: "UPDATE contact_channels SET is_primary = 1 WHERE id = ?",
                            arguments: [nextId]
                        )
                    }
                }
                try databaseManager.reindexContact(contactId: channel.contactId, in: db)
            }
            handleContactListMutation(for: channel.contactId)
            refreshInspectorChannels(for: channel.contactId)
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
        let channels = channelsByContactId[reminder.contactId] ?? []
        let channelTitles = Dictionary(uniqueKeysWithValues: channelRegistry.channelTypes.map { ($0.code, $0.title) })
        do {
            guard let contact = try databaseManager.dbWriter.read({ db in
                try Contact.fetchOne(db, key: reminder.contactId)
            }) else { return }
            _ = try CalendarExportService.exportReminder(
                reminder,
                contact: contact,
                channels: channels,
                channelTitles: channelTitles,
                openInCalendar: true
            )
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
                primary.tgId = Normalization.nilIfBlank(primary.tgId) ?? secondary.tgId
                primary.waJid = Normalization.nilIfBlank(primary.waJid) ?? secondary.waJid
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

                // Reassign child records from secondary to primary, keeping at most one primary channel
                var primaryHasMainChannel = try ContactChannel
                    .filter(Column("contact_id") == suggestion.contactIdA && Column("is_primary") == true)
                    .fetchCount(db) > 0
                let secondaryChannels = try ContactChannel
                    .filter(Column("contact_id") == suggestion.contactIdB)
                    .order(Column("is_primary").desc, Column("sort_order").asc, Column("id").asc)
                    .fetchAll(db)
                for channel in secondaryChannels {
                    let shouldBePrimary = !primaryHasMainChannel && channel.isPrimary
                    try db.execute(
                        sql: """
                        INSERT OR IGNORE INTO contact_channels(contact_id, type_code, value, is_primary, sort_order, created_at)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """,
                        arguments: [
                            suggestion.contactIdA,
                            channel.typeCode,
                            channel.value,
                            shouldBePrimary,
                            channel.sortOrder,
                            channel.createdAt
                        ]
                    )
                    if shouldBePrimary && db.changesCount > 0 {
                        primaryHasMainChannel = true
                    }
                }
                try db.execute(sql: "DELETE FROM contact_channels WHERE contact_id = ?", arguments: [suggestion.contactIdB])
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
            pendingListRefreshContactIDs.removeAll()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func flushPendingListRefreshIfNeeded() {
        guard !pendingListRefreshContactIDs.isEmpty else { return }
        refreshContactListItems(ids: pendingListRefreshContactIDs)
    }

    func contactListQueryDidChange() {
        flushPendingListRefreshIfNeeded()
    }

    func refreshContactListItems(ids: Set<Int64>) {
        guard !ids.isEmpty else { return }
        do {
            let items = try databaseManager.dbWriter.read { db in
                try ids.compactMap { id in
                    try databaseManager.fetchContactListItem(id: id, in: db)
                }
            }
            allContacts.removeAll { ids.contains($0.id) }
            for item in items {
                let insertionIndex = allContacts.firstIndex { existing in
                    existing.updatedAt < item.updatedAt ||
                        (existing.updatedAt == item.updatedAt && existing.displayName.localizedCompare(item.displayName) == .orderedDescending)
                } ?? allContacts.endIndex
                allContacts.insert(item, at: insertionIndex)
            }
            contactListRevision &+= 1
            pendingListRefreshContactIDs.subtract(ids)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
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
            pendingListRefreshContactIDs.insert(contactId)
        } else {
            refreshContactListItem(contactId: contactId)
        }
    }

    private func refreshInspectorChannels(for contactId: Int64) {
        guard inspectorStore.selectedContactId == contactId else { return }
        do {
            let snapshot = try databaseManager.dbWriter.read { db in
                let contact = try Contact.fetchOne(db, key: contactId)
                let channels = try databaseManager.fetchChannels(for: contactId, in: db)
                return (contact, channels)
            }
            if let contact = snapshot.0 { inspectorStore.updateContact(contact) }
            inspectorStore.updateChannels(snapshot.1)
        } catch {
            lastErrorMessage = error.localizedDescription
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

private struct MainSnapshot {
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
