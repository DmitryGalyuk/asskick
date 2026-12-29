import SwiftUI

extension ContactDetailEditor {
    var eventsSection: some View {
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

    // MARK: - Reminders Section

    var remindersSection: some View {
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

    var timelineSection: some View {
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

    var quickInteractionBar: some View {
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

    private var quickEntryHeight: CGFloat {
        let lineCount = max(2, quickEntryText.split(separator: "\n", omittingEmptySubsequences: false).count)
        return min(120, max(48, CGFloat(lineCount) * 18 + 14))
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
