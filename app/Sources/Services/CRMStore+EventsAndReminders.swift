import Foundation
import GRDB

extension CRMStore {
    // MARK: - Interactions

    @discardableResult
    func addInteraction(
        contactId: Int64,
        source: InteractionSource = .manual,
        type: InteractionType,
        content: String
    ) -> Bool {
        guard let cleaned = Normalization.nilIfBlank(content) else { return false }
        let interaction = Interaction(
            contactId: contactId,
            source: source.rawValue,
            type: type.rawValue,
            content: cleaned,
            happenedAt: Int64(Date().timeIntervalSince1970),
            isMeaningfulTouch: type.isMeaningfulTouch
        )
        do {
            let result = try databaseManager.recordInteraction(interaction)
            if result.inserted {
                handleContactListMutation(for: contactId)
            }
            inspectorStore.reloadSelectedContact()
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Reminders & ICS Export

    func addReminder(contactId: Int64, title: String, dueAt: Date) {
        guard let cleanedTitle = Normalization.nilIfBlank(title) else { return }
        do {
            try databaseManager.dbWriter.write { db in
                var reminder = Reminder(
                    contactId: contactId,
                    dueAt: Int64(dueAt.timeIntervalSince1970),
                    title: cleanedTitle,
                    isDone: false,
                    source: "manual"
                )
                try reminder.insert(db)
            }
            handleContactListMutation(for: contactId)
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func toggleReminderDone(_ reminder: Reminder) {
        do {
            try databaseManager.dbWriter.write { db in
                var updated = reminder
                updated.isDone.toggle()
                try updated.update(db)
            }
            handleContactListMutation(for: reminder.contactId)
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func deleteReminder(_ reminder: Reminder) {
        guard let id = reminder.id else { return }
        do {
            try databaseManager.dbWriter.write { db in
                _ = try Reminder.deleteOne(db, key: id)
            }
            handleContactListMutation(for: reminder.contactId)
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func exportReminderToCalendar(_ reminder: Reminder) {
        let channels = channelsByContactId[reminder.contactId] ?? []
        let channelTitles = Dictionary(uniqueKeysWithValues: channelRegistry.channelTypes.map { ($0.code, $0.title) })
        do {
            guard let contact = try databaseManager.dbWriter.read({ db in
                try Contact.fetchOne(db, key: reminder.contactId)
            }) else { return }
            _ = try CalendarExportService.exportReminder(
                reminder,
                contact: contact,
                channels: channels,
                channelTitles: channelTitles,
                openInCalendar: true
            )
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Events & Participants

    @discardableResult
    func createEvent(
        title: String,
        eventType: EventType,
        format: EventFormat,
        countryCode: String?,
        city: String?,
        startsAt: Date?,
        endsAt: Date?,
        description: String?
    ) -> Event? {
        guard let cleanedTitle = Normalization.nilIfBlank(title) else { return nil }
        do {
            let created = try databaseManager.dbWriter.write { db -> Event in
                var event = Event(
                    title: cleanedTitle,
                    eventType: eventType,
                    format: format,
                    countryCode: Normalization.nilIfBlank(countryCode)?.uppercased(),
                    city: Normalization.nilIfBlank(city),
                    startsAt: startsAt.map { Int64($0.timeIntervalSince1970) },
                    endsAt: endsAt.map { Int64($0.timeIntervalSince1970) },
                    description: Normalization.nilIfBlank(description),
                    isActive: true
                )
                try event.insert(db)
                return event
            }
            if let eventId = created.id {
                sidebarSelection = .event(eventId)
            }
            return created
        } catch {
            lastErrorMessage = error.localizedDescription
            return nil
        }
    }

    func updateEvent(_ event: Event) {
        do {
            try databaseManager.dbWriter.write { db in
                try event.update(db)
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func addParticipant(contactId: Int64, to eventId: Int64, status: ParticipantStatus = .candidate) {
        do {
            try databaseManager.dbWriter.write { db in
                try db.execute(
                    sql: """
                    INSERT OR IGNORE INTO event_participants (event_id, contact_id, status, updated_at)
                    VALUES (?, ?, ?, ?)
                    """,
                    arguments: [eventId, contactId, status.rawValue, Int64(Date().timeIntervalSince1970)]
                )
            }
            if inspectorStore.selectedContactId == contactId {
                inspectorStore.reloadSelectedContact()
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func updateParticipantStatus(eventId: Int64, contactId: Int64, status: ParticipantStatus) {
        do {
            try databaseManager.dbWriter.write { db in
                let participant = EventParticipant(
                    eventId: eventId,
                    contactId: contactId,
                    status: status.rawValue,
                    updatedAt: Int64(Date().timeIntervalSince1970)
                )
                try participant.update(db)
            }
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func removeParticipant(eventId: Int64, contactId: Int64) {
        do {
            try databaseManager.dbWriter.write { db in
                try db.execute(
                    sql: "DELETE FROM event_participants WHERE event_id = ? AND contact_id = ?",
                    arguments: [eventId, contactId]
                )
            }
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }
}
