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

struct ContactDetailEditor: View {
    @Bindable var store: CRMStore
    @Bindable var inspectorStore: InspectorStore
    let contact: Contact
    let contactId: Int64

    @State var fullName: String
    @State var ccClubId: String
    @State var countryCode: String
    @State var city: String
    @State var birthDay: Int?
    @State var birthMonth: Int?
    @State var birthYearText: String
    @State private var relationshipLevel: RelationshipLevel
    @State private var stage: ContactStage
    @State private var interestProduct: InterestStatus
    @State private var interestBusiness: InterestStatus
    @State private var doNotDisturb: Bool
    @State var referredByContactId: Int64?
    @State var dossierSummary: String

    @State var newReminderTitle: String = ""
    @State var newReminderDueAt: Date = Date().addingTimeInterval(3600)

    @State var timelineFilter: TimelineFilter = .all
    @State var quickEntryText: String = ""

    @State private var dossierSaveTask: Task<Void, Never>?
    @State var dossierEditorHeight: CGFloat = 76
    @State var referrerSearchText: String = ""
    @State var isReferrerSearchPresented: Bool = false
    @State var isDetailsExpanded: Bool = true
    enum ChannelPopoverAnchor {
        case header
        case details
    }

    @State var activeChannelPopover: ChannelPopoverAnchor?
    @State var channelInput = ""
    @State var channelError: String?
    @State var editingChannelID: Int64?
    @State var editingChannelTypeCode: String?

    @State var didCopyFullName = false
    @State private var copyFeedbackTask: Task<Void, Never>?
    @State private var copyKeyMonitor: Any?

    @FocusState var isFullNameFocused: Bool
    @FocusState var isChannelInputFocused: Bool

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

    // MARK: - Actions & Helpers

    var trimmedFullName: String {
        fullName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func copyFullName() {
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

    func persistContactChanges() {
        if fullName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            fullName = contact.fullName
        }
        store.updateContact(editedContact)
    }

    func scheduleDossierAutosave() {
        dossierSaveTask?.cancel()
        dossierSaveTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                persistContactChanges()
            }
        }
    }

    var locationSummary: String? {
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

    func summaryChip(_ text: String, systemImage: String) -> some View {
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
}

enum InspectorDateFormatters {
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

enum TimelineFilter: CaseIterable {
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
struct FlowLayout: Layout {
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
