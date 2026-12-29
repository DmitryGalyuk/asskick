import SwiftUI

extension ContactDetailEditor {
    var detailsDisclosure: some View {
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

    var dossierSection: some View {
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

    func updateDossierEditorHeight() {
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
}
