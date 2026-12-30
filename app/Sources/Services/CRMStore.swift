import Foundation
import GRDB
import Observation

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
            if !isRestoringNavigationSnapshot {
                recordCurrentNavigationSnapshot(openedFromSearch: false)
            }
        }
    }
    var isGlobalSearchPresented: Bool = false
    var locationFilter: FilterSelection<String> = .all {
        didSet {
            guard locationFilter != oldValue else { return }
            flushPendingListRefreshIfNeeded()
            if !isRestoringNavigationSnapshot {
                recordCurrentNavigationSnapshot(openedFromSearch: false)
            }
        }
    }
    var relationshipFilter: FilterSelection<RelationshipLevel> = .all {
        didSet {
            guard relationshipFilter != oldValue else { return }
            flushPendingListRefreshIfNeeded()
            if !isRestoringNavigationSnapshot {
                recordCurrentNavigationSnapshot(openedFromSearch: false)
            }
        }
    }
    var stageFilter: FilterSelection<ContactStage> = .all {
        didSet {
            guard stageFilter != oldValue else { return }
            flushPendingListRefreshIfNeeded()
            if !isRestoringNavigationSnapshot {
                recordCurrentNavigationSnapshot(openedFromSearch: false)
            }
        }
    }
    var interestFilter: FilterSelection<InterestQuickFilter> = .all {
        didSet {
            guard interestFilter != oldValue else { return }
            flushPendingListRefreshIfNeeded()
            if !isRestoringNavigationSnapshot {
                recordCurrentNavigationSnapshot(openedFromSearch: false)
            }
        }
    }
    var hideDoNotDisturb: Bool = false {
        didSet {
            guard hideDoNotDisturb != oldValue else { return }
            flushPendingListRefreshIfNeeded()
            if !isRestoringNavigationSnapshot {
                recordCurrentNavigationSnapshot(openedFromSearch: false)
            }
        }
    }
    var sortOption: ContactSortOption {
        didSet {
            guard sortOption != oldValue else { return }
            if !isRestoringNavigationSnapshot {
                sortAscending = sortOption.defaultAscending
                UserDefaults.standard.set(sortOption.rawValue, forKey: Self.sortOptionDefaultsKey)
            }
            flushPendingListRefreshIfNeeded()
        }
    }
    var sortAscending: Bool {
        didSet {
            guard sortAscending != oldValue else { return }
            if !isRestoringNavigationSnapshot {
                UserDefaults.standard.set(sortAscending, forKey: Self.sortAscendingDefaultsKey)
            }
            flushPendingListRefreshIfNeeded()
        }
    }

    /// Row anchored and highlighted in the filtered contact list (decoupled from the inspector).
    var listAnchorContactId: Int64?
    /// Bounded Back/Forward navigation history stack.
    var navigationHistory = NavigationHistory()
    /// One-shot request to scroll the contact list to an anchored row on Back/Forward.
    var listScrollRequest: ListScrollRequest?
    @ObservationIgnored var nextListScrollRequestToken: Int = 0
    @ObservationIgnored var isRestoringNavigationSnapshot = false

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
        recordCurrentNavigationSnapshot(openedFromSearch: false)
    }

    func searchGlobalContacts(query: String, limit: Int = 30) throws -> [GlobalSearchResult] {
        let cachedContacts = allContacts
        let cachedChannels = channelsByContactId
        return try databaseManager.dbWriter.read { db in
            try databaseManager.searchGlobalContacts(
                query: query,
                limit: limit,
                cachedContacts: cachedContacts,
                cachedChannels: cachedChannels,
                in: db
            )
        }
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

    func contactListItem(id: Int64) -> ContactListItem? {
        allContacts.first { $0.id == id }
    }

    var activeTodayOrOverdueRemindersCount: Int {
        let endOfToday = Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: Date()) ?? Date()
        let cutoff = Int64(endOfToday.timeIntervalSince1970)
        return reminders.filter { !$0.isDone && $0.dueAt <= cutoff }.count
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

    func handleContactListMutation(for contactId: Int64) {
        if selectedContactId == contactId {
            pendingListRefreshContactIDs.insert(contactId)
        } else {
            refreshContactListItem(contactId: contactId)
        }
    }

    func refreshInspectorChannels(for contactId: Int64) {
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
