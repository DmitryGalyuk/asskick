import AppKit
import SwiftUI

/// Right-hand detail inspector for editing the selected contact, tasks, offers, and timeline.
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
    @State private var newOfferTopic: String = ""
    @State private var newOfferReaction: OfferReaction = .neutral
    @State private var newOfferNote: String = ""

    @State private var newReminderTitle: String = ""
    @State private var newReminderDueAt: Date = Date().addingTimeInterval(3600)

    @State private var timelineFilter: TimelineFilter = .all
    @State private var quickEntryKind: QuickInteractionKind = .note
    @State private var quickEntryText: String = ""

    @State private var dossierSaveTask: Task<Void, Never>?
    @State private var referrerSearchText: String = ""
    @State private var isReferrerSearchPresented: Bool = false

    init(store: CRMStore, inspectorStore: InspectorStore, contact: Contact, contactId: Int64) {
        self.store = store
        self.inspectorStore = inspectorStore
        self.contact = contact
        self.contactId = contactId

        _fullName = State(initialValue: contact.fullName)
        _tgUsername = State(initialValue: contact.tgUsername ?? "")
        _igHandle = State(initialValue: contact.igHandle ?? "")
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
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    headerSection
                    Divider()
                    statusesSection
                    Divider()
                    referralsSection
                    Divider()
                    dossierSection
                    Divider()
                    offersSection
                    Divider()
                    remindersSection
                    Divider()
                    timelineSection
                }
                .padding(16)
            }

            Divider()
            quickInteractionBar
        }
        .onChange(of: contact) { _, newContact in
            applyContact(newContact)
        }
        .onAppear {
            applyContact(contact)
        }
    }

    // MARK: - Header Section

    private var headerSection: some View {
        let phones = inspectorStore.phones

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("Имя контакта", text: $fullName)
                    .font(.title2.bold())
                    .textFieldStyle(.plain)
                    .onSubmit { persistContactChanges() }

                Spacer()

                Button("Сохранить") {
                    persistContactChanges()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            // Quick messenger launch buttons
            HStack(spacing: 8) {
                if let normalizedTG = Normalization.normalizeHandle(tgUsername) {
                    Button {
                        if let url = URL(string: "tg://resolve?domain=\(normalizedTG)") {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Label("Telegram (@\(normalizedTG))", systemImage: "paperplane.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                if let waDigits = whatsAppDigits(phones: phones) {
                    Button {
                        if let url = URL(string: "https://wa.me/\(waDigits)") {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Label("WhatsApp", systemImage: "message.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            // Social handles & Club ID
            HStack(spacing: 8) {
                labeledField("Telegram", text: $tgUsername, placeholder: "@username")
                labeledField("Instagram", text: $igHandle, placeholder: "@handle")
                labeledField("Club ID", text: $ccClubId, placeholder: "ID")
            }

            // Location
            HStack(spacing: 8) {
                labeledField("Страна (код)", text: $countryCode, placeholder: "PL / DE / RU")
                    .frame(maxWidth: 110)
                labeledField("Город", text: $city, placeholder: "Город")
            }

            // Birthday (Day, Month, optional Year)
            VStack(alignment: .leading, spacing: 4) {
                Text("День рождения")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Picker("День", selection: $birthDay) {
                        Text("День —").tag(Int?.none)
                        ForEach(1...31, id: \.self) { day in
                            Text("\(day)").tag(Int?.some(day))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 85)
                    .onChange(of: birthDay) { _, _ in persistContactChanges() }

                    Picker("Месяц", selection: $birthMonth) {
                        Text("Месяц —").tag(Int?.none)
                        ForEach(1...12, id: \.self) { month in
                            Text(monthName(month)).tag(Int?.some(month))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                    .onChange(of: birthMonth) { _, _ in persistContactChanges() }

                    TextField("Год (опц.)", text: $birthYearText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                        .onSubmit { persistContactChanges() }
                }
            }

            // Phones list + add phone
            VStack(alignment: .leading, spacing: 6) {
                Text("Телефоны")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                ForEach(phones) { phone in
                    HStack {
                        Image(systemName: "phone")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(phone.phoneE164)
                            .font(.callout.monospaced())
                        Spacer()
                        Button {
                            store.deletePhone(phone)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                }

                HStack(spacing: 6) {
                    TextField("Добавить телефон (+48...)", text: $newPhoneText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { addPhone() }
                    Button("Добавить") {
                        addPhone()
                    }
                    .controlSize(.small)
                    .disabled(Normalization.normalizePhone(newPhoneText) == nil)
                }
            }
        }
    }

    // MARK: - Statuses Section

    private var statusesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Статусы и квалификация")
                .font(.headline)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Отношения")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Отношения", selection: $relationshipLevel) {
                        ForEach(RelationshipLevel.allCases, id: \.self) { level in
                            Text(level.localizedTitle).tag(level)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: relationshipLevel) { _, _ in persistContactChanges() }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Этап воронки")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Этап", selection: $stage) {
                        ForEach(ContactStage.allCases, id: \.self) { value in
                            Text(value.localizedTitle).tag(value)
                        }
                    }
                    .labelsHidden()
                    .onChange(of: stage) { _, _ in persistContactChanges() }
                }
            }

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Интерес к продукту")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Продукт", selection: $interestProduct) {
                        ForEach(InterestStatus.allCases, id: \.self) { status in
                            Text(status.localizedTitle).tag(status)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: interestProduct) { _, _ in persistContactChanges() }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Интерес к бизнесу")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Бизнес", selection: $interestBusiness) {
                        ForEach(InterestStatus.allCases, id: \.self) { status in
                            Text(status.localizedTitle).tag(status)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: interestBusiness) { _, _ in persistContactChanges() }
                }
            }

            Toggle("Сложный контакт / Не трогать", isOn: $doNotDisturb)
                .toggleStyle(.switch)
                .tint(.red)
                .onChange(of: doNotDisturb) { _, _ in persistContactChanges() }
        }
    }

    // MARK: - Referrals Section

    private var referralsSection: some View {
        return VStack(alignment: .leading, spacing: 8) {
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
        let matches = store.contacts
            .filter { $0.id != contactId }
            .filter { query.isEmpty || $0.fullName.lowercased().contains(query) }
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
                if let id = candidate.id {
                    Button(candidate.fullName) {
                        referredByContactId = id
                        persistContactChanges()
                        isReferrerSearchPresented = false
                    }
                    .buttonStyle(.plain)
                }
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
                .frame(minHeight: 88, maxHeight: 140)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )
                .onChange(of: dossierSummary) { _, _ in
                    scheduleDossierAutosave()
                }
        }
    }

    // MARK: - Offers Section

    private var offersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Реестр предложений")
                .font(.headline)

            if inspectorStore.offers.isEmpty {
                Text("Предложений пока не зафиксировано")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(inspectorStore.offers) { offer in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(offer.topic)
                                .font(.callout.weight(.medium))
                            Spacer()
                            Text(offer.reaction.localizedTitle)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(reactionColor(offer.reaction).opacity(0.16))
                                .foregroundStyle(reactionColor(offer.reaction))
                                .clipShape(Capsule())
                        }
                        HStack {
                            Text(formatDate(offer.offeredAt))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            if let note = Normalization.nilIfBlank(offer.note) {
                                Text("· \(note)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .padding(8)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                }
            }

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    TextField("Что предложили (тема)", text: $newOfferTopic)
                        .textFieldStyle(.roundedBorder)

                    Picker("Реакция", selection: $newOfferReaction) {
                        ForEach(OfferReaction.allCases, id: \.self) { reaction in
                            Text(reaction.localizedTitle).tag(reaction)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                }

                HStack(spacing: 6) {
                    TextField("Комментарий (опционально)", text: $newOfferNote)
                        .textFieldStyle(.roundedBorder)
                    Button("Добавить") {
                        store.addOffer(
                            contactId: contactId,
                            topic: newOfferTopic,
                            reaction: newOfferReaction,
                            note: newOfferNote
                        )
                        newOfferTopic = ""
                        newOfferNote = ""
                        newOfferReaction = .neutral
                    }
                    .controlSize(.small)
                    .disabled(newOfferTopic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    // MARK: - Reminders Section

    private var remindersSection: some View {
        let contactReminders = inspectorStore.reminders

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
                    Button("Поставить задачу") {
                        store.addReminder(
                            contactId: contactId,
                            title: newReminderTitle,
                            dueAt: newReminderDueAt
                        )
                        newReminderTitle = ""
                        newReminderDueAt = Date().addingTimeInterval(3600)
                    }
                    .controlSize(.small)
                    .disabled(newReminderTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    // MARK: - Timeline Section

    private var timelineSection: some View {
        let filtered = filteredInteractions

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Единая лента")
                    .font(.headline)
                Spacer()
                Picker("Фильтр ленты", selection: $timelineFilter) {
                    ForEach(TimelineFilter.allCases, id: \.self) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 280)
            }

            if filtered.isEmpty {
                Text("Записей в ленте пока нет")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(filtered) { interaction in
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
                    }
                    .padding(8)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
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

    // MARK: - Bottom Quick Interaction Bar

    private var quickInteractionBar: some View {
        HStack(spacing: 8) {
            Picker("Тип", selection: $quickEntryKind) {
                ForEach(QuickInteractionKind.allCases, id: \.self) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .labelsHidden()
            .frame(width: 135)

            TextField("Быстрая запись: заметка, звонок, встреча или касание...", text: $quickEntryText)
                .textFieldStyle(.roundedBorder)
                .onSubmit { submitQuickInteraction() }

            Button("Добавить") {
                submitQuickInteraction()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(quickEntryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
    }

    // MARK: - Actions & Helpers

    private func applyContact(_ contact: Contact) {
        fullName = contact.fullName
        tgUsername = contact.tgUsername ?? ""
        igHandle = contact.igHandle ?? ""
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
    }

    private func persistContactChanges() {
        var updated = contact
        let trimmedName = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            updated.fullName = trimmedName
        }
        updated.tgUsername = Normalization.nilIfBlank(tgUsername)
        updated.igHandle = Normalization.nilIfBlank(igHandle)
        updated.ccClubId = Normalization.nilIfBlank(ccClubId)
        updated.countryCode = Normalization.nilIfBlank(countryCode)?.uppercased()
        updated.city = Normalization.nilIfBlank(city)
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

        store.updateContact(updated)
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

    private func submitQuickInteraction() {
        let text = quickEntryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        store.addInteraction(
            contactId: contactId,
            source: .manual,
            type: quickEntryKind.interactionType,
            content: text,
            isMeaningfulTouch: quickEntryKind.isMeaningfulTouch
        )
        quickEntryText = ""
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

    private func reactionColor(_ reaction: OfferReaction) -> Color {
        switch reaction {
        case .positive: return .green
        case .neutral: return .secondary
        case .objection: return .orange
        case .noReply: return .gray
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

private enum QuickInteractionKind: CaseIterable {
    case note
    case call
    case meeting
    case microTouch

    var title: String {
        switch self {
        case .note: return "Заметка"
        case .call: return "Звонок"
        case .meeting: return "Встреча"
        case .microTouch: return "Микро-касание"
        }
    }

    var interactionType: InteractionType {
        switch self {
        case .note: return .note
        case .call: return .call
        case .meeting: return .meeting
        case .microTouch: return .messageOut
        }
    }

    var isMeaningfulTouch: Bool {
        self != .note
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
