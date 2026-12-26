import XCTest
import GRDB
@testable import AssKick

final class AssKickCoreTests: XCTestCase {
    private var dbManager: DatabaseManager!
    private var dedupService: DeduplicationService!

    override func setUpWithError() throws {
        try super.setUpWithError()
        dbManager = try DatabaseManager.inMemory()
        dedupService = DeduplicationService(databaseManager: dbManager)
    }

    override func tearDownWithError() throws {
        dedupService = nil
        dbManager = nil
        try super.tearDownWithError()
    }

    func testEventPastStatusUsesEndDateAndCalendarDay() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!

        let eventToday = Event(
            title: "Сегодня",
            eventType: .webinarMeeting,
            startsAt: Int64(Date().timeIntervalSince1970)
        )
        let eventYesterday = Event(
            title: "Вчера",
            eventType: .webinarMeeting,
            startsAt: Int64(yesterday.timeIntervalSince1970)
        )
        let eventEndingTomorrow = Event(
            title: "Продолжается",
            eventType: .webinarMeeting,
            startsAt: Int64(yesterday.timeIntervalSince1970),
            endsAt: Int64(tomorrow.timeIntervalSince1970)
        )

        XCTAssertFalse(eventToday.isPast)
        XCTAssertTrue(eventYesterday.isPast)
        XCTAssertFalse(eventEndingTomorrow.isPast)
    }

    // 1. Trigger normalization for @username and @ig_handle on insert and update
    func testHandleNormalizationTriggers() throws {
        let draft = ContactDraft(
            fullName: "Елена Смирнова",
            tgUsername: "  @@Elena_SM ",
            igHandle: "@Elena.Gram"
        )

        let result = try dedupService.saveOrMerge(draft: draft)
        guard case .created(let created) = result else {
            return XCTFail("Expected new contact to be created")
        }

        XCTAssertEqual(created.tgUsername, "elena_sm")
        XCTAssertEqual(created.igHandle, "elena.gram")

        var updated = created
        updated.tgUsername = "@NEW_Handle"
        updated.igHandle = "   "
        let reloaded = try dbManager.saveContact(updated)

        XCTAssertEqual(reloaded.tgUsername, "new_handle")
        XCTAssertNil(reloaded.igHandle)
    }

    func testSocialHandleNormalizerParsesSupportedProfilesAndRejectsShareLinks() throws {
        XCTAssertEqual(
            SocialHandleNormalizer.normalize("https://www.tiktok.com/@exicutive.chef/video/123?lang=en", for: .tiktok),
            "exicutive.chef"
        )
        XCTAssertEqual(SocialHandleNormalizer.normalize("@Chef.Name", for: .tiktok), "Chef.Name")
        XCTAssertNil(SocialHandleNormalizer.parseURL("https://vm.tiktok.com/abc123"))
        XCTAssertNil(SocialHandleNormalizer.parseURL("https://vt.tiktok.com/abc123"))
        XCTAssertNil(SocialHandleNormalizer.normalize("https://vm.tiktok.com/abc123", for: .tiktok))
        XCTAssertNil(SocialHandleNormalizer.normalize("https://vt.tiktok.com/abc123", for: .tiktok))
        XCTAssertEqual(SocialHandleNormalizer.parseURL("tiktok.com/@user")?.platform, .tiktok)

        XCTAssertEqual(SocialHandleNormalizer.normalize("https://www.linkedin.com/in/ivan-petrov/", for: .linkedin), "ivan-petrov")
        XCTAssertEqual(
            SocialHandleNormalizer.normalize("https://pl.linkedin.com/in/ivan-petrov/details/experience/?lipi=x", for: .linkedin),
            "ivan-petrov"
        )
        XCTAssertEqual(
            SocialHandleNormalizer.normalize("https://www.linkedin.com/company/acme-inc/", for: .linkedin),
            "company/acme-inc"
        )
        XCTAssertEqual(
            SocialHandleNormalizer.profileURL(for: .linkedin, handle: "company/acme-inc")?.absoluteString,
            "https://www.linkedin.com/company/acme-inc"
        )

        XCTAssertEqual(SocialHandleNormalizer.normalize("https://www.facebook.com/john.doe?mibextid=x", for: .facebook), "john.doe")
        XCTAssertEqual(SocialHandleNormalizer.normalize("https://m.facebook.com/john.doe/about", for: .facebook), "john.doe")
        XCTAssertEqual(
            SocialHandleNormalizer.normalize("https://www.facebook.com/profile.php?id=1000123456789&ref=share", for: .facebook),
            "profile.php?id=1000123456789"
        )
        XCTAssertEqual(SocialHandleNormalizer.normalize("fb.com/john.doe", for: .facebook), "john.doe")
        XCTAssertNil(SocialHandleNormalizer.normalize("https://www.facebook.com/share/abc", for: .facebook))
        XCTAssertEqual(SocialHandleNormalizer.displayHandle(for: .facebook, handle: "profile.php?id=12345"), "id:12345")
        XCTAssertEqual(
            SocialHandleNormalizer.profileURL(for: .facebook, handle: "http://m.facebook.com/john.doe")?.absoluteString,
            "http://m.facebook.com/john.doe"
        )

        XCTAssertEqual(SocialHandleNormalizer.normalize("https://t.me/SomeUser?start=1", for: .telegram), "someuser")
        XCTAssertEqual(SocialHandleNormalizer.normalize("@SomeUser", for: .telegram), "someuser")
        XCTAssertEqual(SocialHandleNormalizer.normalize("https://www.instagram.com/nastassia_iia/?igsh=x", for: .instagram), "nastassia_iia")
        XCTAssertEqual(SocialHandleNormalizer.normalize("@nastassia_iia", for: .instagram), "nastassia_iia")
        XCTAssertNil(SocialHandleNormalizer.normalize("https://instagram.com/reel/abc", for: .instagram))
        XCTAssertNil(SocialHandleNormalizer.normalize("https://instagram.com/p/abc", for: .instagram))
        XCTAssertNil(SocialHandleNormalizer.normalize("https://example.com/user", for: .tiktok))
        XCTAssertNil(SocialHandleNormalizer.normalize("  ", for: .facebook))
    }

    func testSocialHandleMigrationAddsColumnsAndPreservesLegacyContactsInMemory() throws {
        let queue = try DatabaseQueue()
        try queue.write { db in
            let legacySchema = try SQLResourceLoader.loadSQL(named: "schema")
                .replacingOccurrences(of: "    tiktok_handle TEXT,\n", with: "")
                .replacingOccurrences(of: "    linkedin_handle TEXT,\n", with: "")
                .components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("PRAGMA JOURNAL_MODE") }
                .joined(separator: "\n")
            try db.execute(sql: legacySchema)
            try db.execute(
                sql: "INSERT INTO contacts (full_name, fb_url, created_at, updated_at) VALUES (?, ?, ?, ?)",
                arguments: ["Existing contact", "https://facebook.com/old.handle", 1, 1]
            )
        }

        let migratedManager = try DatabaseManager(dbWriter: queue)
        try migratedManager.dbWriter.read { db in
            let columns = try db.columns(in: "contacts").map(\.name)
            XCTAssertTrue(columns.contains("tiktok_handle"))
            XCTAssertTrue(columns.contains("linkedin_handle"))
            XCTAssertTrue(columns.contains("fb_url"))
            let contact = try Contact.fetchOne(db, key: 1)
            XCTAssertEqual(contact?.fullName, "Existing contact")
            XCTAssertEqual(contact?.fbUrl, "https://facebook.com/old.handle")
        }
    }

    @MainActor
    func testSocialHandleMutationDefersListRefreshAndUpdatesInspector() async throws {
        let contact = try makeStoreContact("Social Contact")
        let contactId = try XCTUnwrap(contact.id)
        let store = CRMStore(databaseManager: dbManager)
        store.selectContact(contactId)
        for _ in 0..<100 where store.inspectorStore.contact == nil {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let contactsBefore = store.allContacts
        let revisionBefore = store.contactListRevision

        XCTAssertTrue(store.setSocialHandle("https://www.tiktok.com/@clean.handle", for: .tiktok, to: contactId))
        XCTAssertEqual(store.inspectorStore.contact?.tiktokHandle, "clean.handle")
        XCTAssertEqual(store.allContacts, contactsBefore)
        XCTAssertEqual(store.contactListRevision, revisionBefore)
        XCTAssertTrue(store.hasPendingListRefresh)

        XCTAssertTrue(store.setSocialHandle(nil, for: .tiktok, to: contactId))
        XCTAssertNil(store.inspectorStore.contact?.tiktokHandle)
        XCTAssertEqual(store.contactListRevision, revisionBefore)
        XCTAssertTrue(store.hasPendingListRefresh)
    }

    // 2. Duplicate detection by last 9 phone digits (95% confidence) and auto-merge
    func testPhoneLastNineDigitsMatchAndAutoMerge() throws {
        let initialDraft = ContactDraft(
            fullName: "Дмитрий Петров",
            phone: "+48 500 111 222",
            city: "Варшава"
        )
        let firstResult = try dedupService.saveOrMerge(draft: initialDraft)
        guard case .created(let existing) = firstResult else {
            return XCTFail("Expected initial contact creation")
        }

        let incomingDraft = ContactDraft(
            fullName: "Дима",
            phone: "500-111-222",
            tgUsername: "@dima_p",
            dossierSummary: "Познакомились на конференции"
        )

        let matches = try dedupService.findMatches(for: incomingDraft)
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches.first?.contact.id, existing.id)
        XCTAssertEqual(matches.first?.confidence, 95)
        XCTAssertTrue(matches.first?.matchReasons.contains("phone_match") == true)

        let mergeResult = try dedupService.saveOrMerge(draft: incomingDraft)
        guard case .merged(let merged, let confidence, _) = mergeResult else {
            return XCTFail("Expected auto-merge for confidence >= 90")
        }

        XCTAssertEqual(merged.id, existing.id)
        XCTAssertEqual(confidence, 95)
        XCTAssertEqual(merged.fullName, "Дмитрий Петров")
        XCTAssertEqual(merged.city, "Варшава")
        XCTAssertEqual(merged.tgUsername, "dima_p")
        XCTAssertEqual(merged.dossierSummary, "Познакомились на конференции")

        let contactCount = try dbManager.dbWriter.read { db in
            try Contact.fetchCount(db)
        }
        XCTAssertEqual(contactCount, 1)
    }

    // 3. Fuzzy name match via FTS5 (60% confidence -> needs confirmation, forceCreate creates new)
    func testFTS5NameMatchNeedsConfirmation() throws {
        _ = try dedupService.saveOrMerge(
            draft: ContactDraft(
                fullName: "Анна Ковалёва",
                countryCode: "PL",
                city: "Краков"
            )
        )

        let similarDraft = ContactDraft(fullName: "Анна Ковалёва")
        let matches = try dedupService.findMatches(for: similarDraft)
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches.first?.confidence, 60)
        XCTAssertTrue(matches.first?.matchReasons.contains("name_similar") == true)

        let pendingResult = try dedupService.saveOrMerge(draft: similarDraft, forceCreate: false)
        guard case .needsConfirmation(let candidates) = pendingResult else {
            return XCTFail("Expected needsConfirmation for 60% confidence match")
        }
        XCTAssertEqual(candidates.count, 1)

        let forcedResult = try dedupService.saveOrMerge(draft: similarDraft, forceCreate: true)
        guard case .created = forcedResult else {
            return XCTFail("Expected forceCreate to insert a second contact")
        }

        let totalContacts = try dbManager.dbWriter.read { db in
            try Contact.fetchCount(db)
        }
        XCTAssertEqual(totalContacts, 2)
    }

    // 4. Interaction external_hash idempotency and FTS5 sync
    func testInteractionExternalHashIdempotencyAndFTSSync() throws {
        guard case .created(let contact) = try dedupService.saveOrMerge(
            draft: ContactDraft(fullName: "Иван Соколов")
        ), let contactId = contact.id else {
            return XCTFail("Failed to create contact")
        }

        let interaction = Interaction(
            contactId: contactId,
            source: "telegram",
            type: "message_in",
            content: "Интересует программа детокс",
            happenedAt: 1_700_000_000,
            isMeaningfulTouch: true,
            externalHash: "tg_msg_998877"
        )

        let firstInsert = try dbManager.recordInteraction(interaction)
        XCTAssertTrue(firstInsert.inserted)

        let duplicateInsert = try dbManager.recordInteraction(interaction)
        XCTAssertFalse(duplicateInsert.inserted)

        let (interactionCount, lastTouch, matchedIDs) = try dbManager.dbWriter.read { db -> (Int, Int64?, [Int64]) in
            let count = try Interaction.fetchCount(db)
            let updatedContact = try Contact.fetchOne(db, key: contactId)
            let ftsIDs = try dbManager.searchContactIDs(query: "детокс", in: db)
            return (count, updatedContact?.lastInteractionAt, ftsIDs)
        }

        XCTAssertEqual(interactionCount, 1)
        XCTAssertEqual(lastTouch, 1_700_000_000)
        XCTAssertEqual(matchedIDs, [contactId])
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
        store.addPhone("+1 415 555 0136", to: contactId)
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
               store.inspectorStore.phones.count == 1,
               store.inspectorStore.reminders.count == 1 {
                break
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(store.inspectorStore.contact?.relationshipLevel, .goodContact)
        XCTAssertEqual(store.inspectorStore.contact?.stage, .warming)
        XCTAssertEqual(store.inspectorStore.contact?.dossierSummary, "Updated dossier")
        XCTAssertEqual(store.inspectorStore.phones.count, 1)
        XCTAssertEqual(store.inspectorStore.reminders.count, 1)

        let (savedContact, phoneCount, reminderCount) = try await dbManager.dbWriter.read { db in
            (
                try Contact.fetchOne(db, key: contactId),
                try ContactPhone.fetchCount(db),
                try Reminder.fetchCount(db)
            )
        }
        XCTAssertEqual(savedContact?.relationshipLevel, .goodContact)
        XCTAssertEqual(savedContact?.stage, .warming)
        XCTAssertEqual(savedContact?.dossierSummary, "Updated dossier")
        XCTAssertEqual(phoneCount, 1)
        XCTAssertEqual(reminderCount, 1)

        let phone = try XCTUnwrap(store.inspectorStore.phones.first)
        store.deletePhone(phone)
        XCTAssertEqual(store.allContacts, contactsBefore)
        XCTAssertEqual(store.contactListRevision, revisionBefore)
        XCTAssertTrue(store.hasPendingListRefresh)
        for _ in 0..<100 where !store.inspectorStore.phones.isEmpty ||
                store.inspectorStore.reminders.count != 1 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(store.inspectorStore.phones.isEmpty)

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
        updatedContact.igHandle = "updated_handle"
        XCTAssertTrue(store.completePendingContactSelection(saveChanges: true, contact: updatedContact))

        XCTAssertEqual(store.selectedContactId, secondContactId)
        XCTAssertFalse(store.inspectorStore.isContactSelectionPending)
        XCTAssertFalse(store.inspectorStore.hasUnsavedContactChanges)
        let savedContact = try dbManager.dbWriter.read { db in
            try Contact.fetchOne(db, key: firstContactId)
        }
        XCTAssertEqual(savedContact?.igHandle, "updated_handle")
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
        XCTAssertNil(savedContact?.igHandle)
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

    // 5. Upcoming birthdays across New Year boundary (December -> January)
    func testUpcomingBirthdaysAcrossYearBoundary() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        _ = try dedupService.saveOrMerge(draft: ContactDraft(
            fullName: "Январский Именинник",
            birthDay: 5,
            birthMonth: 1,
            birthYear: 1990
        ))
        _ = try dedupService.saveOrMerge(draft: ContactDraft(
            fullName: "Новогодний Контакт",
            birthDay: 31,
            birthMonth: 12,
            birthYear: nil
        ))
        _ = try dedupService.saveOrMerge(draft: ContactDraft(
            fullName: "Далёкий Контакт",
            birthDay: 25,
            birthMonth: 1
        ))
        _ = try dedupService.saveOrMerge(draft: ContactDraft(
            fullName: "Прошедший Контакт",
            birthDay: 20,
            birthMonth: 12
        ))

        let dec26 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 10))!
        let upcoming = try dedupService.fetchUpcomingBirthdays(
            withinDays: 14,
            referenceDate: dec26,
            calendar: calendar
        )

        XCTAssertEqual(upcoming.map(\.contact.fullName), ["Новогодний Контакт", "Январский Именинник"])
        XCTAssertEqual(upcoming[0].daysUntil, 5)
        XCTAssertNil(upcoming[0].turningAge)
        XCTAssertEqual(upcoming[1].daysUntil, 10)
        XCTAssertEqual(upcoming[1].turningAge, 37)
    }

    // 6. RFC 5545 .ics calendar export generation
    func testCalendarICSExport() throws {
        let contact = Contact(
            id: 42,
            fullName: "Анна Ковалёва",
            tgUsername: "anna_k",
            countryCode: "PL",
            city: "Варшава",
            dossierSummary: "Интересует детокс; важный контакт"
        )
        let phone = ContactPhone(contactId: 42, phoneE164: "+48501234567", phoneDigits: "48501234567")
        let reminder = Reminder(id: 77, contactId: 42, dueAt: 1_797_350_400, title: "Позвонить по заказу")

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = try CalendarExportService.exportReminder(
            reminder,
            contact: contact,
            phones: [phone],
            directory: tempDir,
            openInCalendar: false
        )

        XCTAssertEqual(fileURL.lastPathComponent, "asskick_reminder_77.ics")
        let ics = try String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertTrue(ics.contains("BEGIN:VCALENDAR"))
        XCTAssertTrue(ics.contains("BEGIN:VEVENT"))
        XCTAssertTrue(ics.contains("SUMMARY:Позвонить по заказу — Анна Ковалёва"))
        XCTAssertTrue(ics.contains("TRIGGER:-PT15M"))
        XCTAssertTrue(ics.contains("BEGIN:VALARM"))
        XCTAssertTrue(ics.contains("+48501234567"))
        XCTAssertTrue(ics.contains("@anna_k"))
    }

    // 7. Demo data loading creates contacts, events, reminders, and interactions
    func testDemoDataLoading() throws {
        try DemoDataService.loadDemoData(into: dbManager)

        let (contactsCount, eventsCount, remindersCount) = try dbManager.dbWriter.read { db in
            (
                try Contact.fetchCount(db),
                try Event.fetchCount(db),
                try Reminder.fetchCount(db)
            )
        }

        XCTAssertGreaterThanOrEqual(contactsCount, 6)
        XCTAssertGreaterThanOrEqual(eventsCount, 2)
        XCTAssertGreaterThanOrEqual(remindersCount, 3)
    }

    // 8. Offer removal migration removes obsolete starter lists and preserves existing contacts
    func testSmartListsMigrationAndUpgradePreservesData() throws {
        let seededLists = try dbManager.dbWriter.read { db in
            try SmartList.order(Column("sort_order").asc).fetchAll(db)
        }
        XCTAssertTrue(seededLists.isEmpty)

        // Simulate upgrading an existing v1 database on disk
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let dbURL = tempDir.appendingPathComponent("asskick_v1.db")

        do {
            let pool = try DatabasePool(path: dbURL.path)
            var v1Migrator = DatabaseMigrator()
            v1Migrator.registerMigration("v1_initial_schema") { db in
                let rawSchema = try SQLResourceLoader.loadSQL(named: "schema")
                let executableSQL = rawSchema
                    .components(separatedBy: .newlines)
                    .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("PRAGMA JOURNAL_MODE") }
                    .joined(separator: "\n")
                try db.execute(sql: executableSQL)
            }
            try v1Migrator.migrate(pool)
            try pool.write { db in
                let now = Int64(Date().timeIntervalSince1970)
                try db.execute(
                    sql: "INSERT INTO contacts (full_name, created_at, updated_at) VALUES (?, ?, ?)",
                    arguments: ["Старый Контакт", now, now]
                )
            }
        }

        let upgradedManager = try DatabaseManager(url: dbURL)
        let (contacts, lists) = try upgradedManager.dbWriter.read { db in
            (try Contact.fetchAll(db), try SmartList.fetchAll(db))
        }
        XCTAssertEqual(contacts.map(\.fullName), ["Старый Контакт"])
        XCTAssertTrue(lists.isEmpty)
    }

    // 9. SQL validator blocks mutating keywords, multiple statements, and invalid result shapes
    func testSmartListSQLValidatorAndSafetyChecks() throws {
        let forbiddenQueries = [
            "DELETE FROM contacts",
            "DROP TABLE contacts",
            "INSERT INTO contacts (full_name, created_at, updated_at) VALUES ('x', 1, 1)",
            "UPDATE contacts SET full_name = 'hacked'",
            "ALTER TABLE contacts ADD COLUMN foo TEXT",
            "ATTACH DATABASE '/tmp/x.db' AS x",
            "PRAGMA table_info(contacts)",
            "SELECT id FROM contacts; DROP TABLE contacts;"
        ]

        for query in forbiddenQueries {
            XCTAssertThrowsError(try SmartListSQLService.validateAndNormalize(query), "Expected rejection for: \(query)") { error in
                guard let sqlError = error as? SmartListSQLError else {
                    return XCTFail("Unexpected error type: \(error)")
                }
                switch sqlError {
                case .forbiddenKeyword, .multipleStatements, .mustStartWithSelectOrWith:
                    break
                default:
                    XCTFail("Unexpected SmartListSQLError \(sqlError) for query: \(query)")
                }
            }
        }

        // Valid SELECT and WITH queries, comments, trailing semicolon, and keyword text inside string literals
        XCTAssertEqual(
            try SmartListSQLService.validateAndNormalize("-- comment\nSELECT id FROM contacts WHERE dossier_summary LIKE '%update%';"),
            "-- comment\nSELECT id FROM contacts WHERE dossier_summary LIKE '%update%'"
        )
        XCTAssertEqual(
            try SmartListSQLService.validateAndNormalize("WITH cte AS (SELECT contact_id FROM interactions) SELECT DISTINCT contact_id FROM cte"),
            "WITH cte AS (SELECT contact_id FROM interactions) SELECT DISTINCT contact_id FROM cte"
        )

        // Execution shape and syntax errors handled softly
        try dbManager.dbWriter.read { db in
            XCTAssertThrowsError(try SmartListSQLService.execute(sql: "SELECT id, full_name FROM contacts", in: db)) { error in
                XCTAssertEqual(error as? SmartListSQLError, .invalidColumnCount(2))
            }
            XCTAssertThrowsError(try SmartListSQLService.execute(sql: "SELECT nonexistent_column FROM contacts", in: db)) { error in
                guard case .sqliteError = error as? SmartListSQLError else {
                    return XCTFail("Expected sqliteError, got \(error)")
                }
            }
        }

        _ = try dedupService.saveOrMerge(draft: ContactDraft(fullName: "Тест Типа"))
        try dbManager.dbWriter.read { db in
            XCTAssertThrowsError(try SmartListSQLService.execute(sql: "SELECT full_name FROM contacts", in: db)) { error in
                XCTAssertEqual(error as? SmartListSQLError, .invalidColumnType)
            }
        }
    }

    // 10. Interaction JOIN execution, FTS5 intersection, CRMStore CRUD, and filter SQL generation
    func testSmartListJoinExecutionFTSAndFilterGeneration() throws {
        guard case .created(let anna) = try dedupService.saveOrMerge(
            draft: ContactDraft(fullName: "Анна Ковалёва", countryCode: "PL", city: "Варшава", stage: .warming, dossierSummary: "Любит детокс")
        ), let annaId = anna.id,
        case .created(let boris) = try dedupService.saveOrMerge(
            draft: ContactDraft(fullName: "Борис Волков", countryCode: "DE", city: "Берлин", stage: .pitched, dossierSummary: "Бизнес партнёр")
        ), let borisId = boris.id else {
            return XCTFail("Failed to create test contacts")
        }

        try dbManager.recordInteraction(Interaction(
            contactId: annaId,
            source: "manual",
            type: "note",
            content: "Детокс",
            happenedAt: 1,
            isMeaningfulTouch: false
        ))
        try dbManager.recordInteraction(Interaction(
            contactId: borisId,
            source: "manual",
            type: "note",
            content: "Бизнес",
            happenedAt: 2,
            isMeaningfulTouch: false
        ))

        // JOIN query over the interaction timeline + FTS5 combination
        let joinSQL = """
        SELECT DISTINCT c.id
        FROM contacts c
        JOIN interactions i ON i.contact_id = c.id
        WHERE i.content = 'Детокс'
        """
        let (joinIDs, ftsIDs) = try dbManager.dbWriter.read { db in
            (
                try SmartListSQLService.execute(sql: joinSQL, in: db),
                try dbManager.searchContactIDs(query: "детокс", in: db)
            )
        }
        XCTAssertEqual(joinIDs, [annaId])
        XCTAssertEqual(Set(joinIDs).intersection(ftsIDs), [annaId])

        // Funnel filters and combined filters
        let warmingSQL = SmartListSQLService.buildFilterSQL(stageFilter: .warming)
        let combinedSQL = SmartListSQLService.buildFilterSQL(
            searchText: "детокс",
            locationFilter: "Варшава",
            stageFilter: .warming,
            hideDoNotDisturb: true
        )
        let multipleStagesSQL = SmartListSQLService.buildFilterSQL(
            stageSelection: .subset([.value(.warming), .value(.pitched)])
        )
        let noStagesSQL = SmartListSQLService.buildFilterSQL(
            stageSelection: .subset([])
        )
        let multipleLocationsSQL = SmartListSQLService.buildFilterSQL(
            locationSelection: .subset([.value("PL, Варшава"), .value("DE, Берлин")])
        )
        let blankLocationSQL = SmartListSQLService.buildFilterSQL(
            locationSelection: .subset([.blank])
        )

        try dbManager.dbWriter.read { db in
            XCTAssertEqual(try SmartListSQLService.execute(sql: warmingSQL, in: db), [annaId])
            XCTAssertEqual(try SmartListSQLService.execute(sql: combinedSQL, in: db), [annaId])
            XCTAssertEqual(
                Set(try SmartListSQLService.execute(sql: multipleStagesSQL, in: db)),
                Set([annaId, borisId])
            )
            XCTAssertEqual(try SmartListSQLService.execute(sql: noStagesSQL, in: db), [])
            XCTAssertEqual(
                Set(try SmartListSQLService.execute(sql: multipleLocationsSQL, in: db)),
                Set([annaId, borisId])
            )
            XCTAssertEqual(try SmartListSQLService.execute(sql: blankLocationSQL, in: db), [])
        }

        // CRMStore validation and creation
        let store = CRMStore(databaseManager: dbManager)
        XCTAssertThrowsError(try store.createSmartList(title: "Опасный", icon: "star", sqlQuery: "DROP TABLE contacts"))
        let createdList = try store.createSmartList(title: "Позитив Варшава", icon: "star", sqlQuery: combinedSQL)
        XCTAssertNotNil(createdList.id)
        XCTAssertEqual(try store.previewSmartListSQL(createdList.sqlQuery), [annaId])
    }

    func testContactListCacheSearchAndNameReindexing() throws {
        guard case .created(var contact) = try dedupService.saveOrMerge(
            draft: ContactDraft(
                fullName: "Mila Oldname",
                countryCode: "PL",
                city: "Gdansk",
                dossierSummary: "Wind surfing"
            )
        ), let contactId = contact.id else {
            return XCTFail("Failed to create contact")
        }

        try dbManager.addPhone("+48 500 111 222", to: contactId)
        try dbManager.recordInteraction(Interaction(
            contactId: contactId,
            source: "manual",
            type: "note",
            content: "Project preview",
            happenedAt: 1,
            isMeaningfulTouch: false
        ))

        let store = CRMStore(databaseManager: dbManager)
        let cachedItem = try XCTUnwrap(store.contactListItem(id: contactId))
        XCTAssertTrue(cachedItem.matches(searchText: "MILA gdansk"))
        XCTAssertTrue(cachedItem.matches(searchText: "wind project"))
        XCTAssertTrue(cachedItem.matches(searchText: "48500111222"))
        XCTAssertTrue(cachedItem.matches(searchText: ""))
        XCTAssertFalse(cachedItem.matches(searchText: "mila nowhere"))

        contact.fullName = "Mila Newname"
        store.updateContact(contact)

        let updatedItem = try XCTUnwrap(store.contactListItem(id: contactId))
        XCTAssertEqual(updatedItem.displayName, "Mila Newname")
        XCTAssertTrue(updatedItem.matches(searchText: "newname gdansk"))
        XCTAssertFalse(updatedItem.matches(searchText: "oldname"))
        XCTAssertEqual(
            try dbManager.dbWriter.read { db in
                try dbManager.searchContactIDs(query: "Newname", in: db)
            },
            [contactId]
        )
        XCTAssertTrue(
            try dbManager.dbWriter.read { db in
                try dbManager.searchContactIDs(query: "Oldname", in: db).isEmpty
            }
        )

        try dbManager.dbWriter.write { db in
            try db.execute(sql: "DELETE FROM search_index")
        }
        try dbManager.rebuildFullSearchIndex()
        XCTAssertEqual(
            try dbManager.dbWriter.read { db in
                try dbManager.searchContactIDs(query: "preview", in: db)
            },
            [contactId]
        )
    }

    func testCrossScriptPhoneticNormalization() throws {
        let groups: [[String]] = [
            ["Галюк", "Haliuk", "Galyuk", "Galiuk"],
            ["Дзмітрый", "Dzmitry", "Dmitry"],
            ["Сяргей", "Siarhei", "Sergey"],
            ["Вольга", "Volha", "Olga"],
            ["Аляксандр", "Aliaksandr", "Aleksandr"],
            ["Богдан", "Bohdan", "Bogdan"],
            ["Сергій", "Serhii", "Serhiy", "Sergey"],
            ["Олександр", "Oleksandr", "Aleksandr", "Alexander"],
            ["Олена", "Olena", "Alena", "Elena"],
            ["Қайрат", "Qairat", "Kairat"],
            ["Қасым", "Qasym", "Qassym", "Kassym", "Kasym", "Kassym"],
            ["Жанар", "Janar", "Zhanar"],
            ["Әлия", "Aliya", "Äliya"],
            ["Нұрлан", "Nurlan", "Nūrlan"],
            ["Łukasz", "Lukasz", "Лукаш"],
            ["Wiktoria", "Viktoria", "Виктория"],
            ["Serhii", "Serhi"],
            ["Hanna", "Hana"],
            ["Asset", "Aset"],
            ["Erjan", "Yerzhan", "Ержан"]
        ]

        for group in groups {
            let commonKeys = group.map { name -> Set<String> in
                Set(SearchNormalizer.queryTokens(from: name))
            }
            let firstKey = commonKeys[0].first
            XCTAssertNotNil(firstKey, "No key generated for \(group[0])")
            for (index, name) in group.enumerated() {
                let indexed = SearchNormalizer.indexableText(from: name)
                for key in commonKeys[index] {
                    XCTAssertTrue(
                        indexed.split(separator: " ").map(String.init).contains(key),
                        "'\(name)' index '\(indexed)' does not contain key '\(key)'"
                    )
                }
            }
            if let firstKey {
                for name in group.dropFirst() {
                    let keys = Set(SearchNormalizer.queryTokens(from: name))
                    XCTAssertTrue(
                        keys.contains(firstKey),
                        "'\(group[0])' key '\(firstKey)' does not match '\(name)' keys \(keys)"
                    )
                }
            }
        }
    }

    func testCrossScriptSearchBlobAndFTSIndex() throws {
        guard case .created(let contact) = try dedupService.saveOrMerge(
            draft: ContactDraft(fullName: "Дзмітрый Сяргей")
        ), let contactId = contact.id else {
            return XCTFail("Failed to create contact")
        }

        let store = CRMStore(databaseManager: dbManager)
        let item = try XCTUnwrap(store.contactListItem(id: contactId))
        XCTAssertTrue(item.matches(searchText: "Dzmitry Sergey"))
        XCTAssertTrue(item.matches(searchText: "Dmitry Siarhei"))

        let ftsMatches = try dbManager.dbWriter.read { db in
            try dbManager.searchContactIDs(query: "Dzmitry Sergey", in: db)
        }
        XCTAssertEqual(ftsMatches, [contactId])

        guard case .created(let kazakh) = try dedupService.saveOrMerge(
            draft: ContactDraft(fullName: "Қасым Жанар")
        ), let kazakhId = kazakh.id else {
            return XCTFail("Failed to create Kazakh contact")
        }

        let kazakhStore = CRMStore(databaseManager: dbManager)
        let kazakhItem = try XCTUnwrap(kazakhStore.contactListItem(id: kazakhId))
        XCTAssertTrue(kazakhItem.matches(searchText: "Kasym Janar"))
        XCTAssertTrue(kazakhItem.matches(searchText: "Kassym Zhanar"))
    }

    func testPolishAndUkrainianCrossScriptSearch() throws {
        let names = [
            "Łukasz": ["Lukasz", "Лукаш"],
            "Bohdan": ["Богдан", "Bogdan"],
            "Olena": ["Олена", "Elena", "Alena"],
            "Oleksandr": ["Олександр", "Aleksandr", "Alexander"],
            "Wiktoria": ["Виктория", "Viktoria"]
        ]

        for (latin, variants) in names {
            let latinIndexed = SearchNormalizer.indexableText(from: latin)
            for variant in variants {
                let variantKeys = SearchNormalizer.queryTokens(from: variant)
                XCTAssertTrue(
                    variantKeys.contains { latinIndexed.split(separator: " ").map(String.init).contains($0) },
                    "'\(variant)' does not match '\(latin)'"
                )
            }
        }
    }

    func testContactSortingUsesRanksAndKeepsMissingDatesLast() throws {
        guard case .created(let alpha) = try dedupService.saveOrMerge(
            draft: ContactDraft(fullName: "Alpha", relationshipLevel: .unknown, stage: .new)
        ), let alphaId = alpha.id,
        case .created(let beta) = try dedupService.saveOrMerge(
            draft: ContactDraft(fullName: "Beta", relationshipLevel: .close, stage: .partner)
        ), let betaId = beta.id,
        case .created(let gamma) = try dedupService.saveOrMerge(
            draft: ContactDraft(fullName: "Gamma", relationshipLevel: .goodContact, stage: .client)
        ), let gammaId = gamma.id else {
            return XCTFail("Failed to create sorting test contacts")
        }

        try dbManager.recordInteraction(Interaction(
            contactId: betaId,
            source: "manual",
            type: InteractionType.meeting.rawValue,
            content: "Recent",
            happenedAt: 200,
            isMeaningfulTouch: true
        ))
        try dbManager.recordInteraction(Interaction(
            contactId: gammaId,
            source: "manual",
            type: InteractionType.meeting.rawValue,
            content: "Older",
            happenedAt: 100,
            isMeaningfulTouch: true
        ))
        var reminder = Reminder(
                contactId: betaId,
                dueAt: 50,
                title: "Следующая задача"
        )
        try dbManager.dbWriter.write { db in
            try reminder.insert(db)
        }

        let items = try dbManager.dbWriter.read { db in
            try dbManager.fetchContactListItems(in: db)
        }
        let stageSorted = CRMStore.sortedContacts(items, option: .stage, ascending: false)
        XCTAssertEqual(stageSorted.map(\.id), [betaId, gammaId, alphaId])

        let relationshipSorted = CRMStore.sortedContacts(items, option: .relationship, ascending: false)
        XCTAssertEqual(relationshipSorted.map(\.id), [betaId, gammaId, alphaId])

        let lastTouchDescending = CRMStore.sortedContacts(items, option: .lastTouch, ascending: false)
        XCTAssertEqual(lastTouchDescending.map(\.id), [betaId, gammaId, alphaId])

        let lastTouchAscending = CRMStore.sortedContacts(items, option: .lastTouch, ascending: true)
        XCTAssertEqual(lastTouchAscending.map(\.id), [gammaId, betaId, alphaId])

        let nextReminderAscending = CRMStore.sortedContacts(items, option: .nextReminder, ascending: true)
        XCTAssertEqual(nextReminderAscending.map(\.id), [betaId, alphaId, gammaId])
    }

    func testOffersMigrationPreservesContactsAndInteractions() throws {
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("AssKick-migration-\(UUID().uuidString).sqlite")
        defer {
            try? FileManager.default.removeItem(at: databaseURL)
            try? FileManager.default.removeItem(atPath: databaseURL.path + "-wal")
            try? FileManager.default.removeItem(atPath: databaseURL.path + "-shm")
        }

        do {
            let legacyDatabase = try DatabaseQueue(path: databaseURL.path)
            try legacyDatabase.write { db in
                let rawSchema = try SQLResourceLoader.loadSQL(named: "schema")
                let executableSQL = rawSchema
                    .components(separatedBy: .newlines)
                    .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("PRAGMA JOURNAL_MODE") }
                    .joined(separator: "\n")
                try db.execute(sql: executableSQL)
                try db.execute(sql: """
                CREATE TABLE offers (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
                    offered_at INTEGER NOT NULL,
                    topic TEXT NOT NULL,
                    reaction TEXT NOT NULL DEFAULT 'neutral',
                    note TEXT
                )
                """)
                try db.execute(
                    sql: "INSERT INTO contacts (full_name, created_at, updated_at) VALUES ('Сохранённый контакт', 1, 1)"
                )
                try db.execute(
                    sql: "INSERT INTO interactions (contact_id, source, type, content, happened_at) VALUES (1, 'manual', 'note', 'Сохранённое касание', 2)"
                )
                try db.execute(
                    sql: "INSERT INTO offers (contact_id, offered_at, topic) VALUES (1, 3, 'Старое предложение')"
                )
            }
        }

        let migratedDatabase = try DatabaseManager(url: databaseURL)
        try migratedDatabase.dbWriter.read { db in
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'offers'"), 0)
            XCTAssertEqual(try Contact.fetchCount(db), 1)
            XCTAssertEqual(try Interaction.fetchCount(db), 1)
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT content FROM interactions"), "Сохранённое касание")
        }
    }

    func testContactStagesV2MigrationPreservesDataAndConstraints() throws {
        let databaseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("AssKick-stages-v2-\(UUID().uuidString).sqlite")
        defer {
            try? FileManager.default.removeItem(at: databaseURL)
            try? FileManager.default.removeItem(atPath: databaseURL.path + "-wal")
            try? FileManager.default.removeItem(atPath: databaseURL.path + "-shm")
        }

        do {
            let legacyDatabase = try DatabaseQueue(path: databaseURL.path)
            try legacyDatabase.write { db in
                try db.execute(sql: """
                PRAGMA foreign_keys = ON;

                CREATE TABLE grdb_migrations (
                    identifier TEXT NOT NULL PRIMARY KEY
                );

                CREATE TABLE contacts (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    full_name TEXT NOT NULL,
                    tg_username TEXT,
                    tg_id TEXT,
                    wa_jid TEXT,
                    ig_handle TEXT,
                    fb_url TEXT,
                    cc_club_id TEXT,
                    cc_registered INTEGER NOT NULL DEFAULT 0,
                    cc_upline_id TEXT,
                    birth_day INTEGER CHECK (birth_day BETWEEN 1 AND 31),
                    birth_month INTEGER CHECK (birth_month BETWEEN 1 AND 12),
                    birth_year INTEGER,
                    country_code TEXT,
                    city TEXT,
                    dossier_summary TEXT,
                    relationship_level TEXT NOT NULL DEFAULT 'unknown'
                        CHECK (relationship_level IN ('unknown', 'acquaintance', 'good_contact', 'close')),
                    stage TEXT NOT NULL DEFAULT 'new'
                        CHECK (stage IN ('new', 'warming', 'need_found', 'pitched', 'thinking', 'client', 'partner', 'paused')),
                    interest_product TEXT NOT NULL DEFAULT 'none'
                        CHECK (interest_product IN ('none', 'yes', 'no')),
                    interest_business TEXT NOT NULL DEFAULT 'none'
                        CHECK (interest_business IN ('none', 'yes', 'no')),
                    do_not_disturb INTEGER NOT NULL DEFAULT 0,
                    referred_by_contact_id INTEGER REFERENCES contacts(id) ON DELETE SET NULL,
                    extra_json TEXT NOT NULL DEFAULT '{}',
                    last_interaction_at INTEGER,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );

                ALTER TABLE contacts ADD COLUMN tiktok_handle TEXT;
                ALTER TABLE contacts ADD COLUMN linkedin_handle TEXT;

                CREATE INDEX idx_contacts_tg_username ON contacts(tg_username);
                CREATE INDEX idx_contacts_tg_id ON contacts(tg_id);
                CREATE INDEX idx_contacts_wa_jid ON contacts(wa_jid);
                CREATE INDEX idx_contacts_ig_handle ON contacts(ig_handle);
                CREATE INDEX idx_contacts_cc_club_id ON contacts(cc_club_id);
                CREATE INDEX idx_contacts_birthday ON contacts(birth_month, birth_day);
                CREATE INDEX idx_contacts_stage ON contacts(stage);

                CREATE TRIGGER trg_contacts_normalize_insert
                AFTER INSERT ON contacts
                BEGIN
                    UPDATE contacts
                    SET tg_username = NULLIF(LOWER(TRIM(LTRIM(NEW.tg_username, '@'))), ''),
                        ig_handle   = NULLIF(LOWER(TRIM(LTRIM(NEW.ig_handle, '@'))), '')
                    WHERE id = NEW.id;
                END;

                CREATE TRIGGER trg_contacts_normalize_update
                AFTER UPDATE OF tg_username, ig_handle ON contacts
                BEGIN
                    UPDATE contacts
                    SET tg_username = NULLIF(LOWER(TRIM(LTRIM(NEW.tg_username, '@'))), ''),
                        ig_handle   = NULLIF(LOWER(TRIM(LTRIM(NEW.ig_handle, '@'))), '')
                    WHERE id = NEW.id;
                END;

                CREATE TABLE contact_phones (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
                    phone_e164 TEXT NOT NULL UNIQUE,
                    phone_digits TEXT NOT NULL UNIQUE,
                    label TEXT DEFAULT 'mobile'
                );

                CREATE TABLE merge_suggestions (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    contact_id_a INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
                    contact_id_b INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
                    confidence INTEGER NOT NULL,
                    match_reason TEXT NOT NULL,
                    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'merged', 'dismissed')),
                    created_at INTEGER NOT NULL,
                    UNIQUE(contact_id_a, contact_id_b)
                );

                CREATE TABLE interactions (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
                    source TEXT NOT NULL,
                    type TEXT NOT NULL,
                    content TEXT NOT NULL,
                    happened_at INTEGER NOT NULL,
                    is_meaningful_touch INTEGER NOT NULL DEFAULT 1,
                    external_hash TEXT UNIQUE
                );

                CREATE TABLE events (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    title TEXT NOT NULL,
                    event_type TEXT NOT NULL CHECK (event_type IN ('webinar_meeting', 'marathon')),
                    format TEXT NOT NULL DEFAULT 'online' CHECK (format IN ('online', 'offline')),
                    country_code TEXT,
                    city TEXT,
                    starts_at INTEGER,
                    ends_at INTEGER,
                    description TEXT,
                    is_active INTEGER NOT NULL DEFAULT 1,
                    created_at INTEGER NOT NULL
                );

                CREATE TABLE event_participants (
                    event_id INTEGER NOT NULL REFERENCES events(id) ON DELETE CASCADE,
                    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
                    status TEXT NOT NULL DEFAULT 'candidate',
                    updated_at INTEGER NOT NULL,
                    PRIMARY KEY (event_id, contact_id)
                );

                CREATE TABLE reminders (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
                    due_at INTEGER NOT NULL,
                    title TEXT NOT NULL,
                    is_done INTEGER NOT NULL DEFAULT 0,
                    source TEXT NOT NULL DEFAULT 'manual',
                    created_at INTEGER NOT NULL
                );

                CREATE TABLE smart_lists (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    title TEXT NOT NULL,
                    icon TEXT NOT NULL DEFAULT 'line.3.horizontal.decrease.circle',
                    sql_query TEXT NOT NULL,
                    sort_order INTEGER NOT NULL DEFAULT 0,
                    created_at INTEGER NOT NULL
                );

                CREATE TABLE coral_orders (
                    order_id TEXT PRIMARY KEY,
                    contact_id INTEGER NOT NULL REFERENCES contacts(id) ON DELETE CASCADE,
                    member_id INTEGER NOT NULL,
                    period_month TEXT NOT NULL,
                    operating_day TEXT,
                    amount REAL NOT NULL DEFAULT 0,
                    currency TEXT NOT NULL DEFAULT '',
                    points REAL NOT NULL DEFAULT 0,
                    synced_at TEXT NOT NULL
                );

                CREATE TABLE coral_order_items (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    order_id TEXT NOT NULL REFERENCES coral_orders(order_id) ON DELETE CASCADE,
                    product_code TEXT,
                    product_name TEXT NOT NULL,
                    quantity REAL,
                    amount REAL,
                    points REAL
                );

                CREATE VIRTUAL TABLE search_index USING fts5(
                    entity_type UNINDEXED,
                    entity_id UNINDEXED,
                    contact_id UNINDEXED,
                    content
                );
                """)

                let priorMigrations = [
                    "v1_initial_schema",
                    "v2_smart_lists",
                    "v3_contact_detail_indexes",
                    "v4_drop_offers",
                    "v5_search_normalizer_rebuild",
                    "v6_event_end_date",
                    "v7_coral_orders",
                    "v8_social_handles"
                ]
                for id in priorMigrations {
                    try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES (?)", arguments: [id])
                }

                // Verify legacy column order truly puts tiktok_handle and linkedin_handle at the end.
                let legacyCols = try db.columns(in: "contacts").map(\.name)
                XCTAssertEqual(legacyCols.suffix(2), ["tiktok_handle", "linkedin_handle"])

                let seedContacts: [(Int64, String, String, Int, Int64?, String, String)] = [
                    (1, "New Contact", "new", 0, nil, "tt_new", "li_new"),
                    (2, "Warming Contact", "warming", 0, 1, "tt_warm", "li_warm"),
                    (3, "Need Found Contact", "need_found", 0, 2, "tt_need", "li_need"),
                    (4, "Pitched Contact", "pitched", 0, 1, "tt_pitch", "li_pitch"),
                    (5, "Thinking Contact", "thinking", 0, 4, "tt_think", "li_think"),
                    (6, "Client Contact", "client", 0, 5, "tt_client", "li_client"),
                    (7, "Partner Contact", "partner", 0, 6, "tt_partner", "li_partner"),
                    (8, "Paused Active", "paused", 0, 4, "tt_paused0", "li_paused0"),
                    (9, "Paused DND", "paused", 1, 7, "tt_paused1", "li_paused1")
                ]

                for (id, name, stage, dnd, refId, tiktok, linkedin) in seedContacts {
                    try db.execute(
                        sql: """
                        INSERT INTO contacts (
                            id, full_name, tg_username, ig_handle, fb_url, cc_club_id, cc_registered, cc_upline_id,
                            birth_day, birth_month, birth_year, country_code, city, dossier_summary,
                            relationship_level, stage, interest_product, interest_business, do_not_disturb,
                            referred_by_contact_id, extra_json, last_interaction_at, created_at, updated_at,
                            tiktok_handle, linkedin_handle
                        )
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        arguments: [
                            id, name, "tg_\(id)", "ig_\(id)", "https://fb.example/\(id)", "CC\(id)", 1, "UP\(id)",
                            10, 5, 1990, "PL", "Warsaw", "Dossier \(id)",
                            "good_contact", stage, "yes", "none", dnd,
                            refId, "{\"k\":\(id)}", 100 + id, 1000 + id, 2000 + id,
                            tiktok, linkedin
                        ]
                    )
                }

                try db.execute(sql: "INSERT INTO contact_phones (contact_id, phone_e164, phone_digits) VALUES (5, '+48500111222', '48500111222')")
                try db.execute(sql: "INSERT INTO merge_suggestions (contact_id_a, contact_id_b, confidence, match_reason, created_at) VALUES (5, 8, 60, 'name', 1000)")
                try db.execute(sql: "INSERT INTO interactions (contact_id, source, type, content, happened_at) VALUES (9, 'manual', 'note', 'Keep me', 1005)")
                try db.execute(sql: "INSERT INTO events (id, title, event_type, format, created_at) VALUES (1, 'Summit', 'webinar_meeting', 'online', 1000)")
                try db.execute(sql: "INSERT INTO event_participants (event_id, contact_id, status, updated_at) VALUES (1, 5, 'invited', 1010)")
                try db.execute(sql: "INSERT INTO reminders (contact_id, due_at, title, created_at) VALUES (8, 5000, 'Follow up', 1000)")
                try db.execute(sql: "INSERT INTO coral_orders (order_id, contact_id, member_id, period_month, amount, currency, points, synced_at) VALUES ('ORD-1', 6, 12345, '2026-12', 99.5, 'EUR', 50.0, '2026-12-01T00:00:00Z')")
                try db.execute(sql: "INSERT INTO coral_order_items (order_id, product_code, product_name, quantity, amount, points) VALUES ('ORD-1', 'P-1', 'Coral Mine', 2, 40.0, 20.0)")
            }
        }

        let migratedDatabase = try DatabaseManager(url: databaseURL)
        try migratedDatabase.dbWriter.read { db in
            // Foreign key integrity across all tables including self-FK and coral_orders.
            let fkViolations = try Row.fetchAll(db, sql: "PRAGMA foreign_key_check")
            XCTAssertTrue(fkViolations.isEmpty, "Unexpected FK violations: \(fkViolations)")

            let expected: [(Int64, String, Int, Int64?, String, String, String)] = [
                (1, "new", 0, nil, "tt_new", "li_new", "Dossier 1"),
                (2, "warming", 0, 1, "tt_warm", "li_warm", "Dossier 2"),
                (3, "need_found", 0, 2, "tt_need", "li_need", "Dossier 3"),
                (4, "pitched", 0, 1, "tt_pitch", "li_pitch", "Dossier 4"),
                (5, "pitched", 0, 4, "tt_think", "li_think", "Dossier 5"),
                (6, "client", 0, 5, "tt_client", "li_client", "Dossier 6"),
                (7, "partner", 0, 6, "tt_partner", "li_partner", "Dossier 7"),
                (8, "pitched", 0, 4, "tt_paused0", "li_paused0", "Dossier 8"),
                (9, "pitched", 1, 7, "tt_paused1", "li_paused1", "Dossier 9")
            ]

            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM contacts"), expected.count)
            for (id, stage, dnd, refId, tiktok, linkedin, dossier) in expected {
                let row = try XCTUnwrap(Row.fetchOne(db, sql: "SELECT * FROM contacts WHERE id = ?", arguments: [id]))
                XCTAssertEqual(row["stage"] as String?, stage)
                XCTAssertEqual(row["do_not_disturb"] as Int?, dnd)
                XCTAssertEqual(row["referred_by_contact_id"] as Int64?, refId)
                XCTAssertEqual(row["tiktok_handle"] as String?, tiktok)
                XCTAssertEqual(row["linkedin_handle"] as String?, linkedin)
                XCTAssertEqual(row["dossier_summary"] as String?, dossier)
                XCTAssertEqual(row["cc_club_id"] as String?, "CC\(id)")
                XCTAssertEqual(row["tg_username"] as String?, "tg_\(id)")
                XCTAssertEqual(row["ig_handle"] as String?, "ig_\(id)")
                XCTAssertEqual(row["country_code"] as String?, "PL")
                XCTAssertEqual(row["city"] as String?, "Warsaw")
                XCTAssertEqual(row["birth_day"] as Int?, 10)
                XCTAssertEqual(row["birth_month"] as Int?, 5)
                XCTAssertEqual(row["birth_year"] as Int?, 1990)
                XCTAssertEqual(row["relationship_level"] as String?, "good_contact")
                XCTAssertEqual(row["interest_product"] as String?, "yes")
                XCTAssertEqual(row["interest_business"] as String?, "none")
                XCTAssertEqual(row["extra_json"] as String?, "{\"k\":\(id)}")
                XCTAssertEqual(row["last_interaction_at"] as Int64?, 100 + id)
                XCTAssertEqual(row["created_at"] as Int64?, 1000 + id)
                XCTAssertEqual(row["updated_at"] as Int64?, 2000 + id)
            }

            // Related rows in every dependent table must remain intact.
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM contact_phones"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM merge_suggestions"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM interactions"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM event_participants"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM reminders"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM coral_orders"), 1)
            XCTAssertEqual(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM coral_order_items"), 1)

            // All 7 indexes and both normalization triggers must exist.
            let expectedIndexes: Set<String> = [
                "idx_contacts_tg_username",
                "idx_contacts_tg_id",
                "idx_contacts_wa_jid",
                "idx_contacts_ig_handle",
                "idx_contacts_cc_club_id",
                "idx_contacts_birthday",
                "idx_contacts_stage"
            ]
            let actualIndexes = Set(try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'contacts'"
            ))
            XCTAssertTrue(expectedIndexes.isSubset(of: actualIndexes), "Missing indexes: \(expectedIndexes.subtracting(actualIndexes))")

            let expectedTriggers: Set<String> = [
                "trg_contacts_normalize_insert",
                "trg_contacts_normalize_update"
            ]
            let actualTriggers = Set(try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE type = 'trigger' AND tbl_name = 'contacts'"
            ))
            XCTAssertEqual(actualTriggers, expectedTriggers)
        }

        // CHECK constraint and normalization trigger behavior after migration.
        try migratedDatabase.dbWriter.write { db in
            try db.execute(
                sql: "INSERT INTO contacts (id, full_name, tg_username, ig_handle, stage, created_at, updated_at) VALUES (100, 'Declined User', '@Name', '@InstaName', 'declined', 1, 1)"
            )
            let inserted = try XCTUnwrap(Row.fetchOne(db, sql: "SELECT stage, tg_username, ig_handle FROM contacts WHERE id = 100"))
            XCTAssertEqual(inserted["stage"] as String?, "declined")
            XCTAssertEqual(inserted["tg_username"] as String?, "name")
            XCTAssertEqual(inserted["ig_handle"] as String?, "instaname")

            try db.execute(
                sql: "UPDATE contacts SET tg_username = '@UpdatedHandle', ig_handle = '@UpdatedIG' WHERE id = 100"
            )
            let updated = try XCTUnwrap(Row.fetchOne(db, sql: "SELECT tg_username, ig_handle FROM contacts WHERE id = 100"))
            XCTAssertEqual(updated["tg_username"] as String?, "updatedhandle")
            XCTAssertEqual(updated["ig_handle"] as String?, "updatedig")

            XCTAssertThrowsError(try db.execute(
                sql: "INSERT INTO contacts (full_name, stage, created_at, updated_at) VALUES ('Bad Thinking', 'thinking', 1, 1)"
            ))
            XCTAssertThrowsError(try db.execute(
                sql: "INSERT INTO contacts (full_name, stage, created_at, updated_at) VALUES ('Bad Paused', 'paused', 1, 1)"
            ))
        }
    }

    func testDeclinedStageSQLFilteringAndSortOrder() throws {
        XCTAssertEqual(ContactStage.allCases.count, 7)
        XCTAssertEqual(ContactStage.declined.sortOrder, 0)
        XCTAssertEqual(ContactStage.declined.localizedTitle, "Отказ")
        XCTAssertEqual(ContactStage.warming.localizedTitle, "Прогрев")
        XCTAssertEqual(ContactStage.pitched.localizedTitle, "Предложение")

        guard case .created(let declined) = try dedupService.saveOrMerge(
            draft: ContactDraft(fullName: "Declined One", stage: .declined)
        ), let declinedId = declined.id,
        case .created(let warming) = try dedupService.saveOrMerge(
            draft: ContactDraft(fullName: "Warming One", stage: .warming)
        ), let warmingId = warming.id else {
            return XCTFail("Failed to create stage filter test contacts")
        }

        let singleSQL = SmartListSQLService.buildFilterSQL(stageFilter: .declined)
        let subsetSQL = SmartListSQLService.buildFilterSQL(stageSelection: .subset([.value(.declined)]))
        let multiSQL = SmartListSQLService.buildFilterSQL(stageSelection: .subset([.value(.declined), .value(.warming)]))

        try dbManager.dbWriter.read { db in
            XCTAssertEqual(try SmartListSQLService.execute(sql: singleSQL, in: db), [declinedId])
            XCTAssertEqual(try SmartListSQLService.execute(sql: subsetSQL, in: db), [declinedId])
            XCTAssertEqual(Set(try SmartListSQLService.execute(sql: multiSQL, in: db)), Set([declinedId, warmingId]))
        }
    }

    func testCountryCatalogSearchAndPhoneDetection() {
        XCTAssertEqual(CountryCatalog.entry(for: "BY")?.nameRU, "Беларусь")
        XCTAssertTrue(CountryCatalog.search("Польша").contains { $0.alpha2 == "PL" })
        XCTAssertTrue(CountryCatalog.search("Poland").contains { $0.alpha2 == "PL" })
        XCTAssertTrue(CountryCatalog.search("POL").contains { $0.alpha2 == "PL" })
        XCTAssertTrue(CountryCatalog.search("+48").contains { $0.alpha2 == "PL" })
        XCTAssertTrue(CountryCatalog.search("РБ").contains { $0.alpha2 == "BY" })
        XCTAssertTrue(CountryCatalog.search("США").contains { $0.alpha2 == "US" })
        XCTAssertTrue(CountryCatalog.search("UK").contains { $0.alpha2 == "GB" })
        XCTAssertTrue(CountryCatalog.search("ОАЭ").contains { $0.alpha2 == "AE" })
        XCTAssertEqual(CountryCatalog.normalize("POL"), "PL")
        XCTAssertEqual(CountryCatalog.normalize("Польша"), "PL")

        XCTAssertEqual(CountryCatalog.detectCountry(fromPhone: "+48 500 123 456"), "PL")
        XCTAssertEqual(CountryCatalog.detectCountry(fromPhone: "00375291234567"), "BY")
        XCTAssertEqual(CountryCatalog.detectCountry(fromPhone: "+1 212 555 0100"), "US")
        XCTAssertEqual(CountryCatalog.detectCountry(fromPhone: "+44 20 7946 0958"), "GB")
        XCTAssertNil(CountryCatalog.detectCountry(fromPhone: "+7"))
        XCTAssertEqual(CountryCatalog.detectCountry(fromPhone: "+7 701 123 4567"), "KZ")
        XCTAssertEqual(CountryCatalog.detectCountry(fromPhone: "+7 600 123 4567"), "KZ")
        XCTAssertEqual(CountryCatalog.detectCountry(fromPhone: "+7 916 123 4567"), "RU")
        XCTAssertNil(CountryCatalog.detectCountry(fromPhone: "500123456"))
    }

    func testCatalogRepeatedLookupsAreFast() {
        var start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<100 {
            _ = CountryCatalog.search("")
            _ = CountryCatalog.entry(for: "BY")
            _ = CountryCatalog.normalize("Польша")
        }
        let countryElapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        XCTAssertLessThan(countryElapsed, 100)

        start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<100 {
            _ = CityCatalog.search("", preferredCountry: nil, existingCities: [])
            _ = CityCatalog.displayName(for: "Krakow", countryCode: "PL")
            _ = CityCatalog.canonicalize("Kraków", countryCode: "PL")
        }
        let cityElapsed = (CFAbsoluteTimeGetCurrent() - start) * 1000
        XCTAssertLessThan(cityElapsed, 100)
    }

    func testCityCatalogCanonicalizationAndFallback() {
        for raw in ["Краков", "Krakow", "Kraków", "Cracow"] {
            XCTAssertEqual(CityCatalog.canonicalize(raw, countryCode: nil).city, "Krakow")
            XCTAssertEqual(CityCatalog.canonicalize(raw, countryCode: nil).country, "PL")
        }
        XCTAssertEqual(CityCatalog.canonicalize("Łódź", countryCode: nil).city, "Lodz")
        XCTAssertEqual(CityCatalog.canonicalize("Lodz", countryCode: nil).city, "Lodz")
        XCTAssertEqual(CityCatalog.canonicalize("Лодзь", countryCode: nil).city, "Lodz")

        XCTAssertEqual(CityCatalog.canonicalize("Brest", countryCode: "BY").country, "BY")
        XCTAssertEqual(CityCatalog.canonicalize("Brest", countryCode: "FR").country, "FR")
        XCTAssertNil(CityCatalog.canonicalize("Brest", countryCode: nil).country)
        XCTAssertEqual(CityCatalog.displayName(for: "Brest", countryCode: nil), "Brest")

        let unknown = "My Custom City"
        XCTAssertEqual(CityCatalog.canonicalize(unknown, countryCode: nil).city, unknown)
        XCTAssertEqual(CityCatalog.displayName(for: unknown, countryCode: nil), unknown)
    }

    @MainActor
    func testAddPhoneDetectsCountryAndPreservesExistingCountry() throws {
        let poland = try dbManager.saveContact(Contact(fullName: "Phone Poland"))
        let kazakhstan = try dbManager.saveContact(Contact(fullName: "Phone Kazakhstan"))
        let preserved = try dbManager.saveContact(Contact(fullName: "Preserve Belarus", countryCode: "BY"))
        let store = CRMStore(databaseManager: dbManager)

        store.addPhone("+48 500 123 456", to: try XCTUnwrap(poland.id))
        store.addPhone("+77 701 123 4567", to: try XCTUnwrap(kazakhstan.id))
        store.addPhone("+48 500 123 456", to: try XCTUnwrap(preserved.id))

        let saved = try dbManager.dbWriter.read { db in
            try Contact.fetchAll(db)
        }
        XCTAssertEqual(saved.first { $0.id == poland.id }?.countryCode, "PL")
        XCTAssertEqual(saved.first { $0.id == kazakhstan.id }?.countryCode, "KZ")
        XCTAssertEqual(saved.first { $0.id == preserved.id }?.countryCode, "BY")
    }

    private func makeStoreContact(_ name: String) throws -> Contact {
        try dbManager.saveContact(Contact(fullName: name))
    }
}
