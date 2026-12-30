import AppKit
import SwiftUI

/// Root three-column macOS CRM workspace.
struct MainSplitView: View {
    @Bindable var store: CRMStore
    @Bindable var coralSyncService: CoralOrdersSyncService
    let backupService: DatabaseBackupService
    let taskManager: BackgroundTaskManager
    let isDevMode: Bool
    let disableBackgroundTasks: Bool

    @State private var globalSearchState = GlobalSearchState()
    @State private var isShowingNewContact = false
    @State private var isShowingNewEvent = false
    @State private var isShowingNewSmartList = false
    @State private var editingSmartList: SmartList?
    @State private var editingEvent: Event?
    @State private var isPastEventsExpanded = false
    @State private var targetedEventId: Int64?
    @State private var dropBannerText: String?
    @State private var eventDateRefresh = Date()
    @State private var escMonitor: Any?
    @State private var escMonitorHostWindow: NSWindow?

    init(
        store: CRMStore,
        coralSyncService: CoralOrdersSyncService,
        backupService: DatabaseBackupService,
        taskManager: BackgroundTaskManager,
        isDevMode: Bool = false,
        disableBackgroundTasks: Bool = false
    ) {
        self.store = store
        self.coralSyncService = coralSyncService
        self.backupService = backupService
        self.taskManager = taskManager
        self.isDevMode = isDevMode
        self.disableBackgroundTasks = disableBackgroundTasks
    }

