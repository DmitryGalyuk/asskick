import SwiftUI

/// Modal sheet for creating or editing a custom SQL Smart List.
struct SmartListEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let store: CRMStore
    let editingList: SmartList?

    @State private var title: String
    @State private var selectedIcon: String
    @State private var sqlQuery: String
    @State private var testCount: Int?
    @State private var errorMessage: String?
    @State private var isSchemaExpanded: Bool = true

    private static let availableIcons: [String] = [
        "line.3.horizontal.decrease.circle",
        "hand.thumbsup",
        "star",
        "flame",
        "bolt",
        "tray",
        "person.2",
        "exclamationmark.bubble",
        "tag",
        "sparkles"
    ]

    init(
        store: CRMStore,
        editingList: SmartList? = nil,
        initialTitle: String = "",
        initialSQL: String? = nil
    ) {
        self.store = store
        self.editingList = editingList

        if let editingList {
            _title = State(initialValue: editingList.title)
            _selectedIcon = State(initialValue: editingList.icon)
            _sqlQuery = State(initialValue: editingList.sqlQuery)
        } else {
            _title = State(initialValue: initialTitle)
            _selectedIcon = State(initialValue: "line.3.horizontal.decrease.circle")
            _sqlQuery = State(initialValue: initialSQL ?? "SELECT id\nFROM contacts\nWHERE do_not_disturb = 0")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(editingList == nil ? "Новый умный список" : "Редактировать умный список")
                .font(.title2.bold())

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Название")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField("Например: Позитив по детоксу", text: $title)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Иконка")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        ForEach(Self.availableIcons, id: \.self) { iconName in
                            Button {
                                selectedIcon = iconName
                            } label: {
                                Image(systemName: iconName)
                                    .font(.body)
                                    .frame(width: 30, height: 30)
                                    .background(
                                        selectedIcon == iconName
                                            ? Color.accentColor.opacity(0.22)
                                            : Color(nsColor: .controlBackgroundColor),
                                        in: RoundedRectangle(cornerRadius: 7)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7)
                                            .stroke(
                                                selectedIcon == iconName ? Color.accentColor : Color.secondary.opacity(0.25),
                                                lineWidth: selectedIcon == iconName ? 1.5 : 1
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("SQL-запрос (только SELECT / WITH, один столбец с ID контакта)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Проверить запрос") {
                            runQueryCheck()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    TextEditor(text: $sqlQuery)
                        .font(.system(.body, design: .monospaced))
                        .frame(height: 125)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                        .onChange(of: sqlQuery) { _, newValue in
                            testCount = nil
                            errorMessage = liveValidationWarning(for: newValue)
                        }
                }

                if let errorMessage {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                } else if let testCount {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("Найдено контактов: \(testCount)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }

                DisclosureGroup("Подсказка схемы таблиц", isExpanded: $isSchemaExpanded) {
                    VStack(alignment: .leading, spacing: 5) {
                        schemaRow(
                            table: "contacts",
                            columns: "id, full_name, tg_username, ig_handle, country_code, city, relationship_level, stage, interest_product, interest_business, do_not_disturb, last_interaction_at, birth_day, birth_month"
                        )
                        schemaRow(
                            table: "offers",
                            columns: "id, contact_id, offered_at, topic, reaction ('positive'|'neutral'|'objection'|'no_reply'), note"
                        )
                        schemaRow(
                            table: "interactions",
                            columns: "id, contact_id, source, type, content, happened_at, is_meaningful_touch"
                        )
                        schemaRow(
                            table: "event_participants",
                            columns: "event_id, contact_id, status ('candidate'|'invited'|'confirmed'|'attended'|'declined'), updated_at"
                        )
                        schemaRow(
                            table: "reminders",
                            columns: "id, contact_id, due_at, title, is_done, source"
                        )
                    }
                    .padding(.top, 4)
                }
                .font(.caption)
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                Spacer()
                Button("Отмена") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(editingList == nil ? "Создать" : "Сохранить") {
                    saveSmartList()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 620)
    }

    private func schemaRow(table: String, columns: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(table)
                .font(.caption.bold().monospaced())
                .foregroundStyle(Color.accentColor)
                .frame(width: 130, alignment: .leading)
            Text(columns)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func liveValidationWarning(for sql: String) -> String? {
        let trimmed = sql.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            try SmartListSQLService.validateAndNormalize(trimmed)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func runQueryCheck() {
        do {
            let ids = try store.previewSmartListSQL(sqlQuery)
            errorMessage = nil
            testCount = ids.count
        } catch {
            testCount = nil
            errorMessage = error.localizedDescription
        }
    }

    private func saveSmartList() {
        do {
            if let editingList {
                try store.updateSmartList(
                    editingList,
                    title: title,
                    icon: selectedIcon,
                    sqlQuery: sqlQuery
                )
            } else {
                try store.createSmartList(
                    title: title,
                    icon: selectedIcon,
                    sqlQuery: sqlQuery
                )
            }
            dismiss()
        } catch {
            testCount = nil
            errorMessage = error.localizedDescription
        }
    }
}
