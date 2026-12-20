import SwiftUI

/// Central column displaying contacts, today's tasks, event participants/smart-matching, or duplicate reviews.
struct ContactsTableView: View {
    @Bindable var store: CRMStore
    @Bindable var inspectorStore: InspectorStore
    let onRequestNewContact: () -> Void
    var onRequestEditSmartList: ((SmartList) -> Void)? = nil

    @State private var searchText: String = ""
    @State private var filteredContacts: [ContactListItem]?
    @State private var displayedContactCount = 0
    @State private var locationFilter: String = ""
    @State private var relationshipFilter: RelationshipLevel? = nil
    @State private var stageFilter: ContactStage? = nil
    @State private var interestFilter: InterestQuickFilter = .all
    @State private var hideDoNotDisturb: Bool = false
    @State private var saveAsSmartListDraft: SmartListDraftPayload? = nil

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
                    List(filteredContacts.prefix(displayedContactCount), selection: Binding(
                        get: { inspectorStore.selectedContactId },
                        set: { store.selectContact($0) }
                    )) { contact in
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
                            locationFilter: locationFilter,
                            relationshipFilter: relationshipFilter,
                            stageFilter: stageFilter,
                            interestFilter: interestFilter,
                            hideDoNotDisturb: hideDoNotDisturb
                        )
                        saveAsSmartListDraft = SmartListDraftPayload(sql: sql)
                    } label: {
                        Label("Сохранить как список", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("Сброс") {
                        resetFilters()
                    }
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

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Menu {
                        Button("Все локации") { locationFilter = "" }
                        if !availableLocations.isEmpty {
                            Divider()
                            ForEach(availableLocations, id: \.self) { loc in
                                Button(loc) { locationFilter = loc }
                            }
                        }
                    } label: {
                        Label(locationFilter.isEmpty ? "Страна / Город" : locationFilter, systemImage: "mappin.and.ellipse")
                            .font(.caption)
                    }
                    .menuStyle(.borderedButton)
                    .controlSize(.small)

                    Picker("Глубина", selection: $relationshipFilter) {
                        Text("Отношения: Все").tag(RelationshipLevel?.none)
                        ForEach(RelationshipLevel.allCases, id: \.self) { level in
                            Text(level.localizedTitle).tag(RelationshipLevel?.some(level))
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: 155)

                    Picker("Этап", selection: $stageFilter) {
                        Text("Этап: Все").tag(ContactStage?.none)
                        ForEach(ContactStage.allCases, id: \.self) { stage in
                            Text(stage.localizedTitle).tag(ContactStage?.some(stage))
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: 145)

                    Picker("Интерес", selection: $interestFilter) {
                        ForEach(InterestQuickFilter.allCases, id: \.self) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: 150)

                    Toggle("Скрыть сложные контакты", isOn: $hideDoNotDisturb)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))
    }

    private func contactRow(contact: ContactListItem) -> some View {
        let contactId = contact.id
        let isUpcomingBirthday = store.upcomingBirthdayContactIDs.contains(contactId)
        let birthdayEntry = store.upcomingBirthdays.first(where: { $0.contact.id == contactId })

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
            filteredContacts = result
            displayedContactCount = 0
        }

        while displayedContactCount < result.count {
            do {
                try await Task.sleep(nanoseconds: 12_000_000)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            withTransaction(Transaction(animation: nil)) {
                displayedContactCount = min(
                    displayedContactCount + ContactListRendering.batchSize,
                    result.count
                )
            }
        }
    }

    private var availableLocations: [String] {
        let set = Set(store.allContacts.compactMap { formattedLocation(country: $0.countryCode, city: $0.city) })
        return set.sorted()
    }

    private var hasActiveFilters: Bool {
        !searchText.isEmpty ||
        !locationFilter.isEmpty ||
        relationshipFilter != nil ||
        stageFilter != nil ||
        interestFilter != .all ||
        hideDoNotDisturb
    }

    private func resetFilters() {
        searchText = ""
        locationFilter = ""
        relationshipFilter = nil
        stageFilter = nil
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
                Text("Исключены: сложные контакты и уже добавленные")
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
        return TableDateFormatters.relative.localizedString(for: date, relativeTo: Date())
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
        case .thinking: return .purple
        case .client: return .green
        case .partner: return .mint
        case .paused: return .brown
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
    let locationFilter: String
    let relationshipFilter: RelationshipLevel?
    let stageFilter: ContactStage?
    let interestFilter: InterestQuickFilter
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
        let locationQuery = request.locationFilter.lowercased()

        if request.sidebarSelection == .allContacts,
           queryTokens.isEmpty,
           locationQuery.isEmpty,
           request.relationshipFilter == nil,
           request.stageFilter == nil,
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

            if !locationQuery.isEmpty {
                let location = [contact.countryCode, contact.city]
                    .compactMap { Normalization.nilIfBlank($0) }
                    .joined(separator: ", ")
                    .lowercased()
                if !location.contains(locationQuery) {
                    continue
                }
            }

            if let relationshipFilter = request.relationshipFilter,
               contact.relationshipLevel != relationshipFilter {
                continue
            }
            if let stageFilter = request.stageFilter, contact.stage != stageFilter {
                continue
            }
            if request.hideDoNotDisturb && contact.doNotDisturb {
                continue
            }

            switch request.interestFilter {
            case .all:
                break
            case .productYes where contact.interestProduct != .yes:
                continue
            case .businessYes where contact.interestBusiness != .yes:
                continue
            case .eitherYes where contact.interestProduct != .yes && contact.interestBusiness != .yes:
                continue
            default:
                break
            }

            result.append(contact)
        }
        return CRMStore.sortedContacts(
            result,
            option: request.sortOption,
            ascending: request.sortAscending
        )
    }
}

private enum ContactListRendering {
    static let batchSize = 120
}
