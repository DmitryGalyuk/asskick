import SwiftUI

/// Central column displaying contacts, today's tasks, event participants/smart-matching, or duplicate reviews.
struct ContactsTableView: View {
    @Bindable var store: CRMStore
    @Bindable var inspectorStore: InspectorStore
    let onRequestNewContact: () -> Void
    var onRequestEditSmartList: ((SmartList) -> Void)? = nil

    @State private var filteredContacts: [ContactListItem]?
    @State private var lastAppliedFilterRequest: ContactListFilterRequest?
    @State private var lastHandledScrollToken: Int = 0
    @State private var relativeReferenceDate = Date()
    @State var cachedFilterOptions = ContactFilterOptionsCache()
    @State private var displayedContactSelection: Int64?
    @State var saveAsSmartListDraft: SmartListDraftPayload? = nil
    @State var openFilterPopover: ContactFilterKind?
    @State var filterOrderWhilePopoverOpen: [ContactFilterKind]?

    @State var eventTab: EventDetailTab = .participants
    @State var matchEventLocationOnly: Bool = true
    @State var showCompletedReminders: Bool = false

    var searchText: String {
        get { store.listSearchText }
        nonmutating set { store.listSearchText = newValue }
    }
    var locationFilter: FilterSelection<String> {
        get { store.locationFilter }
        nonmutating set { store.locationFilter = newValue }
    }
    var relationshipFilter: FilterSelection<RelationshipLevel> {
        get { store.relationshipFilter }
        nonmutating set { store.relationshipFilter = newValue }
    }
    var stageFilter: FilterSelection<ContactStage> {
        get { store.stageFilter }
        nonmutating set { store.stageFilter = newValue }
    }
    var interestFilter: FilterSelection<InterestQuickFilter> {
        get { store.interestFilter }
        nonmutating set { store.interestFilter = newValue }
    }
    var hideDoNotDisturb: Bool {
        get { store.hideDoNotDisturb }
        nonmutating set { store.hideDoNotDisturb = newValue }
    }

    var body: some View {
        Group {
            switch store.sidebarSelection {
            case .todayTasks:
                todayTasksView
            case .mergeSuggestions:
                mergeSuggestionsView
            case .event(let eventId):
                if let event = store.events.first(where: { $0.id == eventId }) {
                    eventDetailView(event: event, eventId: eventId)
                } else {
                    ContentUnavailableView("Мероприятие не найдено", systemImage: "calendar.badge.exclamationmark")
                }
            default:
                contactsListView
            }
        }
        .navigationTitle(navigationTitle)
        .sheet(item: $saveAsSmartListDraft) { draft in
            SmartListEditorSheet(store: store, initialSQL: draft.sql)
        }
    }

    private var navigationTitle: String {
        switch store.sidebarSelection {
        case .todayTasks: return "Задачи на сегодня"
        case .upcomingBirthdays: return "Ближайшие дни рождения"
        case .mergeSuggestions: return "Потенциальные дубли"
        case .event(let id):
            return store.events.first(where: { $0.id == id })?.title ?? "Мероприятие"
        case .allContacts: return "Все контакты"
        case .smartList(let id):
            return store.smartLists.first(where: { $0.id == id })?.title ?? "Умный список"
        }
    }

    // MARK: - Contacts List Mode

    private var contactsListView: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                filterHeader
                Divider()

