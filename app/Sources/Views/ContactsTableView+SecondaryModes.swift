import SwiftUI

extension ContactsTableView {
    // MARK: - Today Tasks Mode

    var todayTasksView: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Активные и просроченные задачи")
                    .font(.headline)
                Spacer()
                Toggle("Показывать выполненные", isOn: $showCompletedReminders)
                    .toggleStyle(.checkbox)
                    .font(.caption)
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.4))

            Divider()

            let endOfToday = Int64((Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: Date()) ?? Date()).timeIntervalSince1970)
            let visibleReminders = store.reminders.filter { reminder in
                if showCompletedReminders {
                    return true
                }
                return !reminder.isDone && reminder.dueAt <= endOfToday
            }

            if visibleReminders.isEmpty {
                ContentUnavailableView(
                    "Нет задач на сегодня",
                    systemImage: "checkmark.circle",
                    description: Text("Отличная работа! Все задачи на сегодня закрыты.")
                )
            } else {
                List(visibleReminders) { reminder in
                    reminderRow(reminder)
                }
                .listStyle(.inset)
            }
        }
    }

    private func reminderRow(_ reminder: Reminder) -> some View {
        let contact = store.contactListItem(id: reminder.contactId)
        let isOverdue = !reminder.isDone && reminder.dueAt < Int64(Date().timeIntervalSince1970)

        return HStack(spacing: 10) {
            Button {
                store.toggleReminderDone(reminder)
            } label: {
                Image(systemName: reminder.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(reminder.isDone ? .green : .secondary)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 3) {
                Text(reminder.title)
                    .font(.body.weight(.medium))
                    .strikethrough(reminder.isDone)
                    .foregroundStyle(reminder.isDone ? .secondary : .primary)

                HStack(spacing: 8) {
                    if let contact {
                        Button {
                            store.selectContact(contact.id)
                        } label: {
                            Label(contact.displayName, systemImage: "person")
                                .font(.caption)
                        }
                        .buttonStyle(.link)
                    }

                    Text(formatDateTime(reminder.dueAt))
                        .font(.caption)
                        .foregroundStyle(isOverdue ? .red : .secondary)
                }
            }

            Spacer()

            Button("📅 .ics") {
                store.exportReminderToCalendar(reminder)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Экспортировать задачу в Apple Calendar")
        }
        .padding(.vertical, 4)
    }

    // MARK: - Event Detail & Smart Match Mode

    func eventDetailView(event: Event, eventId: Int64) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(event.title)
                        .font(.title3.bold())
                    Spacer()
                    badgePill(text: event.eventType.localizedTitle, color: .blue)
                    badgePill(text: event.format.localizedTitle, color: event.format == .offline ? .orange : .teal)
                }

                HStack(spacing: 12) {
                    if let loc = formattedLocation(country: event.countryCode, city: event.city) {
                        Label(loc, systemImage: "mappin.and.ellipse")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let startsAt = event.startsAt {
                        Label(formatDateTime(startsAt), systemImage: "calendar")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let description = Normalization.nilIfBlank(event.description) {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Picker("Раздел мероприятия", selection: $eventTab) {
                    ForEach(EventDetailTab.allCases, id: \.self) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))

            Divider()

            switch eventTab {
            case .participants:
                eventParticipantsList(eventId: eventId)
            case .smartMatch:
                eventSmartMatchList(event: event, eventId: eventId)
            }
        }
    }

    private func eventParticipantsList(eventId: Int64) -> some View {
        let participants = store.participantsByEventId[eventId] ?? []

        return Group {
            if participants.isEmpty {
                ContentUnavailableView(
                    "Пока нет участников",
                    systemImage: "person.2",
                    description: Text("Перетащите контакт мышкой на это мероприятие в левой панели или воспользуйтесь вкладкой «Умный подбор».")
                )
            } else {
                List {
                    ForEach(participants, id: \.contactId) { participant in
                        if let contact = store.contactListItem(id: participant.contactId) {
                            let currentStatus = ParticipantStatus(rawValue: participant.status) ?? .candidate
                            HStack(spacing: 10) {
                                Button {
                                    store.selectContact(contact.id)
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(contact.displayName)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                        HStack(spacing: 6) {
                                            Text(contact.stage.localizedTitle)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                            if let loc = formattedLocation(country: contact.countryCode, city: contact.city) {
                                                Text("· \(loc)")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                }
                                .buttonStyle(.plain)

                                Spacer()

                                Menu {
                                    ForEach(ParticipantStatus.allCases, id: \.self) { status in
                                        Button {
                                            store.updateParticipantStatus(
                                                eventId: eventId,
                                                contactId: participant.contactId,
                                                status: status
                                            )
                                        } label: {
                                            if status == currentStatus {
                                                Label(status.localizedTitle, systemImage: "checkmark")
                                            } else {
                                                Text(status.localizedTitle)
                                            }
                                        }
                                    }
                                    Divider()
                                    Button("Удалить из мероприятия", role: .destructive) {
                                        store.removeParticipant(eventId: eventId, contactId: participant.contactId)
                                    }
                                } label: {
                                    badgePill(text: currentStatus.localizedTitle, color: participantColor(currentStatus))
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                            }
                            .padding(.vertical, 3)
                            .draggable("asskick-contact:\(participant.contactId)") {
                                Text(contact.displayName)
                                    .font(.callout.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func eventSmartMatchList(event: Event, eventId: Int64) -> some View {
        let existingIDs = Set((store.participantsByEventId[eventId] ?? []).map(\.contactId))
        let hasEventLocation = event.format == .offline &&
            (Normalization.nilIfBlank(event.countryCode) != nil || Normalization.nilIfBlank(event.city) != nil)

        let candidates = store.allContacts.filter { contact in
            let contactId = contact.id
            if existingIDs.contains(contactId) { return false }
            if contact.doNotDisturb { return false }
            if contact.stage == .declined { return false }

            if hasEventLocation && matchEventLocationOnly {
                let eventCity = Normalization.nilIfBlank(event.city)?.lowercased()
                let eventCountry = Normalization.nilIfBlank(event.countryCode)?.lowercased()
                let contactCity = Normalization.nilIfBlank(contact.city)?.lowercased()
                let contactCountry = Normalization.nilIfBlank(contact.countryCode)?.lowercased()

                if let eventCity {
                    if contactCity != eventCity { return false }
                } else if let eventCountry {
                    if contactCountry != eventCountry { return false }
                }
            }
            return true
        }

        return VStack(spacing: 0) {
            HStack {
                Text("Исключены: отказы, сложные контакты и уже добавленные")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if hasEventLocation {
                    Toggle("Только локация мероприятия", isOn: $matchEventLocationOnly)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.25))

            Divider()

            if candidates.isEmpty {
                ContentUnavailableView(
                    "Подходящих кандидатов не найдено",
                    systemImage: "person.crop.circle.badge.questionmark",
                    description: Text(hasEventLocation && matchEventLocationOnly ? "Попробуйте снять фильтр по локации мероприятия." : "Все подходящие контакты уже добавлены.")
                )
            } else {
                List(candidates) { contact in
                    let contactId = contact.id
                    HStack {
                            Button {
                                store.selectContact(contactId)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(contact.displayName)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    HStack(spacing: 6) {
                                        badgePill(text: contact.relationshipLevel.localizedTitle, color: relationshipColor(contact.relationshipLevel))
                                        badgePill(text: contact.stage.localizedTitle, color: stageColor(contact.stage))
                                        if let loc = formattedLocation(country: contact.countryCode, city: contact.city) {
                                            Text(loc)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                            .buttonStyle(.plain)

                            Spacer()

                            Button("+ Добавить") {
                                store.addParticipant(contactId: contactId, to: eventId, status: .candidate)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                    .draggable(contactId)
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }
        }
    }

    // MARK: - Merge Suggestions Mode

    var mergeSuggestionsView: some View {
        Group {
            if store.pendingSuggestions.isEmpty {
                ContentUnavailableView("Потенциальных дублей нет", systemImage: "checkmark.seal")
            } else {
                List(store.pendingSuggestions) { suggestion in
                    let contactA = store.contactListItem(id: suggestion.contactIdA)
                    let contactB = store.contactListItem(id: suggestion.contactIdB)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            badgePill(text: "Совпадение \(suggestion.confidence)%", color: .orange)
                            Text("Причина: \(suggestion.matchReason)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }

                        HStack(alignment: .top, spacing: 12) {
                            suggestionContactCard(title: "Основной", contact: contactA)
                            Image(systemName: "arrow.left")
                                .foregroundStyle(.secondary)
                                .padding(.top, 12)
                            suggestionContactCard(title: "Дубль", contact: contactB)
                        }

                        HStack {
                            Spacer()
                            Button("Не дубль") {
                                store.dismissSuggestion(suggestion)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Button("Объединить") {
                                store.mergeSuggestion(suggestion)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .listStyle(.inset)
            }
        }
    }

    private func suggestionContactCard(title: String, contact: ContactListItem?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2.bold())
                .foregroundStyle(.secondary)
            if let contact {
                Button(contact.displayName) {
                    store.selectContact(contact.id)
                }
                .buttonStyle(.link)
                if let loc = formattedLocation(country: contact.countryCode, city: contact.city) {
                    Text(loc).font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                Text("Контакт удалён").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }
}
