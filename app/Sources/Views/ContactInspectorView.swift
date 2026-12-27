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
    @State private var tgUsername: String
    @State private var igHandle: String
    @State private var tiktokHandle: String
    @State private var linkedinHandle: String
    @State private var fbUrl: String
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

    @State private var newPhoneText: String = ""

    @State private var newReminderTitle: String = ""
    @State private var newReminderDueAt: Date = Date().addingTimeInterval(3600)

    @State private var timelineFilter: TimelineFilter = .all
    @State private var quickEntryText: String = ""

    @State private var dossierSaveTask: Task<Void, Never>?
    @State private var dossierEditorHeight: CGFloat = 76
    @State private var referrerSearchText: String = ""
    @State private var isReferrerSearchPresented: Bool = false
    @State private var isDetailsExpanded: Bool = true
    @State private var isSocialLinkPopoverPresented = false
    @State private var socialLinkInput = ""

    @State private var didCopyFullName = false
    @State private var copyFeedbackTask: Task<Void, Never>?
    @State private var copyKeyMonitor: Any?

    @FocusState private var isFullNameFocused: Bool

    init(store: CRMStore, inspectorStore: InspectorStore, contact: Contact, contactId: Int64) {
        self.store = store
        self.inspectorStore = inspectorStore
        self.contact = contact
        self.contactId = contactId

        _fullName = State(initialValue: contact.fullName)
        _tgUsername = State(initialValue: contact.tgUsername ?? "")
        _igHandle = State(initialValue: contact.igHandle ?? "")
        _tiktokHandle = State(initialValue: contact.tiktokHandle ?? "")
        _linkedinHandle = State(initialValue: contact.linkedinHandle ?? "")
        _fbUrl = State(initialValue: contact.fbUrl ?? "")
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
        let phones = inspectorStore.phones
        let firstPhone = phones.first
        let phoneDigits = firstPhone.flatMap { digitsOnly($0.phoneDigits) }
        let normalizedTG = SocialHandleNormalizer.normalize(tgUsername, for: .telegram)
        let waDigits = phoneDigits ?? contact.waJid.flatMap { digitsOnly($0) }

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

                        ForEach(SocialPlatform.allCases) { platform in
                            if let rawHandle = contact.socialHandle(for: platform),
                               let handle = SocialHandleNormalizer.normalize(rawHandle, for: platform),
                               let url = SocialHandleNormalizer.profileURL(for: platform, handle: rawHandle) {
                                SocialContactChip(
                                    platform: platform,
                                    handle: handle,
                                    url: url,
                                    onDelete: { store.setSocialHandle(nil, for: platform, to: contactId) }
                                )
                            } else if platform == .telegram, normalizedTG == nil, let phoneDigits,
                                       let url = URL(string: "https://t.me/+\(phoneDigits)") {
                                ContactChipButton(
                                    title: "Telegram",
                                    systemImage: "paperplane",
                                    helpText: "Открыть Telegram по номеру: https://t.me/+\(phoneDigits)",
                                    copyValue: "https://t.me/+\(phoneDigits)",
                                    url: url
                                )
                            }
                        }

                        if let waDigits,
                           let url = URL(string: "https://wa.me/\(waDigits)") {
                            ContactChipButton(
                                title: "WhatsApp",
                                systemImage: "message",
                                helpText: "Открыть WhatsApp: https://wa.me/\(waDigits)",
                                copyValue: "https://wa.me/\(waDigits)",
                                url: url
                            )
                        }

                        if let phoneDigits,
                           let url = URL(string: "viber://chat/?number=%2B\(phoneDigits)") {
                            ContactChipButton(
                                title: "Viber",
                                systemImage: "message",
                                helpText: "Открыть Viber: viber://chat/?number=%2B\(phoneDigits)",
                                copyValue: "viber://chat/?number=%2B\(phoneDigits)",
                                url: url
                            )
                        }

                        if let firstPhone, let phoneDigits,
                           let url = URL(string: "tel:+\(phoneDigits)") {
                            ContactChipButton(
                                title: firstPhone.phoneE164,
                                systemImage: "phone",
                                helpText: "Позвонить: \(firstPhone.phoneE164)",
                                copyValue: firstPhone.phoneE164,
                                url: url
                            )
                        }

                        Button {
                            socialLinkInput = ""
                            isSocialLinkPopoverPresented = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.caption2.weight(.semibold))
                                .frame(width: 20, height: 20)
                                .background(Color.accentColor.opacity(0.12), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Добавить соцсеть по ссылке")
                        .popover(isPresented: $isSocialLinkPopoverPresented, arrowEdge: .bottom) {
                            socialLinkPopover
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

    private func digitsOnly(_ value: String) -> String? {
        let digits = value.unicodeScalars
            .filter { CharacterSet.decimalDigits.contains($0) }
            .map(String.init)
            .joined()
        return digits.isEmpty ? nil : digits
    }

    private var socialLinkPreview: (platform: SocialPlatform, handle: String)? {
        SocialHandleNormalizer.parseURL(socialLinkInput)
    }

    private var socialLinkPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Вставьте ссылку на профиль", text: $socialLinkInput)
                .textFieldStyle(.roundedBorder)
                .frame(width: 310)
                .onSubmit(saveSocialLink)

            if let preview = socialLinkPreview {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(preview.platform.title): \(SocialHandleNormalizer.displayHandle(for: preview.platform, handle: preview.handle))")
                        .font(.caption)
                    if let current = contact.socialHandle(for: preview.platform),
                       SocialHandleNormalizer.normalize(current, for: preview.platform) != preview.handle {
                        Text("Заменит текущий: \(SocialHandleNormalizer.displayHandle(for: preview.platform, handle: current))")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            } else if !socialLinkInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(SocialHandleNormalizer.isUnsupportedTikTokShareURL(socialLinkInput)
                     ? "Вставь ссылку на профиль (tiktok.com/@имя), а не короткую share-ссылку"
                     : "Не удалось распознать ссылку на профиль социальной сети.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("TikTok, LinkedIn, Facebook, Instagram или Telegram")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Сохранить", action: saveSocialLink)
                    .buttonStyle(.borderedProminent)
                    .disabled(socialLinkPreview == nil)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
    }

    private func saveSocialLink() {
        guard let preview = socialLinkPreview,
              store.setSocialHandle(preview.handle, for: preview.platform, to: contactId) else {
            return
        }
        socialLinkInput = ""
        isSocialLinkPopoverPresented = false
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
                    labeledField("Telegram", text: $tgUsername, placeholder: "@username")
                        .frame(maxWidth: .infinity)
                    labeledField("Instagram", text: $igHandle, placeholder: "@handle")
                        .frame(maxWidth: .infinity)
                }

                HStack(spacing: 8) {
                    labeledField("TikTok", text: $tiktokHandle, placeholder: "@handle или ссылка")
                        .frame(maxWidth: .infinity)
                    labeledField("LinkedIn", text: $linkedinHandle, placeholder: "имя или ссылка")
                        .frame(maxWidth: .infinity)
                }

                labeledField("Facebook", text: $fbUrl, placeholder: "имя или ссылка")
                if let invalidPlatform = invalidSocialField {
                    Text("Проверьте хендл \(invalidPlatform.title): вставьте профильную ссылку или очистите поле.")
                        .font(.caption2)
                        .foregroundStyle(.red)
                }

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
                    Text("Телефоны")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    ForEach(inspectorStore.phones) { phone in
                        HStack(spacing: 6) {
                            Text(phone.phoneE164)
                                .font(.callout.monospaced())
                            Spacer()
                            Button {
                                let pasteboard = NSPasteboard.general
                                pasteboard.clearContents()
                                pasteboard.setString(phone.phoneE164, forType: .string)
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .help("Скопировать")
                            .buttonStyle(.plain)

                            Button {
                                store.deletePhone(phone)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .help("Удалить")
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    }

                    HStack(spacing: 6) {
                        TextField("Добавить телефон", text: $newPhoneText)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { addPhone() }
                        Button {
                            addPhone()
                        } label: {
                            Image(systemName: "plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(Normalization.normalizePhone(newPhoneText) == nil)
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
                !isSocialLinkPopoverPresented,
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
        tgUsername = contact.tgUsername ?? ""
        igHandle = contact.igHandle ?? ""
        tiktokHandle = contact.tiktokHandle ?? ""
        linkedinHandle = contact.linkedinHandle ?? ""
        fbUrl = contact.fbUrl ?? ""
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
        updated.tgUsername = normalizedFormHandle(tgUsername, for: .telegram, current: contact.tgUsername)
        updated.igHandle = normalizedFormHandle(igHandle, for: .instagram, current: contact.igHandle)
        updated.tiktokHandle = normalizedFormHandle(tiktokHandle, for: .tiktok, current: contact.tiktokHandle)
        updated.linkedinHandle = normalizedFormHandle(linkedinHandle, for: .linkedin, current: contact.linkedinHandle)
        updated.fbUrl = normalizedFormHandle(fbUrl, for: .facebook, current: contact.fbUrl)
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

    private var invalidSocialField: SocialPlatform? {
        let fields: [(SocialPlatform, String)] = [
            (.telegram, tgUsername),
            (.instagram, igHandle),
            (.tiktok, tiktokHandle),
            (.linkedin, linkedinHandle),
            (.facebook, fbUrl)
        ]
        return fields.first {
            Normalization.nilIfBlank($0.1) != nil
                && SocialHandleNormalizer.normalize($0.1, for: $0.0) == nil
        }?.0
    }

    private func normalizedFormHandle(
        _ value: String,
        for platform: SocialPlatform,
        current: String?
    ) -> String? {
        guard Normalization.nilIfBlank(value) != nil else { return nil }
        return SocialHandleNormalizer.normalize(value, for: platform) ?? current
    }

    private func persistContactChanges() {
        guard invalidSocialField == nil else { return }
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

    private func addPhone() {
        guard Normalization.normalizePhone(newPhoneText) != nil else { return }
        store.addPhone(newPhoneText, label: "mobile", to: contactId)
        newPhoneText = ""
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


    private func whatsAppDigits(phones: [ContactPhone]) -> String? {
        if let firstPhone = phones.first {
            return firstPhone.phoneDigits
        }
        if let waJid = contact.waJid {
            let digits = waJid.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }.map(String.init).joined()
            return digits.isEmpty ? nil : digits
        }
        return nil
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

private struct ContactChipButton: View {
    let title: String
    let systemImage: String
    let helpText: String
    let copyValue: String
    let url: URL

    @State private var isHovered = false

    var body: some View {
        Button {
            NSWorkspace.shared.open(url)
        } label: {
            Label(title, systemImage: systemImage)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    Color.accentColor.opacity(isHovered ? 0.24 : 0.12),
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .stroke(Color.accentColor.opacity(isHovered ? 0.45 : 0), lineWidth: 1)
                )
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .help(helpText)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Открыть") {
                NSWorkspace.shared.open(url)
            }
            Button("Скопировать") {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(copyValue, forType: .string)
            }
        }
    }
}

private struct SocialContactChip: View {
    let platform: SocialPlatform
    let handle: String
    let url: URL
    let onDelete: () -> Void

    @State private var isHovered = false

    private var title: String {
        SocialHandleNormalizer.displayHandle(for: platform, handle: handle)
    }

    var body: some View {
        Button {
            NSWorkspace.shared.open(url)
        } label: {
            HStack(spacing: 4) {
                badge
                Text(title)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.accentColor.opacity(isHovered ? 0.24 : 0.12), in: Capsule())
            .overlay(
                Capsule()
                    .stroke(Color.accentColor.opacity(isHovered ? 0.45 : 0), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .help("Открыть профиль \(platform.title)")
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Открыть профиль") {
                NSWorkspace.shared.open(url)
            }
            Button("Копировать хендл") {
                copyToPasteboard(handle)
            }
            Button("Копировать ссылку") {
                copyToPasteboard(url.absoluteString)
            }
            Divider()
            Button("Удалить", role: .destructive, action: onDelete)
        }
    }

    @ViewBuilder
    private var badge: some View {
        switch platform {
        case .telegram:
            Image(systemName: "paperplane")
        case .instagram:
            Image(systemName: "camera")
        case .tiktok:
            monogram("TT")
        case .linkedin:
            monogram("in")
        case .facebook:
            monogram("f")
        }
    }

    private func monogram(_ value: String) -> some View {
        Text(value)
            .font(.system(size: 8, weight: .bold))
            .frame(width: 13, height: 13)
            .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 3))
    }

    private func copyToPasteboard(_ value: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
    }
}