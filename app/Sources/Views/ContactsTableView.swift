import SwiftUI

/// Central column displaying contacts, today's tasks, event participants/smart-matching, or duplicate reviews.
struct ContactsTableView: View {
    @Bindable var store: CRMStore
    @Bindable var inspectorStore: InspectorStore
    let onRequestNewContact: () -> Void
    var onRequestEditSmartList: ((SmartList) -> Void)? = nil

    @State private var searchText: String = ""
    @State private var filteredContacts: [ContactListItem]?
    @State private var relativeReferenceDate = Date()
    @State private var cachedFilterOptions = ContactFilterOptionsCache()
    @State private var displayedContactSelection: Int64?
    @State private var locationFilter: FilterSelection<String> = .all
    @State private var relationshipFilter: FilterSelection<RelationshipLevel> = .all
    @State private var stageFilter: FilterSelection<ContactStage> = .all
    @State private var interestFilter: FilterSelection<InterestQuickFilter> = .all
    @State private var hideDoNotDisturb: Bool = false
    @State private var saveAsSmartListDraft: SmartListDraftPayload? = nil
    @State private var openFilterPopover: ContactFilterKind?
    @State private var filterOrderWhilePopoverOpen: [ContactFilterKind]?

    @State private var eventTab: EventDetailTab = .participants
    @State private var matchEventLocationOnly: Bool = true
    @State private var showCompletedReminders: Bool = false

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
        case .warmProduct: return "Тёплые (продукт)"
        case .warmBusiness: return "Тёплые (бизнес)"
        case .clients: return "Клиенты"
        case .partners: return "Партнёры"
        case .stale30Days: return "Давно не касались (30+ дн.)"
        case .smartList(let id):
            return store.smartLists.first(where: { $0.id == id })?.title ?? "Умный список"
        }
    }

    // MARK: - Contacts List Mode

    private var contactsListView: some View {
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
                        contactRow(contact: contact)
                            .tag(contact.id)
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
            displayedContactSelection = inspectorStore.selectedContactId
            refreshFilterOptionsCacheIfNeeded()
        }
        .onChange(of: store.contactListRevision) { _, _ in
            refreshFilterOptionsCacheIfNeeded()
        }
        .onChange(of: displayedContactSelection) { _, selection in
            store.selectContact(selection)
        }
        .onChange(of: inspectorStore.selectedContactId) { _, selection in
            displayedContactSelection = selection
        }
        .onChange(of: inspectorStore.isContactSelectionPending) { _, isPending in
            if !isPending {
                displayedContactSelection = inspectorStore.selectedContactId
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

    private var filterHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Поиск по имени, нику, телефону, досье или чатам (FTS5)...", text: $searchText)
                        .textFieldStyle(.plain)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )

                if hasActiveFilters {
                    Button {
                        let baseSQL: String?
                        if case .smartList(let listId) = store.sidebarSelection {
                            baseSQL = store.smartLists.first(where: { $0.id == listId })?.sqlQuery
                        } else {
                            baseSQL = nil
                        }
                        let sql = SmartListSQLService.buildFilterSQL(
                            sidebarSelection: store.sidebarSelection,
                            baseSmartListSQL: baseSQL,
                            searchText: searchText,
                            hideDoNotDisturb: hideDoNotDisturb,
                            locationSelection: locationFilter,
                            relationshipSelection: relationshipFilter,
                            stageSelection: stageFilter,
                            interestSelection: interestFilter
                        )
                        saveAsSmartListDraft = SmartListDraftPayload(sql: sql)
                    } label: {
                        Label("Сохранить как список", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Picker("Сортировка", selection: Binding(
                    get: { store.sortOption },
                    set: { store.sortOption = $0 }
                )) {
                    ForEach(ContactSortOption.allCases) { option in
                        Text(option.localizedTitle).tag(option)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    store.sortAscending.toggle()
                } label: {
                    Image(systemName: store.sortAscending ? "arrow.up" : "arrow.down")
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(store.sortAscending ? "По возрастанию" : "По убыванию")
            }

            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(orderedFilterKinds, id: \.self) { kind in
                            filterControl(for: kind)
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                Button("Сбросить все") {
                    resetFilters()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!hasActiveFilters)
                .help("Сбросить поиск и все фильтры")
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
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
        }
    }

    private func refreshFilterOptionsCacheIfNeeded() {
        let revision = store.contactListRevision
        guard cachedFilterOptions.revision != revision else { return }
        cachedFilterOptions = buildFilterOptionsCache(for: store.allContacts, revision: revision)
    }

    private func buildFilterOptionsCache(for contacts: [ContactListItem], revision: Int) -> ContactFilterOptionsCache {
        var locationCounts: [String: Int] = [:]
        var locationBlankCount = 0
        var relationshipCounts: [RelationshipLevel: Int] = [:]
        var stageCounts: [ContactStage: Int] = [:]
        var interestBlankCount = 0
        var interestCounts: [InterestQuickFilter: Int] = [:]
        let interestCases = InterestQuickFilter.allCases.filter { $0 != .all }

        for contact in contacts {
            if let location = formattedLocation(country: contact.countryCode, city: contact.city) {
                locationCounts[location, default: 0] += 1
            } else {
                locationBlankCount += 1
            }
            relationshipCounts[contact.relationshipLevel, default: 0] += 1
            stageCounts[contact.stage, default: 0] += 1
            if contact.interestProduct == .none && contact.interestBusiness == .none {
                interestBlankCount += 1
            }
            for filter in interestCases where interestFilterMatches(filter, contact: contact) {
                interestCounts[filter, default: 0] += 1
            }
        }

        let locationOptions = [FilterOption(value: .blank, title: "(Пусто)", count: locationBlankCount)] +
            locationCounts.keys.sorted().map { location in
                FilterOption(
                    value: .value(location),
                    title: locationOptionTitle(for: location),
                    count: locationCounts[location, default: 0]
                )
            }

        let relationshipOptions = [FilterOption(value: .blank, title: "(Пусто)", count: 0)] +
            RelationshipLevel.allCases.map { level in
                FilterOption(value: .value(level), title: level.localizedTitle, count: relationshipCounts[level, default: 0])
            }

        let stageOptions = [FilterOption(value: .blank, title: "(Пусто)", count: 0)] +
            ContactStage.allCases.map { stage in
                FilterOption(value: .value(stage), title: stage.localizedTitle, count: stageCounts[stage, default: 0])
            }

        let interestOptions = [FilterOption(value: .blank, title: "(Пусто)", count: interestBlankCount)] +
            interestCases.map { filter in
                FilterOption(value: .value(filter), title: filter.title, count: interestCounts[filter, default: 0])
            }

        return ContactFilterOptionsCache(
            revision: revision,
            locationOptions: locationOptions,
            knownLocationValues: Set(locationCounts.keys),
            relationshipOptions: relationshipOptions,
            stageOptions: stageOptions,
            interestOptions: interestOptions
        )
    }

    private func locationOptionTitle(for location: String) -> String {
        let components = location.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let countryCode = components.first
        let cityName = components.count > 1 ? components.dropFirst().joined(separator: ", ") : nil
        var title = location
        if let countryCode, let entry = CountryCatalog.entry(for: countryCode) {
            title = entry.flag + " " + entry.nameRU
            if let cityName, !cityName.isEmpty {
                title += ", " + CityCatalog.displayName(for: cityName, countryCode: countryCode)
            }
        } else if let cityName {
            title = CityCatalog.displayName(for: cityName, countryCode: nil)
        }
        return title
    }

    private var locationFilterOptions: [FilterOption<String>] {
        let baseOptions = cachedFilterOptions.locationOptions
        guard case .subset(let selected) = locationFilter else {
            return baseOptions
        }
        var missingLocations: [String] = []
        for value in selected {
            if case .value(let location) = value,
               !cachedFilterOptions.knownLocationValues.contains(location) {
                missingLocations.append(location)
            }
        }
        guard !missingLocations.isEmpty else {
            return baseOptions
        }
        var merged = Array(baseOptions.dropFirst())
        for location in missingLocations {
            merged.append(FilterOption(value: .value(location), title: locationOptionTitle(for: location), count: 0))
        }
        merged.sort { lhs, rhs in
            guard case .value(let lhsKey) = lhs.value,
                  case .value(let rhsKey) = rhs.value else {
                return false
            }
            return lhsKey < rhsKey
        }
        return (baseOptions.first.map { [$0] } ?? []) + merged
    }

    private var relationshipFilterOptions: [FilterOption<RelationshipLevel>] {
        cachedFilterOptions.relationshipOptions
    }

    private var stageFilterOptions: [FilterOption<ContactStage>] {
        cachedFilterOptions.stageOptions
    }

    private var interestFilterOptions: [FilterOption<InterestQuickFilter>] {
        cachedFilterOptions.interestOptions
    }

    private var orderedFilterKinds: [ContactFilterKind] {
        if let filterOrderWhilePopoverOpen {
            return filterOrderWhilePopoverOpen
        }
        return ContactFilterKind.allCases.sorted { lhs, rhs in
            let lhsIsActive = isFilterActive(lhs)
            let rhsIsActive = isFilterActive(rhs)
            return lhsIsActive == rhsIsActive ? lhs.rawValue < rhs.rawValue : lhsIsActive
        }
    }

    @ViewBuilder
    private func filterControl(for kind: ContactFilterKind) -> some View {
        switch kind {
        case .location:
            let options = locationFilterOptions
            QuickFilterChip(
                title: "Город",
                label: selectionLabel(locationFilter, title: "Город", options: options),
                selection: $locationFilter,
                options: options,
                isActive: locationFilter != .all,
                isPopoverPresented: popoverBinding(for: .location)
            )
        case .relationship:
            let options = relationshipFilterOptions
            QuickFilterChip(
                title: "Глубина отношений",
                label: selectionLabel(relationshipFilter, title: "Глубина", options: options),
                selection: $relationshipFilter,
                options: options,
                isActive: relationshipFilter != .all,
                isPopoverPresented: popoverBinding(for: .relationship)
            )
        case .stage:
            let options = stageFilterOptions
            QuickFilterChip(
                title: "Этап",
                label: selectionLabel(stageFilter, title: "Этап", options: options),
                selection: $stageFilter,
                options: options,
                isActive: stageFilter != .all,
                isPopoverPresented: popoverBinding(for: .stage)
            )
        case .interest:
            let options = interestFilterOptions
            QuickFilterChip(
                title: "Интерес",
                label: selectionLabel(interestFilter, title: "Интерес", options: options),
                selection: $interestFilter,
                options: options,
                isActive: interestFilter != .all,
                isPopoverPresented: popoverBinding(for: .interest)
            )
        case .doNotDisturb:
            Toggle("Скрыть сложные", isOn: $hideDoNotDisturb)
                .toggleStyle(.checkbox)
                .font(.caption.weight(hideDoNotDisturb ? .semibold : .regular))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    hideDoNotDisturb ? Color.accentColor.opacity(0.12) : Color.clear,
                    in: Capsule()
                )
                .overlay {
                    Capsule()
                        .stroke(
                            hideDoNotDisturb ? Color.accentColor : Color.secondary.opacity(0.25),
                            lineWidth: 1
                        )
                }
        }
    }

    private func selectionLabel<Value: Hashable & Sendable>(
        _ selection: FilterSelection<Value>,
        title: String,
        options: [FilterOption<Value>]
    ) -> String {
        switch selection {
        case .all:
            return title
        case .subset(let selected):
            guard !selected.isEmpty else { return "\(title) (0)" }
            guard selected.count == 1, let value = selected.first else {
                return "\(title) (\(selected.count))"
            }
            let selectedTitle = options.first(where: { $0.value == value })?.title ?? "(Пусто)"
            return "\(title): \(selectedTitle)"
        }
    }

    private func popoverBinding(for kind: ContactFilterKind) -> Binding<Bool> {
        Binding(
            get: { openFilterPopover == kind },
            set: { isPresented in
                if isPresented {
                    if filterOrderWhilePopoverOpen == nil {
                        filterOrderWhilePopoverOpen = orderedFilterKinds
                    }
                    openFilterPopover = kind
                } else if openFilterPopover == kind {
                    openFilterPopover = nil
                    filterOrderWhilePopoverOpen = nil
                }
            }
        )
    }

    private func isFilterActive(_ kind: ContactFilterKind) -> Bool {
        switch kind {
        case .location: return locationFilter != .all
        case .relationship: return relationshipFilter != .all
        case .stage: return stageFilter != .all
        case .interest: return interestFilter != .all
        case .doNotDisturb: return hideDoNotDisturb
        }
    }

    private func interestFilterMatches(_ filter: InterestQuickFilter, contact: ContactListItem) -> Bool {
        switch filter {
        case .all: return true
        case .productYes: return contact.interestProduct == .yes
        case .businessYes: return contact.interestBusiness == .yes
        case .eitherYes:
            return contact.interestProduct == .yes || contact.interestBusiness == .yes
        }
    }

    private var hasActiveFilters: Bool {
        !searchText.isEmpty ||
        locationFilter != .all ||
        relationshipFilter != .all ||
        stageFilter != .all ||
        interestFilter != .all ||
        hideDoNotDisturb
    }

    private func resetFilters() {
        searchText = ""
        locationFilter = .all
        relationshipFilter = .all
        stageFilter = .all
        interestFilter = .all
        hideDoNotDisturb = false
    }

    // MARK: - Today Tasks Mode

    private var todayTasksView: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Активные и просроченные задачи")
                    .font(.headline)
                Spacer()
                Toggle("Показывать выполненные", isOn: $showCompletedReminders)
                    .toggleStyle(.checkbox)
                    .font(.caption)
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))

            Divider()

            let endOfToday = Int64((Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: Date()) ?? Date()).timeIntervalSince1970)
            let visibleReminders = store.reminders.filter { reminder in
                if showCompletedReminders {
                    return true
                }
                return !reminder.isDone && reminder.dueAt <= endOfToday
            }

            if visibleReminders.isEmpty {
                ContentUnavailableView(
                    "Нет задач на сегодня",
                    systemImage: "checkmark.circle",
                    description: Text("Отличная работа! Все задачи на сегодня закрыты.")
                )
            } else {
                List(visibleReminders) { reminder in
                    reminderRow(reminder)
                }
                .listStyle(.inset)
            }
        }
    }

    private func reminderRow(_ reminder: Reminder) -> some View {
        let contact = store.contactListItem(id: reminder.contactId)
        let isOverdue = !reminder.isDone && reminder.dueAt < Int64(Date().timeIntervalSince1970)

        return HStack(spacing: 10) {
            Button {
                store.toggleReminderDone(reminder)
            } label: {
                Image(systemName: reminder.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(reminder.isDone ? .green : .secondary)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 3) {
                Text(reminder.title)
                    .font(.body.weight(.medium))
                    .strikethrough(reminder.isDone)
                    .foregroundStyle(reminder.isDone ? .secondary : .primary)

                HStack(spacing: 8) {
                    if let contact {
                        Button {
                            store.selectContact(contact.id)
                        } label: {
                            Label(contact.displayName, systemImage: "person")
                                .font(.caption)
                        }
                        .buttonStyle(.link)
                    }

                    Text(formatDateTime(reminder.dueAt))
                        .font(.caption)
                        .foregroundStyle(isOverdue ? .red : .secondary)
                }
            }

            Spacer()

            Button("📅 .ics") {
                store.exportReminderToCalendar(reminder)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Экспортировать задачу в Apple Calendar")
        }
        .padding(.vertical, 4)
    }

    // MARK: - Event Detail & Smart Match Mode

    private func eventDetailView(event: Event, eventId: Int64) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(event.title)
                        .font(.title3.bold())
                    Spacer()
                    badgePill(text: event.eventType.localizedTitle, color: .blue)
                    badgePill(text: event.format.localizedTitle, color: event.format == .offline ? .orange : .teal)
                }

                HStack(spacing: 12) {
                    if let loc = formattedLocation(country: event.countryCode, city: event.city) {
                        Label(loc, systemImage: "mappin.and.ellipse")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let startsAt = event.startsAt {
                        Label(formatDateTime(startsAt), systemImage: "calendar")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let description = Normalization.nilIfBlank(event.description) {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Picker("Раздел мероприятия", selection: $eventTab) {
                    ForEach(EventDetailTab.allCases, id: \.self) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))

            Divider()

            switch eventTab {
            case .participants:
                eventParticipantsList(eventId: eventId)
            case .smartMatch:
                eventSmartMatchList(event: event, eventId: eventId)
            }
        }
    }

    private func eventParticipantsList(eventId: Int64) -> some View {
        let participants = store.participantsByEventId[eventId] ?? []

        return Group {
            if participants.isEmpty {
                ContentUnavailableView(
                    "Пока нет участников",
                    systemImage: "person.2",
                    description: Text("Перетащите контакт мышкой на это мероприятие в левой панели или воспользуйтесь вкладкой «Умный подбор».")
                )
            } else {
                List {
                    ForEach(participants, id: \.contactId) { participant in
                        if let contact = store.contactListItem(id: participant.contactId) {
                            let currentStatus = ParticipantStatus(rawValue: participant.status) ?? .candidate
                            HStack(spacing: 10) {
                                Button {
                                    store.selectContact(contact.id)
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(contact.displayName)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                        HStack(spacing: 6) {
                                            Text(contact.stage.localizedTitle)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                            if let loc = formattedLocation(country: contact.countryCode, city: contact.city) {
                                                Text("· \(loc)")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                }
                                .buttonStyle(.plain)

                                Spacer()

                                Menu {
                                    ForEach(ParticipantStatus.allCases, id: \.self) { status in
                                        Button {
                                            store.updateParticipantStatus(
                                                eventId: eventId,
                                                contactId: participant.contactId,
                                                status: status
                                            )
                                        } label: {
                                            if status == currentStatus {
                                                Label(status.localizedTitle, systemImage: "checkmark")
                                            } else {
                                                Text(status.localizedTitle)
                                            }
                                        }
                                    }
                                    Divider()
                                    Button("Удалить из мероприятия", role: .destructive) {
                                        store.removeParticipant(eventId: eventId, contactId: participant.contactId)
                                    }
                                } label: {
                                    badgePill(text: currentStatus.localizedTitle, color: participantColor(currentStatus))
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                            }
                            .padding(.vertical, 3)
                            .draggable("asskick-contact:\(participant.contactId)") {
                                Text(contact.displayName)
                                    .font(.callout.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func eventSmartMatchList(event: Event, eventId: Int64) -> some View {
        let existingIDs = Set((store.participantsByEventId[eventId] ?? []).map(\.contactId))
        let hasEventLocation = event.format == .offline &&
            (Normalization.nilIfBlank(event.countryCode) != nil || Normalization.nilIfBlank(event.city) != nil)

        let candidates = store.allContacts.filter { contact in
            let contactId = contact.id
            if existingIDs.contains(contactId) { return false }
            if contact.doNotDisturb { return false }
            if contact.stage == .declined { return false }

            if hasEventLocation && matchEventLocationOnly {
                let eventCity = Normalization.nilIfBlank(event.city)?.lowercased()
                let eventCountry = Normalization.nilIfBlank(event.countryCode)?.lowercased()
                let contactCity = Normalization.nilIfBlank(contact.city)?.lowercased()
                let contactCountry = Normalization.nilIfBlank(contact.countryCode)?.lowercased()

                if let eventCity {
                    if contactCity != eventCity { return false }
                } else if let eventCountry {
                    if contactCountry != eventCountry { return false }
                }
            }
            return true
        }

        return VStack(spacing: 0) {
            HStack {
                Text("Исключены: отказы, сложные контакты и уже добавленные")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if hasEventLocation {
                    Toggle("Только локация мероприятия", isOn: $matchEventLocationOnly)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.25))

            Divider()

            if candidates.isEmpty {
                ContentUnavailableView(
                    "Подходящих кандидатов не найдено",
                    systemImage: "person.crop.circle.badge.questionmark",
                    description: Text(hasEventLocation && matchEventLocationOnly ? "Попробуйте снять фильтр по локации мероприятия." : "Все подходящие контакты уже добавлены.")
                )
            } else {
                List(candidates) { contact in
                    let contactId = contact.id
                    HStack {
                            Button {
                                store.selectContact(contactId)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(contact.displayName)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    HStack(spacing: 6) {
                                        badgePill(text: contact.relationshipLevel.localizedTitle, color: relationshipColor(contact.relationshipLevel))
                                        badgePill(text: contact.stage.localizedTitle, color: stageColor(contact.stage))
                                        if let loc = formattedLocation(country: contact.countryCode, city: contact.city) {
                                            Text(loc)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            Button("+ Добавить") {
                                store.addParticipant(contactId: contactId, to: eventId, status: .candidate)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                    .draggable(contactId)
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }
        }
    }

    // MARK: - Merge Suggestions Mode

    private var mergeSuggestionsView: some View {
        Group {
            if store.pendingSuggestions.isEmpty {
                ContentUnavailableView("Потенциальных дублей нет", systemImage: "checkmark.seal")
            } else {
                List(store.pendingSuggestions) { suggestion in
                    let contactA = store.contactListItem(id: suggestion.contactIdA)
                    let contactB = store.contactListItem(id: suggestion.contactIdB)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            badgePill(text: "Совпадение \(suggestion.confidence)%", color: .orange)
                            Text("Причина: \(suggestion.matchReason)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }

                        HStack(alignment: .top, spacing: 12) {
                            suggestionContactCard(title: "Основной", contact: contactA)
                            Image(systemName: "arrow.left")
                                .foregroundStyle(.secondary)
                                .padding(.top, 12)
                            suggestionContactCard(title: "Дубль", contact: contactB)
                        }

                        HStack {
                            Spacer()
                            Button("Не дубль") {
                                store.dismissSuggestion(suggestion)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button("Объединить") {
                                store.mergeSuggestion(suggestion)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .listStyle(.inset)
            }
        }
    }

    private func suggestionContactCard(title: String, contact: ContactListItem?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2.bold())
                .foregroundStyle(.secondary)
            if let contact {
                Button(contact.displayName) {
                    store.selectContact(contact.id)
                }
                .buttonStyle(.link)
                if let loc = formattedLocation(country: contact.countryCode, city: contact.city) {
                    Text(loc).font(.caption2).foregroundStyle(.secondary)
                }
                if let tg = contact.tgUsername {
                    Text("@\(tg)").font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                Text("Контакт удалён").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Formatting Helpers

    private func badgePill(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func formattedLocation(country: String?, city: String?) -> String? {
        let parts = [country, city].compactMap { Normalization.nilIfBlank($0) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func relativeInteractionText(timestamp: Int64?) -> String {
        guard let timestamp else { return "Не касались" }
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        return TableDateFormatters.relative.localizedString(for: date, relativeTo: relativeReferenceDate)
    }

    private func formatDateTime(_ timestamp: Int64) -> String {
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

    private func relationshipColor(_ level: RelationshipLevel) -> Color {
        switch level {
        case .unknown: return .secondary
        case .acquaintance: return .blue
        case .goodContact: return .teal
        case .close: return .green
        }
    }

    private func stageColor(_ stage: ContactStage) -> Color {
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

    private func participantColor(_ status: ParticipantStatus) -> Color {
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

private struct SmartListDraftPayload: Identifiable {
    let id = UUID()
    let sql: String
}

private enum EventDetailTab: CaseIterable {
    case participants
    case smartMatch

    var title: String {
        switch self {
        case .participants: return "Участники"
        case .smartMatch: return "Умный подбор"
        }
    }
}

private struct ContactListFilterRequest: Hashable, Sendable {
    let revision: Int
    let sidebarSelection: SidebarSelection
    let searchText: String
    let locationFilter: FilterSelection<String>
    let relationshipFilter: FilterSelection<RelationshipLevel>
    let stageFilter: FilterSelection<ContactStage>
    let interestFilter: FilterSelection<InterestQuickFilter>
    let hideDoNotDisturb: Bool
    let sortOption: ContactSortOption
    let sortAscending: Bool
    let birthdayContactIDs: Set<Int64>
    let smartListContactIDs: Set<Int64>
}

private enum ContactListFiltering {
    static func filter(
        _ contacts: [ContactListItem],
        request: ContactListFilterRequest
    ) -> [ContactListItem]? {
        let queryTokens = SearchNormalizer.queryTokens(from: request.searchText)
        if request.sidebarSelection == .allContacts,
           queryTokens.isEmpty,
           request.locationFilter == .all,
           request.relationshipFilter == .all,
           request.stageFilter == .all,
           request.interestFilter == .all,
           !request.hideDoNotDisturb {
            return CRMStore.sortedContacts(
                contacts,
                option: request.sortOption,
                ascending: request.sortAscending
            )
        }

        let staleCutoff = Int64(Date().timeIntervalSince1970) - 30 * 86_400
        var result: [ContactListItem] = []
        result.reserveCapacity(contacts.count)

        for (index, contact) in contacts.enumerated() {
            if index.isMultiple(of: 128), Task.isCancelled {
                return nil
            }

            switch request.sidebarSelection {
            case .upcomingBirthdays where !request.birthdayContactIDs.contains(contact.id):
                continue
            case .warmProduct where contact.interestProduct != .yes:
                continue
            case .warmBusiness where contact.interestBusiness != .yes:
                continue
            case .clients where contact.stage != .client:
                continue
            case .partners where contact.stage != .partner:
                continue
            case .stale30Days:
                if let lastInteractionAt = contact.lastInteractionAt, lastInteractionAt >= staleCutoff {
                    continue
                }
            case .smartList where !request.smartListContactIDs.contains(contact.id):
                continue
            default:
                break
            }

            if !queryTokens.allSatisfy({ contact.searchBlob.contains($0) }) {
                continue
            }

            let location = Self.formattedLocation(country: contact.countryCode, city: contact.city)
            let locationValue = location.map(FilterValue.value) ?? .blank
            if !Self.includes(request.locationFilter, value: locationValue) {
                continue
            }

            if !Self.includes(request.relationshipFilter, value: .value(contact.relationshipLevel)) {
                continue
            }
            if !Self.includes(request.stageFilter, value: .value(contact.stage)) {
                continue
            }
            if request.hideDoNotDisturb && contact.doNotDisturb {
                continue
            }

            if !Self.includesInterest(request.interestFilter, contact: contact) {
                continue
            }

            result.append(contact)
        }
        return CRMStore.sortedContacts(
            result,
            option: request.sortOption,
            ascending: request.sortAscending
        )
    }

    private static func includes<Value: Hashable & Sendable>(
        _ selection: FilterSelection<Value>,
        value: FilterValue<Value>
    ) -> Bool {
        switch selection {
        case .all: return true
        case .subset(let values): return values.contains(value)
        }
    }

    private static func includesInterest(
        _ selection: FilterSelection<InterestQuickFilter>,
        contact: ContactListItem
    ) -> Bool {
        switch selection {
        case .all:
            return true
        case .subset(let selected):
            if selected.contains(.blank),
               contact.interestProduct == .none && contact.interestBusiness == .none {
                return true
            }
            return selected.contains { value in
                guard case .value(let filter) = value else { return false }
                switch filter {
                case .all: return true
                case .productYes: return contact.interestProduct == .yes
                case .businessYes: return contact.interestBusiness == .yes
                case .eitherYes:
                    return contact.interestProduct == .yes || contact.interestBusiness == .yes
                }
            }
        }
    }

    private static func formattedLocation(country: String?, city: String?) -> String? {
        let parts = [country, city].compactMap { Normalization.nilIfBlank($0) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

private struct ContactFilterOptionsCache {
    var revision: Int?
    var locationOptions: [FilterOption<String>] = [FilterOption(value: .blank, title: "(Пусто)", count: 0)]
    var knownLocationValues: Set<String> = []
    var relationshipOptions: [FilterOption<RelationshipLevel>] =
        [FilterOption(value: .blank, title: "(Пусто)", count: 0)] +
        RelationshipLevel.allCases.map { FilterOption(value: .value($0), title: $0.localizedTitle, count: 0) }
    var stageOptions: [FilterOption<ContactStage>] =
        [FilterOption(value: .blank, title: "(Пусто)", count: 0)] +
        ContactStage.allCases.map { FilterOption(value: .value($0), title: $0.localizedTitle, count: 0) }
    var interestOptions: [FilterOption<InterestQuickFilter>] =
        [FilterOption(value: .blank, title: "(Пусто)", count: 0)] +
        InterestQuickFilter.allCases.filter { $0 != .all }.map { FilterOption(value: .value($0), title: $0.title, count: 0) }
}

private enum ContactFilterKind: Int, CaseIterable, Hashable {
    case location
    case relationship
    case stage
    case interest
    case doNotDisturb
}

enum FilterValue<Value: Hashable & Sendable>: Hashable, Sendable {
    case blank
    case value(Value)
}

enum FilterSelection<Value: Hashable & Sendable>: Hashable, Sendable {
    case all
    case subset(Set<FilterValue<Value>>)
}

private struct FilterOption<Value: Hashable & Sendable>: Identifiable {
    let value: FilterValue<Value>
    let title: String
    let count: Int

    var id: FilterValue<Value> { value }
}

private struct QuickFilterChip<Value: Hashable & Sendable>: View {
    let title: String
    let label: String
    @Binding var selection: FilterSelection<Value>
    let options: [FilterOption<Value>]
    let isActive: Bool
    @Binding var isPopoverPresented: Bool

    var body: some View {
        Button {
            isPopoverPresented = true
        } label: {
            HStack(spacing: 5) {
                Text(label)
                    .font(.caption.weight(isActive ? .semibold : .regular))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(isActive ? Color.accentColor : Color.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                isActive ? Color.accentColor.opacity(0.12) : Color.clear,
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .stroke(
                        isActive ? Color.accentColor : Color.secondary.opacity(0.25),
                        lineWidth: 1
                    )
            }
        }
        .buttonStyle(.plain)
        .popover(isPresented: $isPopoverPresented) {
            QuickFilterPopover(
                title: title,
                selection: $selection,
                options: options
            )
        }
    }
}

private struct QuickFilterPopover<Value: Hashable & Sendable>: View {
    let title: String
    @Binding var selection: FilterSelection<Value>
    let options: [FilterOption<Value>]

    @State private var searchText = ""
    @State private var showSelectedOnly = false
    @FocusState private var searchIsFocused: Bool

    private var selectedValues: Set<FilterValue<Value>> {
        switch selection {
        case .all: return Set(options.map(\.value))
        case .subset(let values): return values
        }
    }

    private var visibleOptions: [FilterOption<Value>] {
        options.filter { option in
            let matchesSearch = searchText.isEmpty ||
                option.title.localizedCaseInsensitiveContains(searchText)
            let matchesSelection = !showSelectedOnly || selectedValues.contains(option.value)
            return matchesSearch && matchesSelection
        }
    }

    var body: some View {
        VStack(spacing: 9) {
            Text("Фильтр «\(title)»")
                .font(.headline)

            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Поиск", text: $searchText)
                    .textFieldStyle(.plain)
                    .focused($searchIsFocused)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .stroke(searchIsFocused ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: 2)
            }

            HStack {
                Button(selectionIsAll ? "Снять все" : "Выбрать все") {
                    if selectionIsAll {
                        selection = .subset([])
                    } else {
                        selection = .all
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)

                Spacer()

                Button("Только выбранные") {
                    showSelectedOnly.toggle()
                }
                .buttonStyle(.plain)
                .foregroundStyle(showSelectedOnly ? Color.accentColor : Color.secondary)
            }
            .font(.callout)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(visibleOptions) { option in
                        Button {
                            toggle(option.value)
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: selectedValues.contains(option.value) ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 18))
                                    .foregroundStyle(selectedValues.contains(option.value) ? Color.accentColor : Color.secondary)
                                    .frame(width: 20)
                                Text(option.title)
                                    .lineLimit(1)
                                Spacer(minLength: 12)
                                Text(option.count.formatted())
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)

                        if option.id != visibleOptions.last?.id {
                            Divider()
                        }
                    }
                }
            }
            .frame(maxHeight: 340)
        }
        .padding(14)
        .frame(width: 330)
    }

    private var selectionIsAll: Bool {
        if case .all = selection { return true }
        return false
    }

    private func toggle(_ value: FilterValue<Value>) {
        var values = selectedValues
        if !values.insert(value).inserted {
            values.remove(value)
        }
        let allValues = Set(options.map(\.value))
        selection = values == allValues ? .all : .subset(values)
    }
}
