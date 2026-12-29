import XCTest
import GRDB
@testable import AssKick

extension AssKickCoreTests {
    @MainActor
    func testChannelMutationDefersListRefreshAndUpdatesInspector() async throws {
        let contact = try makeStoreContact("Channel Contact")
        let contactId = try XCTUnwrap(contact.id)
        let store = CRMStore(databaseManager: dbManager)
        store.selectContact(contactId)
        for _ in 0..<100 where store.inspectorStore.contact == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let contactsBefore = store.allContacts
        let revisionBefore = store.contactListRevision

        XCTAssertTrue(store.addChannel(NormalizedChannelInput(typeCode: "tiktok", value: "clean.handle"), to: contactId))
        XCTAssertEqual(store.inspectorStore.channels.first(where: { $0.typeCode == "tiktok" })?.value, "clean.handle")
        XCTAssertEqual(store.allContacts, contactsBefore)
        XCTAssertEqual(store.contactListRevision, revisionBefore)
        XCTAssertTrue(store.hasPendingListRefresh)

        let channel = try XCTUnwrap(store.inspectorStore.channels.first(where: { $0.typeCode == "tiktok" }))
        store.deleteChannel(channel)
        XCTAssertFalse(store.inspectorStore.channels.contains(where: { $0.typeCode == "tiktok" }))
        XCTAssertEqual(store.contactListRevision, revisionBefore)
        XCTAssertTrue(store.hasPendingListRefresh)
    }


    func testInteractionTypesUpdateMeaningfulTouchDatesOnly() throws {
        XCTAssertEqual(
            Set(InteractionType.allCases.map(\.rawValue)),
            Set(["message_out", "message_in", "meeting", "note"])
        )

        for type in [InteractionType.messageOut, .messageIn, .meeting] {
            let contact = try makeStoreContact("Touch \(type.rawValue)")
            let contactId = try XCTUnwrap(contact.id)
            try dbManager.dbWriter.write { db in
                try db.execute(
                    sql: "UPDATE contacts SET last_interaction_at = 100 WHERE id = ?",
                    arguments: [contactId]
                )
            }

            let result = try dbManager.recordInteraction(Interaction(
                contactId: contactId,
                source: "manual",
                type: type.rawValue,
                content: "Meaningful touch",
                happenedAt: 200,
                isMeaningfulTouch: type.isMeaningfulTouch
            ))
            let lastInteractionAt = try dbManager.dbWriter.read { db in
                try Contact.fetchOne(db, key: contactId)?.lastInteractionAt
            }

            XCTAssertEqual(result.interaction.type, type.rawValue)
            XCTAssertTrue(result.interaction.isMeaningfulTouch)
            XCTAssertEqual(lastInteractionAt, 200)
        }

        let notedContact = try makeStoreContact("Note with previous touch")
        let notedContactId = try XCTUnwrap(notedContact.id)
        try dbManager.dbWriter.write { db in
            try db.execute(
                sql: "UPDATE contacts SET last_interaction_at = 100 WHERE id = ?",
                arguments: [notedContactId]
            )
        }
        let noteResult = try dbManager.recordInteraction(Interaction(
            contactId: notedContactId,
            source: "manual",
            type: InteractionType.note.rawValue,
            content: "A note",
            happenedAt: 200,
            isMeaningfulTouch: InteractionType.note.isMeaningfulTouch
        ))
        let existingLastInteractionAt = try dbManager.dbWriter.read { db in
            try Contact.fetchOne(db, key: notedContactId)?.lastInteractionAt
        }
        XCTAssertEqual(noteResult.interaction.type, InteractionType.note.rawValue)
        XCTAssertFalse(noteResult.interaction.isMeaningfulTouch)
        XCTAssertEqual(existingLastInteractionAt, 100)

        let untouchedContact = try makeStoreContact("Note without previous touch")
        let untouchedContactId = try XCTUnwrap(untouchedContact.id)
        _ = try dbManager.recordInteraction(Interaction(
            contactId: untouchedContactId,
            source: "manual",
            type: InteractionType.note.rawValue,
            content: "A note without a previous touch",
            happenedAt: 200,
            isMeaningfulTouch: InteractionType.note.isMeaningfulTouch
        ))
        let untouchedLastInteractionAt = try dbManager.dbWriter.read { db in
            try Contact.fetchOne(db, key: untouchedContactId)?.lastInteractionAt
        }
        XCTAssertNil(untouchedLastInteractionAt)
    }


