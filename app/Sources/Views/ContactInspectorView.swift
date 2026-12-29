import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Right-hand detail inspector for editing the selected contact, tasks, and timeline.
struct ContactInspectorView: View {
    @Bindable var store: CRMStore
    @Bindable var inspectorStore: InspectorStore

    var body: some View {
        if let contactId = inspectorStore.selectedContactId,
           let contact = inspectorStore.contact,
           contact.id == contactId {
            ContactDetailEditor(
                store: store,
                inspectorStore: inspectorStore,
                contact: contact,
                contactId: contactId
            )
        } else if inspectorStore.selectedContactId != nil {
            ProgressView("Загрузка досье...")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView(
                "Выберите контакт",
                systemImage: "person.text.rectangle",
                description: Text("Нажмите на контакт в списке, чтобы открыть досье, задачи и ленту касаний.")
            )
        }
    }
}

private struct ContactDetailEditor: View {
    @Bindable var store: CRMStore
    @Bindable var inspectorStore: InspectorStore
    let contact: Contact
    let contactId: Int64

    @State private var fullName: String
    @State private var ccClubId: String
    @State private var countryCode: String
    @State private var city: String
    @State private var birthDay: Int?
    @State private var birthMonth: Int?
    @State private var birthYearText: String
    @State private var relationshipLevel: RelationshipLevel
    @State private var stage: ContactStage
    @State private var interestProduct: InterestStatus
    @State private var interestBusiness: InterestStatus
    @State private var doNotDisturb: Bool
    @State private var referredByContactId: Int64?
    @State private var dossierSummary: String

    @State private var newReminderTitle: String = ""
    @State private var newReminderDueAt: Date = Date().addingTimeInterval(3600)

    @State private var timelineFilter: TimelineFilter = .all
    @State private var quickEntryText: String = ""

    @State private var dossierSaveTask: Task<Void, Never>?
    @State private var dossierEditorHeight: CGFloat = 76
    @State private var referrerSearchText: String = ""
    @State private var isReferrerSearchPresented: Bool = false
    @State private var isDetailsExpanded: Bool = true
    private enum ChannelPopoverAnchor {
        case header
        case details
    }

    @State private var activeChannelPopover: ChannelPopoverAnchor?
    @State private var channelInput = ""
    @State private var channelError: String?
    @State private var editingChannelID: Int64?
    @State private var editingChannelTypeCode: String?

    @State private var didCopyFullName = false
    @State private var copyFeedbackTask: Task<Void, Never>?
    @State private var copyKeyMonitor: Any?

    @FocusState private var isFullNameFocused: Bool
    @FocusState private var isChannelInputFocused: Bool

    init(store: CRMStore, inspectorStore: InspectorStore, contact: Contact, contactId: Int64) {
        self.store = store
        self.inspectorStore = inspectorStore
        self.contact = contact
        self.contactId = contactId

        _fullName = State(initialValue: contact.fullName)
        _ccClubId = State(initialValue: contact.ccClubId ?? "")
        _countryCode = State(initialValue: contact.countryCode ?? "")
        _city = State(initialValue: contact.city ?? "")
        _birthDay = State(initialValue: contact.birthDay)
        _birthMonth = State(initialValue: contact.birthMonth)
        _birthYearText = State(initialValue: contact.birthYear.map(String.init) ?? "")
        _relationshipLevel = State(initialValue: contact.relationshipLevel)
        _stage = State(initialValue: contact.stage)
        _interestProduct = State(initialValue: contact.interestProduct)
        _interestBusiness = State(initialValue: contact.interestBusiness)
        _doNotDisturb = State(initialValue: contact.doNotDisturb)
        _referredByContactId = State(initialValue: contact.referredByContactId)
        _dossierSummary = State(initialValue: contact.dossierSummary ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            headerSection
            statusesSection
            Divider()
            HStack(alignment: .top, spacing: 0) {
                leftColumn
                    .frame(width: 330)
                Divider()
                rightColumn
            }
        }
        .onChange(of: contact) { _, newContact in
            applyContact(newContact, preservingName: isFullNameFocused)
        }
        .onAppear {
            applyContact(contact)
            inspectorStore.hasUnsavedContactChanges = false
            installCopyKeyMonitor()
        }
        .onChange(of: contactId) { _, _ in
            copyFeedbackTask?.cancel()
            didCopyFullName = false
        }
        .onDisappear {
            dossierSaveTask?.cancel()
            copyFeedbackTask?.cancel()
            if let copyKeyMonitor {
                NSEvent.removeMonitor(copyKeyMonitor)
                self.copyKeyMonitor = nil
            }
        }
        .confirmationDialog(
            "Есть несохранённые изменения",
            isPresented: Binding(
                get: { inspectorStore.isContactSelectionPending },
                set: { if !$0 { store.cancelPendingContactSelection() } }
            ),
            titleVisibility: .visible
        ) {
            Button("Сохранить") {
                dossierSaveTask?.cancel()
                store.completePendingContactSelection(saveChanges: true, contact: editedContact)
            }
            Button("Не сохранять", role: .destructive) {
                dossierSaveTask?.cancel()
                store.completePendingContactSelection()
            }
            Button("Остаться", role: .cancel) {
                store.cancelPendingContactSelection()
            }
        } message: {
            Text("Сохранить изменения в карточке перед переходом?")
        }
    }

