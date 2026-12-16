import SwiftUI

/// Modal sheet for creating a new event or marathon.
struct NewEventSheet: View {
    @Environment(\.dismiss) private var dismiss

    let store: CRMStore
    let editingEvent: Event?

    @State private var title: String
    @State private var eventType: EventType
    @State private var format: EventFormat
    @State private var countryCode: String
    @State private var city: String
    @State private var hasStartDate: Bool
    @State private var startsAt: Date
    @State private var hasEndDate: Bool
    @State private var endsAt: Date
    @State private var descriptionText: String

    init(store: CRMStore, editingEvent: Event? = nil) {
        self.store = store
        self.editingEvent = editingEvent
        _title = State(initialValue: editingEvent?.title ?? "")
        _eventType = State(initialValue: editingEvent?.eventType ?? .webinarMeeting)
        _format = State(initialValue: editingEvent?.format ?? .online)
        _countryCode = State(initialValue: editingEvent?.countryCode ?? "")
        _city = State(initialValue: editingEvent?.city ?? "")
        _hasStartDate = State(initialValue: editingEvent?.startsAt != nil)
        _startsAt = State(initialValue: editingEvent?.startsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) } ??
            Calendar.current.date(byAdding: .day, value: 3, to: Date()) ?? Date())
        _hasEndDate = State(initialValue: editingEvent?.endsAt != nil)
        _endsAt = State(initialValue: editingEvent?.endsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) } ??
            Calendar.current.date(byAdding: .day, value: 3, to: Date()) ?? Date())
        _descriptionText = State(initialValue: editingEvent?.description ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(editingEvent == nil ? "Новое мероприятие" : "Изменить мероприятие")
                .font(.title2.bold())

            Form {
                TextField("Название", text: $title)
                    .textFieldStyle(.roundedBorder)

                Picker("Тип", selection: $eventType) {
                    ForEach(EventType.allCases, id: \.self) { type in
                        Text(type.localizedTitle).tag(type)
                    }
                }

                Picker("Формат", selection: $format) {
                    ForEach(EventFormat.allCases, id: \.self) { fmt in
                        Text(fmt.localizedTitle).tag(fmt)
                    }
                }
                .pickerStyle(.segmented)

                HStack {
                    TextField("Страна (код, напр. PL)", text: $countryCode)
                        .textFieldStyle(.roundedBorder)
                    TextField("Город", text: $city)
                        .textFieldStyle(.roundedBorder)
                }

                Toggle("Указать дату и время", isOn: $hasStartDate)
                if hasStartDate {
                    DatePicker("Начало", selection: $startsAt, displayedComponents: [.date, .hourAndMinute])
                }

                Toggle("Указать дату окончания", isOn: $hasEndDate)
                if hasEndDate {
                    DatePicker("Окончание", selection: $endsAt, displayedComponents: [.date, .hourAndMinute])
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Описание")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $descriptionText)
                        .frame(height: 70)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Отмена") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(editingEvent == nil ? "Создать" : "Сохранить") {
                    saveEvent()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    private func saveEvent() {
        if var event = editingEvent {
            event.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            event.eventType = eventType
            event.format = format
            event.countryCode = Normalization.nilIfBlank(countryCode)?.uppercased()
            event.city = Normalization.nilIfBlank(city)
            event.startsAt = hasStartDate ? Int64(startsAt.timeIntervalSince1970) : nil
            event.endsAt = hasEndDate ? Int64(endsAt.timeIntervalSince1970) : nil
            event.description = Normalization.nilIfBlank(descriptionText)
            store.updateEvent(event)
            dismiss()
            return
        }

        let created = store.createEvent(
            title: title,
            eventType: eventType,
            format: format,
            countryCode: countryCode,
            city: city,
            startsAt: hasStartDate ? startsAt : nil,
            endsAt: hasEndDate ? endsAt : nil,
            description: descriptionText
        )
        if created != nil {
            dismiss()
        }
    }
}
