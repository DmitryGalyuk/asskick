import SwiftUI

/// Modal sheet for creating a new event or marathon.
struct NewEventSheet: View {
    @Environment(\.dismiss) private var dismiss

    let store: CRMStore

    @State private var title: String = ""
    @State private var eventType: EventType = .webinarMeeting
    @State private var format: EventFormat = .online
    @State private var countryCode: String = ""
    @State private var city: String = ""
    @State private var hasStartDate: Bool = true
    @State private var startsAt: Date = Calendar.current.date(byAdding: .day, value: 3, to: Date()) ?? Date()
    @State private var descriptionText: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Новое мероприятие")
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

                Button("Создать") {
                    let created = store.createEvent(
                        title: title,
                        eventType: eventType,
                        format: format,
                        countryCode: countryCode,
                        city: city,
                        startsAt: hasStartDate ? startsAt : nil,
                        description: descriptionText
                    )
                    if created != nil {
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