    // MARK: - Header Section

 private var headerSection: some View {
        let channels = inspectorStore.channels
        let channelTypes = store.channelRegistry
        let existingTypeCodes = Set(channels.map(\.typeCode))
        let derivedChannels = channels
            .first(where: { $0.typeCode == "phone" })
            .map { channelTypes.strategy(for: "phone").derivedChips(from: $0, existingTypeCodes: existingTypeCodes) }
            ?? []

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 6) {
                        Text(fullName.isEmpty ? "Имя контакта" : fullName)
                            .font(.title2.bold())
                            .lineLimit(1)
                            .padding(.trailing, 4)
                            .hidden()
                            .overlay(alignment: .leading) {
                                TextField("Имя контакта", text: $fullName)
                                    .font(.title2.bold())
                                    .textFieldStyle(.plain)
                                    .focused($isFullNameFocused)
                                    .onSubmit { persistContactChanges() }
                            }

                        Button {
                            copyFullName()
                        } label: {
                            Image(systemName: didCopyFullName ? "checkmark" : "doc.on.doc")
                                .font(.callout)
                                .foregroundStyle(didCopyFullName ? Color.green : Color.secondary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(didCopyFullName ? "Скопировано" : "Скопировать имя")
                        .accessibilityLabel("Скопировать имя контакта")
                        .disabled(trimmedFullName.isEmpty)
                    }



                    FlowLayout(spacing: 6) {
                        if let location = locationSummary {
                            summaryChip(location, systemImage: "mappin.and.ellipse")
                        }

                        ForEach(channels) { channel in channelChip(channel) }
                        ForEach(derivedChannels) { channel in derivedChannelChip(channel) }

                        Button {
                            resetChannelPopoverDraft()
                            activeChannelPopover = .header
                        } label: {
                            Image(systemName: "plus")
                                .font(.caption2.weight(.semibold))
                                .frame(width: 20, height: 20)
                                .background(Color.accentColor.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Добавить способ связи")
                        .popover(isPresented: channelPopoverBinding(for: .header), arrowEdge: .bottom) {
                            channelPopover
                        }
                    }
                }

                Spacer(minLength: 8)

                Button("Сохранить") {
                    persistContactChanges()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func channelChip(_ channel: ContactChannel) -> some View {
        if let meta = store.channelRegistry.meta(for: channel.typeCode) {
            let strategy = store.channelRegistry.strategy(for: channel.typeCode)
            let url = strategy.openURL(for: channel, meta: meta)
            let fallbackURL = strategy.fallbackOpenURL(for: channel, meta: meta)
            Group {
                if let url {
                    Button {
                        openChannelURL(primary: url, fallback: fallbackURL)
                    } label: {
                        channelLabel(icon: meta.icon, title: strategy.displayTitle(for: channel, meta: meta), isPrimary: channel.isPrimary)
                    }
                    .buttonStyle(.plain)
                    .help(url.absoluteString)
                } else {
                    channelLabel(icon: meta.icon, title: strategy.displayTitle(for: channel, meta: meta), isPrimary: channel.isPrimary)
                        .help(strategy.copyValue(for: channel, meta: meta))
                }
            }
            .contextMenu {
                ForEach(strategy.commands(for: channel, meta: meta)) { command in
                    if command.id != "open" || url != nil {
                        Button(role: command.isDestructive ? .destructive : nil) {
                            perform(command.id, for: channel, strategy: strategy, meta: meta)
                        } label: {
                            Label(command.title, systemImage: command.symbolName)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func channelDetailRow(_ channel: ContactChannel) -> some View {
        if let meta = store.channelRegistry.meta(for: channel.typeCode) {
            let strategy = store.channelRegistry.strategy(for: channel.typeCode)
            let url = strategy.openURL(for: channel, meta: meta)
            let fallbackURL = strategy.fallbackOpenURL(for: channel, meta: meta)
            let valueText = channelDetailValue(for: channel, strategy: strategy, meta: meta)
            HStack(spacing: 6) {
                if let url {
                    Button {
                        openChannelURL(primary: url, fallback: fallbackURL)
                    } label: {
                        channelLabel(icon: meta.icon, title: valueText, isPrimary: channel.isPrimary)
                    }
                    .buttonStyle(.plain)
                    .help(url.absoluteString)
                } else {
                    channelLabel(icon: meta.icon, title: valueText, isPrimary: channel.isPrimary)
                        .help(strategy.copyValue(for: channel, meta: meta))
                }
                Text(meta.title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .contextMenu {
                ForEach(strategy.commands(for: channel, meta: meta)) { command in
                    if command.id != "open" || url != nil {
                        Button(role: command.isDestructive ? .destructive : nil) {
                            perform(command.id, for: channel, strategy: strategy, meta: meta)
                        } label: {
                            Label(command.title, systemImage: command.symbolName)
                        }
                    }
                }
            }
        }
    }

    private func channelDetailValue(
        for channel: ContactChannel,
        strategy: any ContactChannelStrategy,
        meta: ContactChannelType
    ) -> String {
        switch channel.typeCode {
        case "phone", "whatsapp", "viber":
            return ChannelValidation.formattedPhoneLike(channel.value)
        case "telegram", "instagram", "threads", "tiktok", "linkedin":
            return channel.value.hasPrefix("@") ? channel.value : "@\(channel.value)"
        default:
            return strategy.copyValue(for: channel, meta: meta)
        }
    }

    private func channelPopoverBinding(for anchor: ChannelPopoverAnchor) -> Binding<Bool> {
        Binding(
            get: { activeChannelPopover == anchor },
            set: { isPresented in
                if isPresented {
                    activeChannelPopover = anchor
                } else if activeChannelPopover == anchor {
                    activeChannelPopover = nil
                    resetChannelPopoverDraft()
                }
            }
        )
    }

    private func resetChannelPopoverDraft() {
        channelInput = ""
        channelError = nil
        editingChannelID = nil
        editingChannelTypeCode = nil
    }

    @ViewBuilder
    private func derivedChannelChip(_ derived: DerivedChannelChip) -> some View {
        if let meta = store.channelRegistry.meta(for: derived.typeCode) {
            let channel = ContactChannel(contactId: contactId, typeCode: derived.typeCode, value: derived.value)
            let strategy = store.channelRegistry.strategy(for: derived.typeCode)
            if let url = strategy.openURL(for: channel, meta: meta) {
                let fallbackURL = strategy.fallbackOpenURL(for: channel, meta: meta)
                let copyURL = fallbackURL ?? url
                Button {
                    openChannelURL(primary: url, fallback: fallbackURL)
                } label: {
                    channelLabel(icon: meta.icon, title: derived.title)
                }
                .buttonStyle(.plain)
                .help(url.absoluteString)
                .contextMenu {
                    Button("Открыть") { openChannelURL(primary: url, fallback: fallbackURL) }
                    Button("Копировать ссылку") { copyToPasteboard(copyURL.absoluteString) }
                    Divider()
                    Button {
                        store.promoteChannelToPrimary(contactId: contactId, typeCode: derived.typeCode, value: derived.value)
                    } label: {
                        Label("Сделать основным", systemImage: "star")
                    }
                }
            }
        }
    }

    private func channelLabel(icon: String, title: String, isPrimary: Bool = false) -> some View {
        HStack(spacing: 4) {
            if icon.hasPrefix("monogram:") {
                Text(String(icon.dropFirst("monogram:".count)))
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 16, height: 16)
                    .background(Color.accentColor.opacity(0.14), in: Circle())
            } else {
                Image(systemName: icon.isEmpty ? "link" : icon)
                    .font(.caption2)
            }
            Text(title)
                .font(.caption2.weight(.medium))
                .lineLimit(1)
            if isPrimary {
                Image(systemName: "star.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.accentColor.opacity(0.12), in: Capsule())
    }

    private var channelDetection: ChannelRegistryDetection {
        if let editingChannelTypeCode, let meta = store.channelRegistry.meta(for: editingChannelTypeCode) {
            switch store.channelRegistry.strategy(for: editingChannelTypeCode)
                .parseAndNormalize(channelInput, meta: meta) {
            case .success(let input): return .channel(input)
            case .failure(let error): return .error(error.localizedDescription)
            }
        }
        return store.channelRegistry.evaluate(channelInput)
    }

    private var channelPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Телефон, почта, соцсеть или ссылка…", text: $channelInput)
                .textFieldStyle(.roundedBorder)
                .frame(width: 330)
                .focused($isChannelInputFocused)
                .onAppear { isChannelInputFocused = true }
                .onSubmit(saveDetectedChannel)
            switch channelDetection {
            case .channel(let input):
                let formattedValue = ["phone", "whatsapp", "viber"].contains(input.typeCode)
                    ? "+\(input.value)"
                    : input.value
                Text("\(store.channelRegistry.meta(for: input.typeCode)?.title ?? input.typeCode): \(formattedValue)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let channelError {
                    Text(channelError).font(.caption).foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("Сохранить", action: saveDetectedChannel)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            case .ambiguous(let codes):
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92))], alignment: .leading, spacing: 6) {
                    ForEach(codes, id: \.self) { code in
                        Button(store.channelRegistry.meta(for: code)?.title ?? code) {
                            saveManualChannel(typeCode: code)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            case .error(let message):
                if !channelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(channelError ?? message).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .padding(12)
    }

    private func saveDetectedChannel() {
        guard case .channel(let input) = channelDetection else { return }
        let saved = editingChannelID.map {
            store.updateChannel(id: $0, input: input, contactId: contactId)
        } ?? store.addChannel(input, to: contactId)
        if saved {
            resetChannelPopoverDraft()
            activeChannelPopover = nil
        } else {
            channelError = store.lastErrorMessage ?? "Не удалось сохранить способ связи."
        }
    }

    private func saveManualChannel(typeCode: String) {
        guard let meta = store.channelRegistry.meta(for: typeCode) else { return }
        switch store.channelRegistry.strategy(for: typeCode).parseManualHandle(channelInput, meta: meta) {
        case .success(let input):
            let saved = editingChannelID.map {
                store.updateChannel(id: $0, input: input, contactId: contactId)
            } ?? store.addChannel(input, to: contactId)
            if saved {
                resetChannelPopoverDraft()
                activeChannelPopover = nil
            } else {
                channelError = store.lastErrorMessage ?? "Не удалось сохранить способ связи."
            }
        case .failure(let error):
            channelError = error.localizedDescription
        }
    }

    private func perform(
        _ action: String,
        for channel: ContactChannel,
        strategy: any ContactChannelStrategy,
        meta: ContactChannelType
    ) {
        switch action {
        case "open":
            if let url = strategy.openURL(for: channel, meta: meta) {
                openChannelURL(primary: url, fallback: strategy.fallbackOpenURL(for: channel, meta: meta))
            }
        case "copyValue":
            copyToPasteboard(strategy.copyValue(for: channel, meta: meta))
        case "copyURL":
            if let url = strategy.fallbackOpenURL(for: channel, meta: meta) ?? strategy.openURL(for: channel, meta: meta) {
                copyToPasteboard(url.absoluteString)
            }
        case "edit":
            channelInput = channel.value
            channelError = nil
            editingChannelID = channel.id
            editingChannelTypeCode = channel.typeCode
            activeChannelPopover = .header
        case "setPrimary":
            if let channelId = channel.id {
                store.setPrimaryChannel(channelId: channelId, contactId: channel.contactId)
            }
        case "delete":
            store.deleteChannel(channel)
        default:
            break
        }
    }

    private func openChannelURL(primary: URL, fallback: URL?) {
        if NSWorkspace.shared.urlForApplication(toOpen: primary) != nil {
            NSWorkspace.shared.open(primary)
        } else if let fallback {
            NSWorkspace.shared.open(fallback)
        } else {
            NSWorkspace.shared.open(primary)
        }
    }

    private func copyToPasteboard(_ value: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
    }

    // MARK: - Statuses Section

    private var statusesSection: some View {
        FlowLayout(spacing: 12) {
            relationshipPicker
            stagePicker
            interestPicker(title: "Продукт", selection: $interestProduct)
            interestPicker(title: "Бизнес", selection: $interestBusiness)
            dndToggle
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
    }

    private var leftColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                dossierSection
                Divider()
                remindersSection
                Divider()
                eventsSection
                Divider()
                CoralOrdersSection(
                    contactId: contactId,
                    ccClubId: ccClubId,
                    repository: CoralOrderRepository(databaseManager: store.databaseManager)
                )
                Divider()
                detailsDisclosure
            }
            .padding(12)
        }
    }

    private var rightColumn: some View {
        VStack(spacing: 0) {
            quickInteractionBar
            Divider()
            timelineSection
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var detailsDisclosure: some View {
        DisclosureGroup("Реквизиты и связи", isExpanded: $isDetailsExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    labeledField("Club ID", text: $ccClubId, placeholder: "ID")
                        .frame(maxWidth: .infinity)
                    CountryPickerField(selection: $countryCode)
                        .frame(width: 150)
                }

                CityAutocompleteField(text: $city, countryCode: $countryCode)

                VStack(alignment: .leading, spacing: 4) {
                    Text("День рождения")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        Picker("День", selection: $birthDay) {
                            Text("День —").tag(Int?.none)
                            ForEach(1...31, id: \.self) { day in
                                Text("\(day)").tag(Int?.some(day))
                            }
                        }
                        .labelsHidden()
                        .frame(width: 80)
                        .onChange(of: birthDay) { _, _ in persistContactChanges() }

                        Picker("Месяц", selection: $birthMonth) {
                            Text("Месяц —").tag(Int?.none)
                            ForEach(1...12, id: \.self) { month in
                                Text(monthName(month)).tag(Int?.some(month))
                            }
                        }
                        .labelsHidden()
                        .frame(width: 110)
                        .onChange(of: birthMonth) { _, _ in persistContactChanges() }

                        TextField("Год", text: $birthYearText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 58)
                            .onSubmit { persistContactChanges() }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Способы связи")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            resetChannelPopoverDraft()
                            activeChannelPopover = .details
                        } label: {
                            Image(systemName: "plus")
                        }
                        .buttonStyle(.plain)
                        .help("Добавить способ связи")
                        .popover(isPresented: channelPopoverBinding(for: .details), arrowEdge: .trailing) {
                            channelPopover
                        }
                    }

                    ForEach(inspectorStore.channels) { channel in
                        channelDetailRow(channel)
                    }
                }

                referralsSection
            }
            .padding(.top, 8)
        }
        .font(.callout)
    }

    private var eventsSection: some View {
        let participantsByEventId = Dictionary(
            uniqueKeysWithValues: inspectorStore.eventParticipants.map { ($0.eventId, $0) }
        )
        let availableEvents = store.events.filter { event in
            !event.isPast &&
                !inspectorStore.contactEvents.contains(where: { $0.id == event.id })
        }

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Мероприятия")
                    .font(.headline)
                Spacer()
                Menu {
                    if availableEvents.isEmpty {
                        Button("Нет предстоящих мероприятий") {}
                            .disabled(true)
                    } else {
                        ForEach(availableEvents) { event in
                            Button(event.title) {
                                guard let eventId = event.id else { return }
                                store.addParticipant(contactId: contactId, to: eventId)
                            }
                        }
                    }
                } label: {
                    Label("Добавить", systemImage: "plus")
                        .font(.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            if inspectorStore.contactEvents.isEmpty {
                Text("Контакт пока не участвует в мероприятиях")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(inspectorStore.contactEvents) { event in
                    if let eventId = event.id {
                        let participant = participantsByEventId[eventId]
                        let status = participant.flatMap { ParticipantStatus(rawValue: $0.status) } ?? .candidate

                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(event.title)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(2)
                                HStack(spacing: 5) {
                                    if let startsAt = event.startsAt {
                                        Text(InspectorDateFormatters.eventDate.string(
                                            from: Date(timeIntervalSince1970: TimeInterval(startsAt))
                                        ))
                                    }
                                    Text(event.format.localizedTitle)
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)

                                HStack(spacing: 5) {
                                    Menu {
                                        ForEach(ParticipantStatus.allCases, id: \.self) { newStatus in
                                            Button {
                                                store.updateParticipantStatus(
                                                    eventId: eventId,
                                                    contactId: contactId,
                                                    status: newStatus
                                                )
                                            } label: {
                                                if newStatus == status {
                                                    Label(newStatus.localizedTitle, systemImage: "checkmark")
                                                } else {
                                                    Text(newStatus.localizedTitle)
                                                }
                                            }
                                        }
                                    } label: {
                                        Text(status.localizedTitle)
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(participantColor(status).opacity(0.15), in: Capsule())
                                    }
                                    .menuStyle(.borderlessButton)
                                    .fixedSize()

                                    if event.isPast {
                                        Text("Прошедшее")
                                            .font(.caption2)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.secondary.opacity(0.15), in: Capsule())
                                    }
                                }
                            }
                            Spacer(minLength: 0)
                            Button {
                                store.removeParticipant(eventId: eventId, contactId: contactId)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Удалить из мероприятия")
                        }
                        .padding(8)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        }
    }

    // MARK: - Referrals Section

    private var referralsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Связи рекомендаций")
                .font(.headline)

            HStack {
                Text("От кого пришёл:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    referrerSearchText = ""
                    isReferrerSearchPresented = true
                } label: {
                    HStack {
                        Text(inspectorStore.referredByContact?.fullName ?? "Не указан")
                            .lineLimit(1)
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $isReferrerSearchPresented) {
                    referrerSearchPopover
                }

                if let referrerId = referredByContactId, inspectorStore.referredByContact != nil {
                    Button("Открыть") {
                        store.selectContact(referrerId)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            if !inspectorStore.referredContacts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Кого рекомендовал:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    FlowLayout(spacing: 6) {
                        ForEach(inspectorStore.referredContacts) { child in
                            Button {
                                store.selectContact(child.id)
                            } label: {
                                Label(child.fullName, systemImage: "person.fill")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private var referrerSearchPopover: some View {
        let query = referrerSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matches = store.allContacts
            .filter { $0.id != contactId }
            .filter { query.isEmpty || $0.displayName.lowercased().contains(query) }
            .prefix(20)

        return VStack(alignment: .leading, spacing: 8) {
            TextField("Поиск контакта...", text: $referrerSearchText)
                .textFieldStyle(.roundedBorder)

            Button("Не указан") {
                referredByContactId = nil
                persistContactChanges()
                isReferrerSearchPresented = false
            }
            .buttonStyle(.plain)

            ForEach(matches) { candidate in
                Button(candidate.displayName) {
                    referredByContactId = candidate.id
                    persistContactChanges()
                    isReferrerSearchPresented = false
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .frame(width: 260)
    }

    // MARK: - Dossier Section

    private var dossierSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Досье")
                    .font(.headline)
                Spacer()
                Text("Автосохранение")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            TextEditor(text: $dossierSummary)
                .font(.body)
                .frame(height: dossierEditorHeight)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )
                .onChange(of: dossierSummary) { _, _ in
                    updateDossierEditorHeight()
                    scheduleDossierAutosave()
                }
        }
    }

    // MARK: - Reminders Section

    private var remindersSection: some View {
        let contactReminders = inspectorStore.reminders.filter { !$0.isDone }

        return VStack(alignment: .leading, spacing: 8) {
            Text("Задачи по контакту")
                .font(.headline)

            if contactReminders.isEmpty {
                Text("Нет задач")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(contactReminders) { reminder in
                    HStack(spacing: 8) {
                        Button {
                            store.toggleReminderDone(reminder)
                        } label: {
                            Image(systemName: reminder.isDone ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(reminder.isDone ? .green : .secondary)
                        }
                        .buttonStyle(.plain)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(reminder.title)
                                .font(.callout)
                                .strikethrough(reminder.isDone)
                                .foregroundStyle(reminder.isDone ? .secondary : .primary)
                            Text(formatDateTime(reminder.dueAt))
                                .font(.caption2)
                                .foregroundStyle(!reminder.isDone && reminder.dueAt < Int64(Date().timeIntervalSince1970) ? .red : .secondary)
                        }

                        Spacer()

                        Button("📅 .ics") {
                            store.exportReminderToCalendar(reminder)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        Button {
                            store.deleteReminder(reminder)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(8)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                }
            }

            VStack(spacing: 6) {
                TextField("Новая задача...", text: $newReminderTitle)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    DatePicker("Срок", selection: $newReminderDueAt, displayedComponents: [.date, .hourAndMinute])
                        .labelsHidden()
                    Spacer()
                    Button {
                        store.addReminder(
                            contactId: contactId,
                            title: newReminderTitle,
                            dueAt: newReminderDueAt
                        )
                        newReminderTitle = ""
                        newReminderDueAt = Date().addingTimeInterval(3600)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .help("Добавить задачу")
                    .controlSize(.small)
                    .disabled(newReminderTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    // MARK: - Timeline Section

    private var timelineSection: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 7) {
                if inspectorStore.interactions.isEmpty {
                    Text("Записей в ленте пока нет")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 12)
                } else {
                    ForEach(inspectorStore.interactions) { interaction in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(sourceTitle(interaction.source))
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.14))
                                    .clipShape(Capsule())

                                Text(typeTitle(interaction.type))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)

                                if interaction.isMeaningfulTouch {
                                    Image(systemName: "bolt.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                        .help("Значимое касание")
                                }

                                Spacer()

                                Text(formatDateTime(interaction.happenedAt))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Text(interaction.content)
                                .font(.callout)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var filteredInteractions: [Interaction] {
        switch timelineFilter {
        case .all:
            return inspectorStore.interactions
        case .chats:
            return inspectorStore.interactions.filter {
                $0.type == InteractionType.messageIn.rawValue || $0.type == InteractionType.messageOut.rawValue
            }
        case .notes:
            return inspectorStore.interactions.filter {
                $0.type == InteractionType.note.rawValue
            }
        case .touches:
            return inspectorStore.interactions.filter { $0.isMeaningfulTouch }
        }
    }

    // MARK: - Top Quick Interaction Bar

    private var quickInteractionBar: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $quickEntryText)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .frame(height: quickEntryHeight)
                    .padding(.horizontal, 2)
                    .padding(.vertical, 4)

                if quickEntryText.isEmpty {
                    Text("Текст сообщения, встречи или заметки…")
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .allowsHitTesting(false)
                }
            }
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
            )


            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    quickInteractionButton(.messageOut, systemImage: "arrow.up.right")
                    quickInteractionButton(.messageIn, systemImage: "arrow.down.left")
                    quickInteractionButton(.meeting, systemImage: "person.2")
                    quickInteractionButton(.note, systemImage: "note.text")
                }

                LazyVGrid(
                    columns: [GridItem(.flexible()), GridItem(.flexible())],
                    alignment: .leading,
                    spacing: 6
                ) {
                    quickInteractionButton(.messageOut, systemImage: "arrow.up.right")
                    quickInteractionButton(.messageIn, systemImage: "arrow.down.left")
                    quickInteractionButton(.meeting, systemImage: "person.2")
                    quickInteractionButton(.note, systemImage: "note.text")
                }
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
    }

    @ViewBuilder
    private func quickInteractionButton(_ type: InteractionType, systemImage: String) -> some View {
        let button = Button {
            submitQuickInteraction(type: type)
        } label: {
            Label(type.localizedTitle, systemImage: systemImage)
                .font(.caption)
                .fixedSize(horizontal: true, vertical: false)
        }
        .controlSize(.small)
        .disabled(quickEntryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        if type == .note {
            button
                .buttonStyle(.bordered)
                .tint(.secondary)
        } else {
            button
                .buttonStyle(.borderedProminent)
                .tint(type == .messageIn ? .blue : (type == .meeting ? .purple : .accentColor))
        }
    }

    // MARK: - Actions & Helpers

    private var trimmedFullName: String {
        fullName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var quickEntryHeight: CGFloat {
        let lineCount = max(2, quickEntryText.split(separator: "\n", omittingEmptySubsequences: false).count)
        return min(120, max(48, CGFloat(lineCount) * 18 + 14))
    }

    private func copyFullName() {
        let name = trimmedFullName
        guard !name.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(name, forType: .string)

        didCopyFullName = true
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                didCopyFullName = false
            }
        }
    }

    private func installCopyKeyMonitor() {
        guard copyKeyMonitor == nil else { return }
        copyKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard flags == .command,
                event.keyCode == UInt16(kVK_ANSI_C),
                !trimmedFullName.isEmpty,
                let window = event.window,
                window.isKeyWindow,
                !window.isSheet,
                activeChannelPopover == nil,
                !isReferrerSearchPresented,
                !(window.firstResponder is NSText) else {
                return event
            }
            copyFullName()
            return nil
        }
    }


    private func applyContact(_ contact: Contact, preservingName: Bool = false) {
        if !preservingName {
            fullName = contact.fullName
        }
        ccClubId = contact.ccClubId ?? ""
        countryCode = contact.countryCode ?? ""
        city = contact.city ?? ""
        birthDay = contact.birthDay
        birthMonth = contact.birthMonth
        birthYearText = contact.birthYear.map(String.init) ?? ""
        relationshipLevel = contact.relationshipLevel
        stage = contact.stage
        interestProduct = contact.interestProduct
        interestBusiness = contact.interestBusiness
        doNotDisturb = contact.doNotDisturb
        referredByContactId = contact.referredByContactId
        dossierSummary = contact.dossierSummary ?? ""
        updateDossierEditorHeight()
    }

    private var editedContact: Contact {
        var updated = contact
        let trimmedName = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            updated.fullName = trimmedName
        }
        updated.ccClubId = Normalization.nilIfBlank(ccClubId)
        let normalizedCountry = CountryCatalog.normalize(countryCode)
        let canonicalCity = CityCatalog.canonicalize(
            Normalization.nilIfBlank(city) ?? "",
            countryCode: normalizedCountry
        )
        updated.countryCode = normalizedCountry
        updated.city = Normalization.nilIfBlank(canonicalCity.city)
        updated.birthDay = birthDay
        updated.birthMonth = birthMonth
        updated.birthYear = Int(birthYearText.trimmingCharacters(in: .whitespacesAndNewlines))
        updated.relationshipLevel = relationshipLevel
        updated.stage = stage
        updated.interestProduct = interestProduct
        updated.interestBusiness = interestBusiness
        updated.doNotDisturb = doNotDisturb
        updated.referredByContactId = referredByContactId
        updated.dossierSummary = Normalization.nilIfBlank(dossierSummary)
        return updated
    }

    private func persistContactChanges() {
        if fullName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fullName = contact.fullName
        }
        store.updateContact(editedContact)
    }

    private func scheduleDossierAutosave() {
        dossierSaveTask?.cancel()
        dossierSaveTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                persistContactChanges()
            }
        }
    }

    private func submitQuickInteraction(type: InteractionType) {
        let text = quickEntryText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let saved = store.addInteraction(
            contactId: contactId,
            source: .manual,
            type: type,
            content: text
        )
        if saved {
            quickEntryText = ""
        }
    }


    private var locationSummary: String? {
        let country = countryCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let city = city.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = [country, city].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var relationshipPicker: some View {
        Picker("Отношения", selection: $relationshipLevel) {
            ForEach(RelationshipLevel.allCases, id: \.self) { level in
                Text(level.localizedTitle).tag(level)
            }
        }
        .labelsHidden()
        .fixedSize()
        .help("Отношения")
        .onChange(of: relationshipLevel) { _, _ in persistContactChanges() }
    }

    private var stagePicker: some View {
        Picker("Этап", selection: $stage) {
            ForEach(ContactStage.allCases, id: \.self) { value in
                Text(value.localizedTitle).tag(value)
            }
        }
        .labelsHidden()
        .fixedSize()
        .help("Этап воронки")
        .onChange(of: stage) { _, _ in persistContactChanges() }
    }

    private var dndToggle: some View {
        Toggle("Не трогать", isOn: $doNotDisturb)
            .toggleStyle(.checkbox)
            .fixedSize()
            .foregroundStyle(doNotDisturb ? .red : .primary)
            .onChange(of: doNotDisturb) { _, _ in persistContactChanges() }
    }

    private func summaryChip(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
            .lineLimit(1)
    }

    private func interestPicker(title: String, selection: Binding<InterestStatus>) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .fixedSize()
            Picker(title, selection: selection) {
                ForEach(InterestStatus.allCases, id: \.self) { status in
                    Text(status == .none ? "?" : status.localizedTitle).tag(status)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .onChange(of: selection.wrappedValue) { _, _ in persistContactChanges() }
        }
        .fixedSize()
    }

    private func updateDossierEditorHeight() {
        let lineCount = max(1, dossierSummary.split(separator: "\n", omittingEmptySubsequences: false).count)
        let estimated = CGFloat(lineCount) * 18 + 22
        dossierEditorHeight = min(180, max(76, estimated))
    }

    private func labeledField(_ title: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .onSubmit { persistContactChanges() }
        }
    }

    private func monthName(_ month: Int) -> String {
        let names = [
            "Январь", "Февраль", "Март", "Апрель", "Май", "Июнь",
            "Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"
        ]
        guard month >= 1 && month <= 12 else { return "\(month)" }
        return names[month - 1]
    }

    private func formatDate(_ timestamp: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        return InspectorDateFormatters.date.string(from: date)
    }

    private func formatDateTime(_ timestamp: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestamp))
        return InspectorDateFormatters.dateTime.string(from: date)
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

    private func sourceTitle(_ raw: String) -> String {
        InteractionSource(rawValue: raw)?.localizedTitle ?? raw
    }

    private func typeTitle(_ raw: String) -> String {
        InteractionType(rawValue: raw)?.localizedTitle ?? raw
    }
}

private enum InspectorDateFormatters {
    static let date: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateStyle = .medium
        return formatter
    }()

    static let dateTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter
    }()

    static let eventDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = "dd MMM"
        return formatter
    }()
}

private enum TimelineFilter: CaseIterable {
    case all
    case chats
    case notes
    case touches

    var title: String {
        switch self {
        case .all: return "Все"
        case .chats: return "Чаты"
        case .notes: return "Заметки"
        case .touches: return "Касания"
        }
    }
}

/// Simple wrapping horizontal layout for referral chips.
private struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX + size.width > maxWidth, currentX > 0 {
                currentX = 0
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : currentX, height: currentY + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX + size.width > bounds.maxX, currentX > bounds.minX {
                currentX = bounds.minX
                currentY += lineHeight + spacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: currentX, y: currentY), proposal: .unspecified)
            currentX += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
