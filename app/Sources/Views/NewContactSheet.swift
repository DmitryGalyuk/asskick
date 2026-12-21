import SwiftUI

/// Modal sheet for creating a new contact with live duplicate detection via `DeduplicationService`.
struct NewContactSheet: View {
    @Environment(\.dismiss) private var dismiss

    let store: CRMStore
    let onSelectContact: (Int64) -> Void

    @State private var fullName: String = ""
    @State private var phone: String = ""
    @State private var tgUsername: String = ""
    @State private var igHandle: String = ""
    @State private var tiktokHandle: String = ""
    @State private var linkedinHandle: String = ""
    @State private var fbUrl: String = ""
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

                TextField("Телефон (напр. +48 500 111 222)", text: $phone)
                    .textFieldStyle(.roundedBorder)

                HStack {
                    TextField("Telegram (@username)", text: $tgUsername)
                        .textFieldStyle(.roundedBorder)
                    TextField("Instagram (@handle)", text: $igHandle)
                        .textFieldStyle(.roundedBorder)
                }

                HStack {
                    TextField("TikTok (@handle)", text: $tiktokHandle)
                        .textFieldStyle(.roundedBorder)
                    TextField("LinkedIn (имя или URL)", text: $linkedinHandle)
                        .textFieldStyle(.roundedBorder)
                }

                TextField("Facebook (имя или URL)", text: $fbUrl)
                    .textFieldStyle(.roundedBorder)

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

            if let invalidPlatform = invalidSocialField {
                Text("Проверьте хендл \(invalidPlatform.title): вставьте профильную ссылку или очистите поле.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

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
                    .disabled(isNameEmpty || invalidSocialField != nil)
                }

                Button("Создать") {
                    saveContact(forceCreate: false)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(isNameEmpty || invalidSocialField != nil)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onChange(of: fullName) { _, _ in refreshMatches() }
        .onChange(of: phone) { _, _ in refreshMatches() }
        .onChange(of: phone) { _, newValue in
            if countryCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let detected = CountryCatalog.detectCountry(fromPhone: newValue) {
                countryCode = detected
            }
        }
        .onChange(of: tgUsername) { _, _ in refreshMatches() }
        .onChange(of: igHandle) { _, _ in refreshMatches() }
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

    private var currentDraft: ContactDraft {
        let normalizedCountry = CountryCatalog.normalize(countryCode)
        let canonicalCity = CityCatalog.canonicalize(city, countryCode: normalizedCountry)
        return ContactDraft(
            fullName: fullName,
            phone: phone,
            tgUsername: tgUsername,
            igHandle: igHandle,
            fbUrl: fbUrl,
            tiktokHandle: tiktokHandle,
            linkedinHandle: linkedinHandle,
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
            case "handle_match": return "совпадение ника"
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
