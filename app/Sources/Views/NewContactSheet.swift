import SwiftUI

/// Modal sheet for creating a new contact with live duplicate detection via `DeduplicationService`.
struct NewContactSheet: View {
    @Environment(\.dismiss) private var dismiss

    let store: CRMStore
    let onSelectContact: (Int64) -> Void

    @State private var fullName: String = ""
    @State private var channelInput: String = ""
    @State private var selectedChannel: NormalizedChannelInput?
    @State private var countryCode: String = ""
    @State private var city: String = ""
    @State private var relationshipLevel: RelationshipLevel = .acquaintance
    @State private var birthDay: Int?
    @State private var birthMonth: Int?
    @State private var birthYearText: String = ""

    @State private var duplicateCandidates: [DuplicateCandidate] = []
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Новый контакт")
                .font(.title2.bold())

            Form {
                TextField("Имя и фамилия *", text: $fullName)
                    .textFieldStyle(.roundedBorder)

                TextField("Телефон, почта, соцсеть или ссылка…", text: $channelInput)
                    .textFieldStyle(.roundedBorder)

                if case .ambiguous(let codes) = channelDetection {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92))], alignment: .leading, spacing: 6) {
                        ForEach(codes, id: \.self) { code in
                            Button(store.channelRegistry.meta(for: code)?.title ?? code) {
                                selectChannelType(code)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                } else if case .channel(let input) = channelDetection {
                    let formattedValue = ["phone", "whatsapp", "viber"].contains(input.typeCode)
                        ? "+\(input.value)"
                        : input.value
                    Text("\(store.channelRegistry.meta(for: input.typeCode)?.title ?? input.typeCode): \(formattedValue)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if case .error(let message) = channelDetection, !channelInput.isEmpty {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                HStack {
                    CountryPickerField(selection: $countryCode)
                        .frame(width: 180)
                    CityAutocompleteField(text: $city, countryCode: $countryCode)
                }

                Picker("Глубина отношений", selection: $relationshipLevel) {
                    ForEach(RelationshipLevel.allCases, id: \.self) { level in
                        Text(level.localizedTitle).tag(level)
                    }
                }

                HStack {
                    Picker("День рождения", selection: $birthDay) {
                        Text("День —").tag(Int?.none)
                        ForEach(1...31, id: \.self) { day in
                            Text("\(day)").tag(Int?.some(day))
                        }
                    }
                    .frame(width: 170)

                    Picker("Месяц", selection: $birthMonth) {
                        Text("Месяц —").tag(Int?.none)
                        ForEach(1...12, id: \.self) { month in
                            Text(monthName(month)).tag(Int?.some(month))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 120)

                    TextField("Год (опц.)", text: $birthYearText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                }
            }
            .formStyle(.grouped)

            if !duplicateCandidates.isEmpty {
                duplicateWarningBox
            }

            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Отмена") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                if !duplicateCandidates.isEmpty {
                    Button("Всё равно создать новый") {
                        saveContact(forceCreate: true)
                    }
                    .buttonStyle(.bordered)
                    .disabled(isNameEmpty || hasInvalidChannelInput)
                }

                Button("Создать") {
                    saveContact(forceCreate: false)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(isNameEmpty || hasInvalidChannelInput)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onChange(of: fullName) { _, _ in refreshMatches() }
        .onChange(of: channelInput) { _, _ in
            selectedChannel = nil
            if countryCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               case .channel(let channel) = channelDetection,
               channel.typeCode == "phone",
               let detected = CountryCatalog.detectCountry(fromPhone: "+\(channel.value)") {
                countryCode = detected
            }
            refreshMatches()
        }
    }

    private var duplicateWarningBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Найдены похожие контакты", systemImage: "exclamationmark.triangle.fill")
                .font(.callout.bold())
                .foregroundStyle(.orange)

            ForEach(duplicateCandidates) { candidate in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(candidate.contact.fullName)
                                .font(.callout.weight(.medium))
                            Text("\(candidate.confidence)%")
                                .font(.caption2.bold())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.orange.opacity(0.2))
                                .clipShape(Capsule())
                        }
                        Text(localizedReasons(candidate.matchReasons))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("Открыть существующий") {
                        if let existingId = candidate.contact.id {
                            onSelectContact(existingId)
                        }
                        dismiss()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(6)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.orange.opacity(0.35), lineWidth: 1)
        )
    }

    private var isNameEmpty: Bool {
        fullName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var channelDetection: ChannelRegistryDetection {
        if let selectedChannel { return .channel(selectedChannel) }
        return store.channelRegistry.evaluate(channelInput)
    }

    private var hasInvalidChannelInput: Bool {
        guard !channelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if case .error = channelDetection { return true }
        return false
    }

    private func selectChannelType(_ typeCode: String) {
        guard let meta = store.channelRegistry.meta(for: typeCode) else { return }
        let strategy = store.channelRegistry.strategy(for: typeCode)
        if case .success(let input) = strategy.parseManualHandle(channelInput, meta: meta) {
            selectedChannel = input
            refreshMatches()
        }
    }

    private var currentDraft: ContactDraft {
        let normalizedCountry = CountryCatalog.normalize(countryCode)
        let canonicalCity = CityCatalog.canonicalize(city, countryCode: normalizedCountry)
        return ContactDraft(
            fullName: fullName,
            channels: {
                if case .channel(let input) = channelDetection { return [input] }
                return []
            }(),
            countryCode: normalizedCountry,
            city: canonicalCity.city,
            birthDay: birthDay,
            birthMonth: birthMonth,
            birthYear: Int(birthYearText.trimmingCharacters(in: .whitespacesAndNewlines)),
            relationshipLevel: relationshipLevel
        )
    }

    private func refreshMatches() {
        do {
            duplicateCandidates = try store.deduplicationService.findMatches(for: currentDraft)
        } catch {
            duplicateCandidates = []
        }
    }

    private func saveContact(forceCreate: Bool) {
        do {
            let result = try store.deduplicationService.saveOrMerge(draft: currentDraft, forceCreate: forceCreate)
            switch result {
            case .created(let contact), .merged(let contact, _, _):
                if let id = contact.id {
                    store.refreshContactListItem(contactId: id)
                    onSelectContact(id)
                }
                dismiss()
            case .needsConfirmation(let candidates):
                duplicateCandidates = candidates
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func localizedReasons(_ reasons: [String]) -> String {
        let mapped = reasons.map { reason -> String in
            switch reason {
            case "exact_id": return "совпадение ID"
            case "phone_match": return "совпадение телефона"
            case "channel_match": return "совпадение способа связи"
            case "name_similar": return "похожее имя"
            default: return reason
            }
        }
        return mapped.joined(separator: ", ")
    }

    private func monthName(_ month: Int) -> String {
        let names = [
            "Январь", "Февраль", "Март", "Апрель", "Май", "Июнь",
            "Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"
        ]
        guard month >= 1 && month <= 12 else { return "\(month)" }
        return names[month - 1]
    }
}