                if case .smartList(let listId) = store.sidebarSelection,
                   let sqlError = store.smartListErrorsById[listId] {
                    ContentUnavailableView {
                        Label("Ошибка в SQL-запросе списка", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(sqlError)
                    } actions: {
                        if let smartList = store.smartLists.first(where: { $0.id == listId }) {
                            Button("Редактировать запрос") {
                                onRequestEditSmartList?(smartList)
                            }
                        }
                    }
                } else {
                    if let filteredContacts, filteredContacts.isEmpty {
                        ContentUnavailableView {
                            Label("Контакты не найдены", systemImage: "person.slash")
                        } description: {
                            Text("Измените фильтры, строку поиска или добавьте новый контакт.")
                        } actions: {
                            Button("Новый контакт") {
                                onRequestNewContact()
                            }
                            if hasActiveFilters {
                                Button("Сбросить фильтры") {
                                    resetFilters()
                                }
                            }
                        }
                    } else if let filteredContacts {
                        List(filteredContacts, selection: $displayedContactSelection) { contact in
                            let isDimmedAnchor = store.isListAnchorDetached && store.listAnchorContactId == contact.id
                            contactRow(contact: contact)
                                .id(contact.id)
                                .tag(contact.id)
                                .listRowBackground(
                                    isDimmedAnchor
                                        ? RoundedRectangle(cornerRadius: 6)
                                            .fill(Color.accentColor.opacity(0.16))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 6)
                                                    .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
                                            )
                                            .padding(.horizontal, 4)
                                        : nil
                                )
                                .contentShape(Rectangle())
                                .simultaneousGesture(
                                    TapGesture().onEnded {
                                        if store.listAnchorContactId == contact.id &&
                                            (store.isListAnchorDetached || store.isViewingSearchResult) {
                                            store.selectContact(contact.id)
                                        }
                                    }
                                )
                                .draggable("asskick-contact:\(contact.id)") {
                                    Text(contact.displayName)
                                        .font(.callout.weight(.medium))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                                }
                        }
                        .listStyle(.inset)
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .task(id: contactFilterRequest) {
                await updateFilteredContacts()
            }
            .onAppear {
                syncDisplayedContactSelection()
                refreshFilterOptionsCacheIfNeeded()
                performPendingScrollIfNeeded(using: proxy)
            }
            .onChange(of: store.listScrollRequest) { _, _ in
                performPendingScrollIfNeeded(using: proxy)
            }
            .onChange(of: lastAppliedFilterRequest) { _, _ in
                performPendingScrollIfNeeded(using: proxy)
            }
            .onChange(of: store.contactListRevision) { _, _ in
                refreshFilterOptionsCacheIfNeeded()
            }
            .onChange(of: displayedContactSelection) { _, selection in
                if selection == nil && store.isListAnchorDetached {
                    return
                }
                if selection != store.listAnchorContactId || (selection != nil && store.isListAnchorDetached) {
                    store.selectContact(selection)
                }
            }
            .onChange(of: store.listAnchorContactId) { _, _ in
                syncDisplayedContactSelection()
            }
            .onChange(of: store.isListAnchorDetached) { _, _ in
                syncDisplayedContactSelection()
            }
            .onChange(of: inspectorStore.isContactSelectionPending) { _, isPending in
                if !isPending {
                    syncDisplayedContactSelection()
                }
            }
            .onChange(of: contactFilterRequest) { oldRequest, newRequest in
                guard oldRequest.sidebarSelection != newRequest.sidebarSelection ||
                        oldRequest.searchText != newRequest.searchText ||
                        oldRequest.locationFilter != newRequest.locationFilter ||
                        oldRequest.relationshipFilter != newRequest.relationshipFilter ||
                        oldRequest.stageFilter != newRequest.stageFilter ||
                        oldRequest.interestFilter != newRequest.interestFilter ||
                        oldRequest.hideDoNotDisturb != newRequest.hideDoNotDisturb else {
                    return
                }
                store.contactListQueryDidChange()
            }
        }
    }

    private func contactRow(contact: ContactListItem) -> some View {
        let contactId = contact.id
        let isUpcomingBirthday = store.upcomingBirthdayContactIDs.contains(contactId)
        let birthdayEntry = store.upcomingBirthdaysByContactId[contactId]

        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(contact.displayName)
                        .font(.body.weight(.medium))
                        .lineLimit(1)

                    if isUpcomingBirthday {
                        Text("🎂")
                            .help(birthdayTooltip(for: birthdayEntry))
                    }

                    if contact.doNotDisturb {
                        Image(systemName: "hand.raised.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .help("Сложный контакт / Не трогать")
                    }
                }

                HStack(spacing: 6) {
                    badgePill(
                        text: contact.relationshipLevel.localizedTitle,
                        color: relationshipColor(contact.relationshipLevel)
                    )
                    badgePill(
                        text: contact.stage.localizedTitle,
                        color: stageColor(contact.stage)
                    )

                    if let location = formattedLocation(country: contact.countryCode, city: contact.city) {
                        Text(location)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 3) {
                if store.sidebarSelection == .upcomingBirthdays, let birthdayEntry {
                    Text(birthdayCountdownLabel(birthdayEntry))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.pink)
                }

                Text(relativeInteractionText(timestamp: contact.lastInteractionAt))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }

    private func performPendingScrollIfNeeded(using proxy: ScrollViewProxy) {
        guard let request = store.listScrollRequest,
              request.token > lastHandledScrollToken,
              let filteredContacts else {
            return
        }
        // Wait for the refreshed filtered list if a filter/sidebar transition is still in flight.
        guard lastAppliedFilterRequest == contactFilterRequest else {
            return
        }
        lastHandledScrollToken = request.token
        guard filteredContacts.contains(where: { $0.id == request.contactId }) else {
            return
        }
        DispatchQueue.main.async {
            proxy.scrollTo(request.contactId, anchor: .center)
        }
    }

    private func syncDisplayedContactSelection() {
        let targetSelection = store.isListAnchorDetached ? nil : store.listAnchorContactId
        if displayedContactSelection != targetSelection {
            displayedContactSelection = targetSelection
        }
    }

    private var contactFilterRequest: ContactListFilterRequest {
        let smartListIDs: Set<Int64>
        if case .smartList(let listID) = store.sidebarSelection {
            smartListIDs = Set(store.smartListContactIDsById[listID] ?? [])
        } else {
            smartListIDs = []
        }
        return ContactListFilterRequest(
            revision: store.contactListRevision,
            sidebarSelection: store.sidebarSelection,
            searchText: searchText,
            locationFilter: locationFilter,
            relationshipFilter: relationshipFilter,
            stageFilter: stageFilter,
            interestFilter: interestFilter,
            hideDoNotDisturb: hideDoNotDisturb,
            sortOption: store.sortOption,
            sortAscending: store.sortAscending,
            birthdayContactIDs: store.upcomingBirthdayContactIDs,
            smartListContactIDs: smartListIDs
        )
    }

    private func updateFilteredContacts() async {
        let request = contactFilterRequest
        let contacts = store.allContacts

        do {
            try await Task.sleep(nanoseconds: 70_000_000)
        } catch {
            return
        }
        guard !Task.isCancelled, request == contactFilterRequest else { return }

        let filteringTask = Task.detached(priority: .userInitiated) {
            ContactListFiltering.filter(contacts, request: request)
        }
        let result = await withTaskCancellationHandler {
            await filteringTask.value
        } onCancel: {
            filteringTask.cancel()
        }
        guard !Task.isCancelled, let result else { return }
        withTransaction(Transaction(animation: nil)) {
            relativeReferenceDate = Date()
            filteredContacts = result
            lastAppliedFilterRequest = request
        }
    }

    // MARK: - Formatting Helpers

    func badgePill(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    func formattedLocation(country: String?, city: String?) -> String? {
        let parts = [country, city].compactMap { Normalization.nilIfBlank($0) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func relativeInteractionText(timestamp: Int64?) -> String {
        guard let timestamp else { return "Не касались" }
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        return TableDateFormatters.relative.localizedString(for: date, relativeTo: relativeReferenceDate)
    }

    func formatDateTime(_ timestamp: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        return TableDateFormatters.dateTime.string(from: date)
    }

    private func birthdayCountdownLabel(_ entry: UpcomingBirthday) -> String {
        if entry.daysUntil == 0 {
            return "Сегодня!"
        } else if entry.daysUntil == 1 {
            return "Завтра"
        } else {
            return "через \(entry.daysUntil) дн."
        }
    }

    private func birthdayTooltip(for entry: UpcomingBirthday?) -> String {
        guard let entry else { return "Скоро день рождения" }
        let ageSuffix = entry.turningAge.map { " (исполняется \($0))" } ?? ""
        return "День рождения: \(birthdayCountdownLabel(entry))\(ageSuffix)"
    }

    func relationshipColor(_ level: RelationshipLevel) -> Color {
        switch level {
        case .unknown: return .secondary
        case .acquaintance: return .blue
        case .goodContact: return .teal
        case .close: return .green
        }
    }

    func stageColor(_ stage: ContactStage) -> Color {
        switch stage {
        case .new: return .gray
        case .warming: return .orange
        case .needFound: return .cyan
        case .pitched: return .indigo
        case .client: return .green
        case .partner: return .mint
        case .declined: return .brown
        }
    }

    func participantColor(_ status: ParticipantStatus) -> Color {
        switch status {
        case .candidate: return .secondary
        case .invited: return .blue
        case .confirmed: return .green
        case .attended: return .mint
        case .declined: return .red
        }
    }
}

private enum TableDateFormatters {
    static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.unitsStyle = .short
        return formatter
    }()

    static let dateTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()
}

struct SmartListDraftPayload: Identifiable {
    let id = UUID()
    let sql: String
}

enum EventDetailTab: CaseIterable {
    case participants
    case smartMatch

    var title: String {
        switch self {
        case .participants: return "Участники"
        case .smartMatch: return "Умный подбор"
        }
    }
}