    @MainActor
    func testAllInteractionTypesDeferListRefreshAndReloadInspector() async throws {
        let contact = try makeStoreContact("Selected Contact")
        let contactId = try XCTUnwrap(contact.id)
        let store = CRMStore(databaseManager: dbManager)
        store.selectContact(contactId)
        let contactsBefore = store.allContacts
        let revisionBefore = store.contactListRevision

        for (index, type) in InteractionType.allCases.enumerated() {
            XCTAssertTrue(store.addInteraction(
                contactId: contactId,
                type: type,
                content: "Immediate inspector update \(type.rawValue)"
            ))
            XCTAssertEqual(store.allContacts, contactsBefore)
            XCTAssertEqual(store.contactListRevision, revisionBefore)
            XCTAssertTrue(store.hasPendingListRefresh)

            for _ in 0..<100 where store.inspectorStore.interactions.count < index + 1 {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            XCTAssertEqual(store.inspectorStore.interactions.count, index + 1)
        }

        let storedInteractions = try await dbManager.dbWriter.read { db in
            try Interaction
                .filter(Column("contact_id") == contactId)
                .fetchAll(db)
        }
        XCTAssertEqual(Set(storedInteractions.map(\.type)), Set(InteractionType.allCases.map(\.rawValue)))
        XCTAssertEqual(
            Set(storedInteractions.filter(\.isMeaningfulTouch).map(\.type)),
            Set(["message_out", "message_in", "meeting"])
        )
    }


    @MainActor
    func testSelectedContactFieldPhoneAndReminderEditsDeferListRefresh() async throws {
        var contact = try makeStoreContact("Edited Contact")
        let contactId = try XCTUnwrap(contact.id)
        let store = CRMStore(databaseManager: dbManager)
        store.selectContact(contactId)
        let contactsBefore = store.allContacts
        let revisionBefore = store.contactListRevision

        contact.relationshipLevel = .goodContact
        contact.stage = .warming
        contact.dossierSummary = "Updated dossier"
        store.updateContact(contact)
        store.addChannel(NormalizedChannelInput(typeCode: "phone", value: "14155550136"), to: contactId)
        store.addReminder(
            contactId: contactId,
            title: "Follow up",
            dueAt: Date(timeIntervalSinceNow: 3_600)
        )

        XCTAssertEqual(store.allContacts, contactsBefore)
        XCTAssertEqual(store.contactListRevision, revisionBefore)
        XCTAssertTrue(store.hasPendingListRefresh)

        for _ in 0..<100 {
            if store.inspectorStore.contact?.relationshipLevel == .goodContact,
               store.inspectorStore.contact?.stage == .warming,
               store.inspectorStore.channels.filter({ $0.typeCode == "phone" }).count == 1,
               store.inspectorStore.reminders.count == 1 {
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(store.inspectorStore.contact?.relationshipLevel, .goodContact)
        XCTAssertEqual(store.inspectorStore.contact?.stage, .warming)
        XCTAssertEqual(store.inspectorStore.contact?.dossierSummary, "Updated dossier")
        XCTAssertEqual(store.inspectorStore.channels.filter({ $0.typeCode == "phone" }).count, 1)
        XCTAssertEqual(store.inspectorStore.reminders.count, 1)

        let (savedContact, phoneCount, reminderCount) = try await dbManager.dbWriter.read { db in
            (
                try Contact.fetchOne(db, key: contactId),
                try ContactChannel.filter(Column("type_code") == "phone").fetchCount(db),
                try Reminder.fetchCount(db)
            )
        }
        XCTAssertEqual(savedContact?.relationshipLevel, .goodContact)
        XCTAssertEqual(savedContact?.stage, .warming)
        XCTAssertEqual(savedContact?.dossierSummary, "Updated dossier")
        XCTAssertEqual(phoneCount, 1)
        XCTAssertEqual(reminderCount, 1)

        let phone = try XCTUnwrap(store.inspectorStore.channels.first(where: { $0.typeCode == "phone" }))
        store.deleteChannel(phone)
        XCTAssertEqual(store.allContacts, contactsBefore)
        XCTAssertEqual(store.contactListRevision, revisionBefore)
        XCTAssertTrue(store.hasPendingListRefresh)
        for _ in 0..<100 where store.inspectorStore.channels.contains(where: { $0.typeCode == "phone" }) ||
                store.inspectorStore.reminders.count != 1 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(store.inspectorStore.channels.contains(where: { $0.typeCode == "phone" }))

        let reminder = try XCTUnwrap(store.inspectorStore.reminders.first)
        store.toggleReminderDone(reminder)
        for _ in 0..<100 where store.inspectorStore.reminders.first?.isDone != true {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(store.inspectorStore.reminders.first?.isDone, true)
        XCTAssertEqual(store.allContacts, contactsBefore)
        XCTAssertEqual(store.contactListRevision, revisionBefore)
        XCTAssertTrue(store.hasPendingListRefresh)

        if let updatedReminder = store.inspectorStore.reminders.first {
            store.deleteReminder(updatedReminder)
        }
        for _ in 0..<100 where !store.inspectorStore.reminders.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(store.inspectorStore.reminders.isEmpty)
        XCTAssertEqual(store.allContacts, contactsBefore)
        XCTAssertEqual(store.contactListRevision, revisionBefore)
        XCTAssertTrue(store.hasPendingListRefresh)
    }


    func testEditingNonselectedContactRefreshesListImmediately() throws {
        _ = try makeStoreContact("Selected Contact")
        var otherContact = try makeStoreContact("Other Contact")
        let otherContactId = try XCTUnwrap(otherContact.id)
        let store = CRMStore(databaseManager: dbManager)
        store.selectContact(try XCTUnwrap(store.allContacts.first(where: { $0.displayName == "Selected Contact" })?.id))
        let revisionBefore = store.contactListRevision

        otherContact.fullName = "Renamed Other Contact"
        store.updateContact(otherContact)

        XCTAssertEqual(store.contactListRevision, revisionBefore + 1)
        XCTAssertEqual(store.contactListItem(id: otherContactId)?.displayName, "Renamed Other Contact")
        XCTAssertFalse(store.hasPendingListRefresh)
    }


    func testContactSelectionDoesNotChangeListOrPendingRefresh() throws {
        let firstContactId = try XCTUnwrap(try makeStoreContact("First Contact").id)
        let secondContactId = try XCTUnwrap(try makeStoreContact("Second Contact").id)
        let store = CRMStore(databaseManager: dbManager)
        store.selectContact(firstContactId)
        store.addInteraction(
            contactId: firstContactId,
            type: .note,
            content: "Pending list refresh"
        )
        let contactsBefore = store.allContacts
        let revisionBefore = store.contactListRevision

        store.selectContact(secondContactId)
        store.selectContact(nil)

        XCTAssertEqual(store.allContacts, contactsBefore)
        XCTAssertEqual(store.contactListRevision, revisionBefore)
        XCTAssertTrue(store.hasPendingListRefresh)
    }


    @MainActor
    func testContactSelectionWaitsForUnsavedChangesDecision() throws {
        let firstContactId = try XCTUnwrap(try makeStoreContact("First Contact").id)
        let secondContactId = try XCTUnwrap(try makeStoreContact("Second Contact").id)
        let store = CRMStore(databaseManager: dbManager)
        store.selectContact(firstContactId)
        store.inspectorStore.hasUnsavedContactChanges = true

        store.selectContact(secondContactId)

        XCTAssertEqual(store.selectedContactId, firstContactId)
        XCTAssertTrue(store.inspectorStore.isContactSelectionPending)
        var updatedContact = try XCTUnwrap(try dbManager.dbWriter.read { db in
            try Contact.fetchOne(db, key: firstContactId)
        })
        updatedContact.dossierSummary = "updated dossier"
        XCTAssertTrue(store.completePendingContactSelection(saveChanges: true, contact: updatedContact))

        XCTAssertEqual(store.selectedContactId, secondContactId)
        XCTAssertFalse(store.inspectorStore.isContactSelectionPending)
        XCTAssertFalse(store.inspectorStore.hasUnsavedContactChanges)
        let savedContact = try dbManager.dbWriter.read { db in
            try Contact.fetchOne(db, key: firstContactId)
        }
        XCTAssertEqual(savedContact?.dossierSummary, "updated dossier")
    }


    @MainActor
    func testContactSelectionCanDiscardUnsavedChangesAndDeselect() throws {
        let contactId = try XCTUnwrap(try makeStoreContact("Contact").id)
        let store = CRMStore(databaseManager: dbManager)
        store.selectContact(contactId)
        store.inspectorStore.hasUnsavedContactChanges = true

        store.selectContact(nil)

        XCTAssertEqual(store.selectedContactId, contactId)
        XCTAssertTrue(store.inspectorStore.isContactSelectionPending)
        XCTAssertTrue(store.completePendingContactSelection())

        XCTAssertNil(store.selectedContactId)
        XCTAssertFalse(store.inspectorStore.hasUnsavedContactChanges)
        let savedContact = try dbManager.dbWriter.read { db in
            try Contact.fetchOne(db, key: contactId)
        }
        XCTAssertNil(savedContact?.dossierSummary)
    }


    func testPendingListRefreshFlushesOnlyOnQueryOrExplicitRefresh() throws {
        let contactId = try XCTUnwrap(try makeStoreContact("Refresh Contact").id)
        let store = CRMStore(databaseManager: dbManager)
        store.selectContact(contactId)

        func queueListRefresh(_ content: String) {
            store.addInteraction(
                contactId: contactId,
                type: .note,
                content: content
            )
            XCTAssertTrue(store.hasPendingListRefresh)
        }

        var revision = store.contactListRevision
        queueListRefresh("Sidebar refresh")
        store.sidebarSelection = .upcomingBirthdays
        XCTAssertFalse(store.hasPendingListRefresh)
        XCTAssertGreaterThan(store.contactListRevision, revision)

        revision = store.contactListRevision
        store.sidebarSelection = .allContacts
        XCTAssertEqual(store.contactListRevision, revision)

        store.sortOption = store.sortOption == .name ? .createdAt : .name
        XCTAssertEqual(store.contactListRevision, revision)
        store.sortAscending.toggle()
        XCTAssertEqual(store.contactListRevision, revision)

        queueListRefresh("Sort refresh")
        store.sortOption = store.sortOption == .name ? .createdAt : .name
        XCTAssertFalse(store.hasPendingListRefresh)

        queueListRefresh("Ascending refresh")
        store.sortAscending.toggle()
        XCTAssertFalse(store.hasPendingListRefresh)

        queueListRefresh("Filter refresh")
        store.contactListQueryDidChange()
        XCTAssertFalse(store.hasPendingListRefresh)
        revision = store.contactListRevision
        store.contactListQueryDidChange()
        XCTAssertEqual(store.contactListRevision, revision)

        queueListRefresh("Explicit refresh")
        store.refreshAllContacts()
        XCTAssertFalse(store.hasPendingListRefresh)
    }

}