    var body: some View {
        let _ = eventDateRefresh
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 240, ideal: 265, max: 320)
        } content: {
            ContactsTableView(
                store: store,
                inspectorStore: store.inspectorStore,
                onRequestNewContact: {
                    isShowingNewContact = true
                },
                onRequestEditSmartList: { smartList in
                    editingSmartList = smartList
                }
            )
            .navigationSplitViewColumnWidth(min: 340, ideal: 430)
        } detail: {
            ContactInspectorView(store: store, inspectorStore: store.inspectorStore)
                .navigationSplitViewColumnWidth(min: 360, ideal: 440)
        }
        .navigationTitle(isDevMode ? "AssKick [DEV]" : "AssKick")
        .sheet(isPresented: $isShowingNewContact) {
            NewContactSheet(store: store) { contactId in
                store.selectContact(contactId)
            }
        }
        .sheet(isPresented: $isShowingNewEvent) {
            NewEventSheet(store: store)
        }
        .sheet(isPresented: $isShowingNewSmartList) {
            SmartListEditorSheet(store: store)
        }
        .sheet(item: $editingSmartList) { smartList in
            SmartListEditorSheet(store: store, editingList: smartList)
        }
        .sheet(item: $editingEvent) { event in
            NewEventSheet(store: store, editingEvent: event)
        }
        .task {
            guard !disableBackgroundTasks else { return }
            taskManager.startScheduler {
                BackgroundTaskManager.makeMaintenanceCycle(
                    backupService: backupService,
                    coralSyncService: coralSyncService
                )
            }
        }
        .task {
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(60))
                } catch {
                    return
                }
                eventDateRefresh = Date()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    store.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(!store.canGoBack)
                .help("Назад")
                .accessibilityLabel("Назад")

                Button {
                    store.goForward()
                } label: {
                    Image(systemName: "chevron.right")
                }
                .disabled(!store.canGoForward)
                .help("Вперёд")
                .accessibilityLabel("Вперёд")
            }

            if #available(macOS 26.0, *) {
                ToolbarItem(placement: .primaryAction) {
                    GlobalSearchField(store: store, searchState: globalSearchState)
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .primaryAction) {
                    GlobalSearchField(store: store, searchState: globalSearchState)
                }
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    isShowingNewContact = true
                } label: {
                    Label("Новый контакт", systemImage: "person.badge.plus")
                }

                Button {
                    Task {
                        await coralSyncService.synchronize(force: true)
                    }
                } label: {
                    if coralSyncService.isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                }
                .disabled(coralSyncService.isSyncing)
                .help(coralSyncService.toolbarHelp)
                .accessibilityLabel("Обновить закупки из Coral Club")

                Menu {
                    Button("Создать мероприятие...") {
                        isShowingNewEvent = true
                    }
                    Divider()
                    Button("Загрузить демо-данные") {
                        store.loadDemoData()
                    }
                } label: {
                    Label("Действия", systemImage: "ellipsis.circle")
                }
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let dropBannerText {
                Text(dropBannerText)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(radius: 4)
                    .padding(16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background {
            WindowFrameReader { _, frame in
                if globalSearchState.rootWindowFrame != frame {
                    globalSearchState.rootWindowFrame = frame
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if globalSearchState.isDropdownPresented &&
                !globalSearchState.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                GlobalSearchResultsPanel(searchState: globalSearchState) { result in
                    store.openContactPreservingListAnchor(result.id, openedFromSearch: true)
                    globalSearchState.clearSearch()
                    globalSearchState.resignSearchFocus()
                    store.isGlobalSearchPresented = false
                }

                .frame(width: GlobalSearchState.resultsWidth)
                .offset(
                    x: -globalSearchState.resultsTrailingInset,
                    y: globalSearchState.resultsTopInset
                )
                .zIndex(100)
            }
        }
        .onAppear {
            installEscMonitor()
        }
        .onDisappear {
            removeEscMonitor()
        }
        .alert("Ошибка", isPresented: Binding(
            get: { store.lastErrorMessage != nil },
            set: { if !$0 { store.lastErrorMessage = nil } }
        )) {
            Button("ОК", role: .cancel) {
                store.lastErrorMessage = nil
            }
        } message: {
            Text(store.lastErrorMessage ?? "")
        }
    }

    private func installEscMonitor() {
        guard escMonitor == nil else { return }
        let hostWindow = NSApp.keyWindow
            ?? NSApp.windows.first(where: \.isMainWindow)
            ?? NSApp.windows.first
        escMonitorHostWindow = hostWindow

        escMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard
                event.keyCode == 53,
                event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                let hostWindow,
                event.window === hostWindow,
                store.isViewingSearchResult,
                !store.isGlobalSearchPresented,
                hostWindow.attachedSheet == nil,
                hostWindow.childWindows?.isEmpty != false
            else {
                return event
            }

            if let textView = hostWindow.firstResponder as? NSTextView,
               textView.isEditable {
                return event
            }
            if hostWindow.firstResponder is NSTextField {
                return event
            }

            store.goBack()
            return nil
        }
    }

    private func removeEscMonitor() {
        if let escMonitor {
            NSEvent.removeMonitor(escMonitor)
        }
        escMonitor = nil
        escMonitorHostWindow = nil
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            rhythmHeader

            List(selection: $store.sidebarSelection) {
                Section("Фокус") {
                    sidebarRow(
                        title: "Задачи на сегодня",
                        systemImage: "checklist",
                        badge: store.activeTodayOrOverdueRemindersCount,
                        badgeColor: .orange
                    )
                    .tag(SidebarSelection.todayTasks)

                    sidebarRow(
                        title: "Ближайшие дни рождения",
                        systemImage: "birthday.cake",
                        badge: store.upcomingBirthdays.count,
                        badgeColor: .pink
                    )
                    .tag(SidebarSelection.upcomingBirthdays)

                    if !store.pendingSuggestions.isEmpty {
                        sidebarRow(
                            title: "Потенциальные дубли",
                            systemImage: "person.2.badge.gearshape",
                            badge: store.pendingSuggestions.count,
                            badgeColor: .yellow
                        )
                        .tag(SidebarSelection.mergeSuggestions)
                    }
                }

                Section {
                    let activeEvents = store.events
                        .filter { !$0.isPast }
                        .sorted { ($0.startsAt ?? Int64.max) < ($1.startsAt ?? Int64.max) }
                    if activeEvents.isEmpty {
                        Text("Нет активных мероприятий")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(activeEvents) { event in
                            if let eventId = event.id {
                                eventRow(event: event, eventId: eventId)
                                    .tag(SidebarSelection.event(eventId))
                                    .contextMenu {
                                        Button("Изменить параметры и дату…") {
                                            editingEvent = event
                                        }
                                    }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Активные мероприятия")
                        Spacer()
                        Button {
                            isShowingNewEvent = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.caption.bold())
                        }
                        .buttonStyle(.plain)
                        .help("Создать мероприятие")
                    }
                }

                if store.events.contains(where: \.isPast) {
                    DisclosureGroup(isExpanded: $isPastEventsExpanded) {
                        ForEach(store.events
                            .filter(\.isPast)
                            .sorted { ($0.startsAt ?? Int64.min) > ($1.startsAt ?? Int64.min) }) { event in
                            if let eventId = event.id {
                                eventRow(event: event, eventId: eventId)
                                    .tag(SidebarSelection.event(eventId))
                                    .contextMenu {
                                        Button("Изменить параметры и дату…") {
                                            editingEvent = event
                                        }
                                    }
                            }
                        }
                    } label: {
                        HStack {
                            Text("Прошедшие мероприятия")
                            Spacer()
                            Text("\(store.events.filter(\.isPast).count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    sidebarRow(
                        title: "Все контакты",
                        systemImage: "person.3",
                        badge: store.allContacts.count,
                        badgeColor: .secondary
                    )
                    .tag(SidebarSelection.allContacts)

                    ForEach(store.smartLists) { smartList in
                        if let listId = smartList.id {
                            smartListRow(smartList: smartList, listId: listId)
                                .tag(SidebarSelection.smartList(listId))
                                .contextMenu {
                                    Button("Редактировать") {
                                        editingSmartList = smartList
                                    }
                                    Divider()
                                    Button("Удалить", role: .destructive) {
                                        store.deleteSmartList(smartList)
                                    }
                                }
                        }
                    }
                } header: {
                    HStack {
                        Text("База контактов")
                        Spacer()
                        Button {
                            isShowingNewSmartList = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.caption.bold())
                        }
                        .buttonStyle(.plain)
                        .help("Создать умный список")
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()

            VStack(spacing: 8) {
                Button {
                    isShowingNewContact = true
                } label: {
                    Label("+ Новый контакт", systemImage: "person.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)

                Button {
                    store.loadDemoData()
                } label: {
                    Label("Загрузить демо-данные", systemImage: "sparkles")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(12)
        }
    }

    private var rhythmHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Касаний сегодня:")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(store.touchesTodayCount) / 100")
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(store.touchesTodayCount >= 100 ? .green : .primary)
            }

            ProgressView(value: Double(min(store.touchesTodayCount, 100)), total: 100.0)
                .tint(store.touchesTodayCount >= 100 ? .green : .accentColor)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
    }

    private func sidebarRow(
        title: String,
        systemImage: String,
        badge: Int,
        badgeColor: Color,
        alwaysShowBadge: Bool = false
    ) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer()
            if alwaysShowBadge || badge > 0 {
                Text("\(badge)")
                    .font(.caption2.bold().monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(badgeColor.opacity(0.2))
                    .foregroundStyle(badgeColor == .secondary ? Color.secondary : badgeColor)
                    .clipShape(Capsule())
            }
        }
    }

    private func smartListRow(smartList: SmartList, listId: Int64) -> some View {
        HStack {
            Label(smartList.title, systemImage: smartList.icon)
                .lineLimit(1)
            Spacer()
            if let errorText = store.smartListErrorsById[listId] {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help(errorText)
            } else {
                let count = store.smartListContactIDsById[listId]?.count ?? 0
                Text("\(count)")
                    .font(.caption2.bold().monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.2))
                    .foregroundStyle(Color.secondary)
                    .clipShape(Capsule())
            }
        }
    }

    private func eventRow(event: Event, eventId: Int64) -> some View {
        let count = store.participantsByEventId[eventId]?.count ?? 0
        let icon = event.eventType == .marathon ? "flag.checkered" : "calendar.badge.clock"

        return HStack {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(event.title)
                        .lineLimit(1)
                    if event.format == .offline, let city = Normalization.nilIfBlank(event.city) {
                        Text("Оффлайн · \(city)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(event.format.localizedTitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            } icon: {
                Image(systemName: icon)
            }

            Spacer()

            if count > 0 {
                Text("\(count)")
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15))
                    .clipShape(Capsule())
            }
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(targetedEventId == eventId ? Color.accentColor.opacity(0.22) : Color.clear)
        )
        .dropDestination(for: String.self) { droppedPayloads, _ in
            let contactIds = Array(Set(droppedPayloads.compactMap(contactID(from:))))
            guard !contactIds.isEmpty else { return false }
            for contactId in contactIds {
                store.addParticipant(contactId: contactId, to: eventId, status: .candidate)
            }
            if let firstId = contactIds.first, let contact = store.contactListItem(id: firstId) {
                showDropBanner("\(contact.displayName) добавлен(а) в «\(event.title)»")
            }
            return true
        } isTargeted: { isTargeted in
            targetedEventId = isTargeted ? eventId : (targetedEventId == eventId ? nil : targetedEventId)
        }
    }

    private func contactID(from payload: String) -> Int64? {
        let prefix = "asskick-contact:"
        guard payload.hasPrefix(prefix),
              let contactId = Int64(payload.dropFirst(prefix.count)),
              contactId > 0 else {
            return nil
        }
        return contactId
    }

    private func showDropBanner(_ text: String) {
        withAnimation {
            dropBannerText = text
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            withAnimation {
                if dropBannerText == text {
                    dropBannerText = nil
                }
            }
        }
    }
}
