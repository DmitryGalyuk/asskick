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

    @MainActor
    func testQuickCaptureStoresLinkedInInItsOwnField() throws {
        let store = CRMStore(databaseManager: dbManager)
        try store.saveQuickCapture(
            contactId: nil,
            newName: "LinkedIn Capture",
            handles: HudHandles(linkedin: "https://www.linkedin.com/in/ivan-petrov/", instagram: nil, telegram: nil, phone: nil),
            dossierFacts: nil,
            suggestedStage: nil,
            interactions: [],
            source: "manual"
        )

        let contact = try dbManager.dbWriter.read { db in
            try Contact.filter(Column("full_name") == "LinkedIn Capture").fetchOne(db)
        }
        XCTAssertEqual(contact?.linkedinHandle, "ivan-petrov")
        XCTAssertNil(contact?.fbUrl)
    }

    @MainActor
    func testQuickCaptureRejectsSocialLinksFromAnotherPlatform() {
        let store = CRMStore(databaseManager: dbManager)
        XCTAssertThrowsError(
            try store.saveQuickCapture(
                contactId: nil,
                newName: "Invalid Social Capture",
                handles: HudHandles(linkedin: "https://vm.tiktok.com/share", instagram: nil, telegram: nil, phone: nil),
                dossierFacts: nil,
                suggestedStage: nil,
                interactions: [],
                source: "manual"
            )
        )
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
    func testQuickCaptureDefersSelectedInteractionAndRefreshesOtherContactChanges() async throws {
        let contact = try makeStoreContact("Capture Contact")
        let contactId = try XCTUnwrap(contact.id)
        let store = CRMStore(databaseManager: dbManager)
        store.selectContact(contactId)
        let contactsBefore = store.allContacts
        let revisionBefore = store.contactListRevision

        try store.saveQuickCapture(
            contactId: contactId,
            newName: nil,
            handles: HudHandles(),
            dossierFacts: nil,
            suggestedStage: nil,
            interactions: [HudInteractionDraft(date: "2026-12-20", type: .messageIn, summary: "Captured interaction")],
            source: "manual"
        )

        XCTAssertEqual(store.allContacts, contactsBefore)
        XCTAssertEqual(store.contactListRevision, revisionBefore)
        XCTAssertTrue(store.hasPendingListRefresh)
        let interactionCount = try await dbManager.dbWriter.read { db in try Interaction.fetchCount(db) }
        XCTAssertEqual(interactionCount, 1)
        for _ in 0..<100 where store.inspectorStore.interactions.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(store.inspectorStore.interactions.count, 1)

        store.contactListQueryDidChange()
        let contactsBeforeFieldUpdate = store.allContacts
        let revisionBeforeFieldUpdate = store.contactListRevision
        try store.saveQuickCapture(
            contactId: contactId,
            newName: nil,
            handles: HudHandles(linkedin: nil, instagram: nil, telegram: "new_handle", phone: nil),
            dossierFacts: nil,
            suggestedStage: nil,
            interactions: [],
            source: "manual"
        )
        XCTAssertEqual(store.allContacts, contactsBeforeFieldUpdate)
        XCTAssertEqual(store.contactListRevision, revisionBeforeFieldUpdate)
        XCTAssertTrue(store.hasPendingListRefresh)
        for _ in 0..<100 where store.inspectorStore.contact?.tgUsername != "new_handle" {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(store.inspectorStore.contact?.tgUsername, "new_handle")

        store.contactListQueryDidChange()
        XCTAssertFalse(store.hasPendingListRefresh)
        XCTAssertTrue(try XCTUnwrap(store.contactListItem(id: contactId)).searchBlob.contains("new_handle"))
    }

    func testQuickCaptureNotesDoNotReplaceLastMeaningfulTouch() throws {
        let store = CRMStore(databaseManager: dbManager)
        try store.saveQuickCapture(
            contactId: nil,
            newName: "Quick Capture Contact",
            handles: HudHandles(),
            dossierFacts: nil,
            suggestedStage: nil,
            interactions: [
                HudInteractionDraft(date: "2026-12-21", type: .note, summary: "A note"),
                HudInteractionDraft(date: "2026-12-20", type: .meeting, summary: "A meeting")
            ],
            source: "manual"
        )

        let savedData = try dbManager.dbWriter.read { db -> (Contact?, [Interaction]) in
            let contact = try Contact.filter(Column("full_name") == "Quick Capture Contact").fetchOne(db)
            let interactions = try Interaction.fetchAll(db)
            return (contact, interactions)
        }
        let contact = try XCTUnwrap(savedData.0)
        let note = try XCTUnwrap(savedData.1.first { $0.type == InteractionType.note.rawValue })
        let meeting = try XCTUnwrap(savedData.1.first { $0.type == InteractionType.meeting.rawValue })

        XCTAssertFalse(note.isMeaningfulTouch)
        XCTAssertTrue(meeting.isMeaningfulTouch)
        XCTAssertGreaterThan(note.happenedAt, meeting.happenedAt)
        XCTAssertEqual(contact.lastInteractionAt, meeting.happenedAt)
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

    func testQuickCaptureRefreshesNewContactImmediately() throws {
        let store = CRMStore(databaseManager: dbManager)

        try store.saveQuickCapture(
            contactId: nil,
            newName: "Created Contact",
            handles: HudHandles(),
            dossierFacts: nil,
            suggestedStage: nil,
            interactions: [],
            source: "manual"
        )

        XCTAssertEqual(store.allContacts.map(\.displayName), ["Created Contact"])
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
        store.sidebarSelection = .warmProduct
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
    func testQuickCaptureCountryDetectionAndExistingCountryPreserved() throws {
        let store = CRMStore(databaseManager: dbManager)
        try store.saveQuickCapture(
            contactId: nil,
            newName: "Phone Poland",
            handles: HudHandles(linkedin: nil, instagram: nil, telegram: nil, phone: "+48 500 123 456"),
            dossierFacts: nil,
            suggestedStage: nil,
            interactions: [],
            source: "manual"
        )
        let poland = try dbManager.dbWriter.read { db in
            try Contact.filter(Column("full_name") == "Phone Poland").fetchOne(db)
        }
        XCTAssertEqual(poland?.countryCode, "PL")

        try store.saveQuickCapture(
            contactId: nil,
            newName: "Phone Kazakhstan",
            handles: HudHandles(linkedin: nil, instagram: nil, telegram: nil, phone: "+77 701 123 4567"),
            dossierFacts: nil,
            suggestedStage: nil,
            interactions: [],
            source: "manual"
        )
        let kazakhstan = try dbManager.dbWriter.read { db in
            try Contact.filter(Column("full_name") == "Phone Kazakhstan").fetchOne(db)
        }
        XCTAssertEqual(kazakhstan?.countryCode, "KZ")

        let existing = try dbManager.saveContact(Contact(fullName: "Preserve Belarus", countryCode: "BY"))
        try store.saveQuickCapture(
            contactId: existing.id,
            newName: nil,
            handles: HudHandles(linkedin: nil, instagram: nil, telegram: nil, phone: "+48 500 123 456"),
            dossierFacts: nil,
            suggestedStage: nil,
            interactions: [],
            source: "manual"
        )
        let preserved = try dbManager.dbWriter.read { db in
            try Contact.fetchOne(db, key: existing.id!)
        }
        XCTAssertEqual(preserved?.countryCode, "BY")
    }

    private func makeStoreContact(_ name: String) throws -> Contact {
        try dbManager.saveContact(Contact(fullName: name))
    }
}
