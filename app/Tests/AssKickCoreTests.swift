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

    func testContactChannelsArePersistedWithNormalizedStrategies() throws {
        let channelTypes = try dbManager.dbWriter.read { db in try ContactChannelType.fetchAll(db) }
        let registry = ContactChannelRegistry(channelTypes: channelTypes)
        let telegramMeta = try XCTUnwrap(registry.meta(for: "telegram"))
        let instagramMeta = try XCTUnwrap(registry.meta(for: "instagram"))
        guard case .success(let telegram) = registry.strategy(for: "telegram")
            .parseManualHandle("  @@Elena_SM ", meta: telegramMeta),
              case .success(let instagram) = registry.strategy(for: "instagram")
            .parseManualHandle("@Elena.Gram", meta: instagramMeta) else {
            return XCTFail("Expected valid handles")
        }
        let draft = ContactDraft(
            fullName: "Елена Смирнова",
            channels: [telegram, instagram]
        )

        let result = try dedupService.saveOrMerge(draft: draft)
        guard case .created(let created) = result else {
            return XCTFail("Expected new contact to be created")
        }

        let contactId = try XCTUnwrap(created.id)
        let savedChannels = try dbManager.dbWriter.read { db in
            try ContactChannel.filter(Column("contact_id") == contactId).fetchAll(db)
        }
        XCTAssertEqual(savedChannels.first(where: { $0.typeCode == "telegram" })?.value, "elena_sm")
        XCTAssertEqual(savedChannels.first(where: { $0.typeCode == "instagram" })?.value, "elena.gram")
    }

    func testChannelRegistryRoutesURLsAndKeepsDottedHandlesAmbiguous() throws {
        let channelTypes = try dbManager.dbWriter.read { db in try ContactChannelType.fetchAll(db) }
        let registry = ContactChannelRegistry(channelTypes: channelTypes)
        XCTAssertEqual(registry.evaluate("https://www.instagram.com/Anna.Gram/"),
                       .channel(.init(typeCode: "instagram", value: "anna.gram")))
        XCTAssertEqual(registry.evaluate("ivan.petrov"), .ambiguous(["telegram","instagram","threads","youtube","tiktok","linkedin","facebook","link"]))
        XCTAssertEqual(registry.evaluate("@ivan.petrov"), .ambiguous(["telegram","instagram","threads","youtube","tiktok","linkedin","facebook"]))
        XCTAssertEqual(registry.evaluate("https://www.linkedin.com/company/acme/"),
                       .channel(.init(typeCode: "link", value: "https://www.linkedin.com/company/acme")))
        XCTAssertEqual(registry.evaluate("https://vm.tiktok.com/abc"), .error("Короткие ссылки TikTok не поддерживаются"))
    }

    func testChannelRegistryDoesNotMisclassifyNumericURLsAndHandlesAsPhone() throws {
        let channelTypes = try dbManager.dbWriter.read { db in try ContactChannelType.fetchAll(db) }
        let registry = ContactChannelRegistry(channelTypes: channelTypes)

        XCTAssertEqual(
            registry.evaluate("https://www.facebook.com/profile.php?id=100012345678901"),
            .channel(.init(typeCode: "facebook", value: "profile.php?id=100012345678901"))
        )
        XCTAssertEqual(
            registry.evaluate("https://wa.me/48500123456"),
            .channel(.init(typeCode: "whatsapp", value: "48500123456"))
        )
        XCTAssertEqual(
            registry.evaluate("viber://chat/?number=%2B48500123456"),
            .channel(.init(typeCode: "viber", value: "48500123456"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.youtube.com/watch?v=12345678901"),
            .channel(.init(typeCode: "youtube", value: "https://www.youtube.com/watch?v=12345678901"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.tiktok.com/@user/video/7123456789012345678"),
            .channel(.init(typeCode: "tiktok", value: "user"))
        )
        XCTAssertEqual(
            registry.evaluate("anna_19905"),
            .ambiguous(["telegram","instagram","threads","youtube","tiktok","linkedin","facebook"])
        )

        XCTAssertNil(Normalization.normalizePhone("anna_19905"))
        XCTAssertNil(Normalization.normalizePhone("https://wa.me/48500123456"))
        XCTAssertNil(Normalization.normalizePhone("viber://chat/?number=%2B48500123456"))
        XCTAssertNil(Normalization.normalizePhone("a@b12345.com"))
        XCTAssertEqual(Normalization.normalizePhone("+48 (500) 123-456")?.digits, "48500123456")
    }

    func testEmailRejectsDoubleAtAndEmptyLocalPart() throws {
        let channelTypes = try dbManager.dbWriter.read { db in try ContactChannelType.fetchAll(db) }
        let registry = ContactChannelRegistry(channelTypes: channelTypes)
        let emailMeta = try XCTUnwrap(registry.meta(for: "email"))

        if case .success = EmailChannelStrategy().parseAndNormalize("a@@example.com", meta: emailMeta) {
            XCTFail("Expected double-@ email to fail")
        }
        if case .success = EmailChannelStrategy().parseAndNormalize("@example.com", meta: emailMeta) {
            XCTFail("Expected empty local-part email to fail")
        }
        if case .channel(let input) = registry.evaluate("a@@example.com"), input.typeCode == "email" {
            XCTFail("Registry must not classify double-@ input as email")
        }
    }

    func testThreadsRejectsSubdomainSpoofing() throws {
        let channelTypes = try dbManager.dbWriter.read { db in try ContactChannelType.fetchAll(db) }
        let registry = ContactChannelRegistry(channelTypes: channelTypes)
        let threadsMeta = try XCTUnwrap(registry.meta(for: "threads"))

        XCTAssertEqual(
            registry.evaluate("https://threads.net/@anna"),
            .channel(.init(typeCode: "threads", value: "anna"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.threads.com/@anna"),
            .channel(.init(typeCode: "threads", value: "anna"))
        )
        XCTAssertEqual(
            registry.evaluate("https://threads.net.evil.com/@anna"),
            .channel(.init(typeCode: "link", value: "https://threads.net.evil.com/@anna"))
        )
        XCTAssertEqual(
            registry.evaluate("https://evil.threads.net/@anna"),
            .channel(.init(typeCode: "link", value: "https://evil.threads.net/@anna"))
        )
        if case .success = ThreadsChannelStrategy().parseAndNormalize("https://threads.net.evil.com/@anna", meta: threadsMeta) {
            XCTFail("Expected spoofed threads host to fail")
        }
        if case .success = ThreadsChannelStrategy().parseAndNormalize("https://evil.threads.net/@anna", meta: threadsMeta) {
            XCTFail("Expected unauthorized threads subdomain to fail")
        }
    }

    func testPhoneDerivedChipsHaveUniqueIDsAcrossMultiplePhones() {
        let strategy = PhoneChannelStrategy()
        let first = ContactChannel(contactId: 1, typeCode: "phone", value: "48500111222")
        let second = ContactChannel(contactId: 1, typeCode: "phone", value: "48500333444")

        let chips = [first, second].flatMap {
            strategy.derivedChips(from: $0, existingTypeCodes: [])
        }
        XCTAssertEqual(chips.count, 6)
        XCTAssertEqual(Set(chips.map(\.id)).count, 6)
    }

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
            channels: [NormalizedChannelInput(typeCode: "telegram", value: "dima_p")],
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
        let mergedChannels = try dbManager.dbWriter.read { db in
            try ContactChannel.filter(Column("contact_id") == existing.id!).fetchAll(db)
        }
        XCTAssertTrue(mergedChannels.contains(where: { $0.typeCode == "telegram" && $0.value == "dima_p" }))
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
            countryCode: "PL",
            city: "Варшава",
            dossierSummary: "Интересует детокс; важный контакт"
        )
        let phone = ContactChannel(contactId: 42, typeCode: "phone", value: "48501234567", isPrimary: true)
        let reminder = Reminder(id: 77, contactId: 42, dueAt: 1_797_350_400, title: "Позвонить по заказу")

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = try CalendarExportService.exportReminder(
            reminder,
            contact: contact,
            channels: [phone],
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
        XCTAssertTrue(ics.contains("Способ связи: phone — +48501234567"))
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

    // 8. SQL validator blocks mutating keywords, multiple statements, and invalid result shapes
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

        try dbManager.addChannel(
            NormalizedChannelInput(typeCode: "phone", value: "48500111222"),
            to: contactId
        )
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

        store.addChannel(NormalizedChannelInput(typeCode: "phone", value: "48500123456"), to: try XCTUnwrap(poland.id))
        store.addChannel(NormalizedChannelInput(typeCode: "phone", value: "77011234567"), to: try XCTUnwrap(kazakhstan.id))
        store.addChannel(NormalizedChannelInput(typeCode: "phone", value: "48500123456"), to: try XCTUnwrap(preserved.id))

        let saved = try dbManager.dbWriter.read { db in
            try Contact.fetchAll(db)
        }
        XCTAssertEqual(saved.first { $0.id == poland.id }?.countryCode, "PL")
        XCTAssertEqual(saved.first { $0.id == kazakhstan.id }?.countryCode, "KZ")
        XCTAssertEqual(saved.first { $0.id == preserved.id }?.countryCode, "BY")
    }

    func testFreshBootstrapCreatesSchemaSeedsEnumsAndRecordsVersion() throws {
        try dbManager.dbWriter.read { db in
            let tables = Set(try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE type = 'table'"
            ))
            let expectedTables: Set<String> = [
                "schema_migrations",
                "relationship_levels",
                "contact_stages",
                "interest_statuses",
                "merge_suggestion_statuses",
                "event_types",
                "event_formats",
                "participant_statuses",
                "interaction_sources",
                "interaction_types",
                "contacts",
                "contact_channels",
                "contact_channel_types",
                "merge_suggestions",
                "interactions",
                "events",
                "event_participants",
                "reminders",
                "smart_lists",
                "coral_orders",
                "coral_order_items",
                "search_index"
            ]
            XCTAssertTrue(expectedTables.isSubset(of: tables), "Missing tables: \(expectedTables.subtracting(tables))")

            let latestVersion = try String.fetchOne(
                db,
                sql: "SELECT identifier FROM schema_migrations ORDER BY id DESC LIMIT 1"
            )
            XCTAssertEqual(latestVersion, DatabaseManager.expectedSchemaVersion)

            let transactionalTables = ["contacts", "merge_suggestions", "events", "event_participants", "interactions"]
            for table in transactionalTables {
                let ddl = try String.fetchOne(
                    db,
                    sql: "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?",
                    arguments: [table]
                ) ?? ""
                XCTAssertFalse(ddl.uppercased().contains(" IN ('"), "Unexpected inline enum CHECK in \(table): \(ddl)")
            }
        }
    }

    func testSwiftEnumsMatchSeededLookupTables() throws {
        try dbManager.dbWriter.read { db in
            func codes(in table: String) throws -> Set<String> {
                Set(try String.fetchAll(db, sql: "SELECT code FROM \(table)"))
            }

            XCTAssertEqual(try codes(in: "relationship_levels"), Set(RelationshipLevel.allCases.map(\.rawValue)))
            XCTAssertEqual(try codes(in: "contact_stages"), Set(ContactStage.allCases.map(\.rawValue)))
            XCTAssertEqual(try codes(in: "interest_statuses"), Set(InterestStatus.allCases.map(\.rawValue)))
            XCTAssertEqual(try codes(in: "merge_suggestion_statuses"), Set(MergeSuggestionStatus.allCases.map(\.rawValue)))
            XCTAssertEqual(try codes(in: "event_types"), Set(EventType.allCases.map(\.rawValue)))
            XCTAssertEqual(try codes(in: "event_formats"), Set(EventFormat.allCases.map(\.rawValue)))
            XCTAssertEqual(try codes(in: "participant_statuses"), Set(ParticipantStatus.allCases.map(\.rawValue)))
            XCTAssertEqual(try codes(in: "interaction_sources"), Set(InteractionSource.allCases.map(\.rawValue)))
            XCTAssertEqual(try codes(in: "interaction_types"), Set(InteractionType.allCases.map(\.rawValue)))
        }
    }

    func testShortVersionTagExtraction() {
        XCTAssertEqual(DatabaseManager.shortVersionTag(for: "v10_enum_lookup_tables"), "v10")
        XCTAssertEqual(DatabaseManager.shortVersionTag(for: "v9_foo"), "v9")
        XCTAssertEqual(DatabaseManager.shortVersionTag(for: "v100"), "v100")
        XCTAssertNil(DatabaseManager.shortVersionTag(for: "10_enum"))
        XCTAssertNil(DatabaseManager.shortVersionTag(for: "v_invalid"))
        XCTAssertNil(DatabaseManager.shortVersionTag(for: "v10extra"))
        XCTAssertNil(DatabaseManager.shortVersionTag(for: ""))
    }

    func testResolveDatabaseURLSupportsDbFlagAndRejectsMissingValue() throws {
        let cwd = URL(fileURLWithPath: "/tmp/asskick-cwd", isDirectory: true)
        XCTAssertEqual(
            try DatabaseManager.resolveDatabaseURL(arguments: ["AssKick"], currentDirectoryURL: cwd),
            DatabaseManager.defaultDatabaseURL
        )
        XCTAssertEqual(
            try DatabaseManager.resolveDatabaseURL(arguments: ["AssKick", "--db", "/tmp/dev.db"], currentDirectoryURL: cwd).path,
            "/tmp/dev.db"
        )
        XCTAssertEqual(
            try DatabaseManager.resolveDatabaseURL(arguments: ["AssKick", "--db=/tmp/dev-eq.db"], currentDirectoryURL: cwd).path,
            "/tmp/dev-eq.db"
        )
        XCTAssertEqual(
            try DatabaseManager.resolveDatabaseURL(arguments: ["AssKick", "--db", "local/dev.db"], currentDirectoryURL: cwd).path,
            cwd.appendingPathComponent("local/dev.db").standardizedFileURL.path
        )
        let expandedHome = ("~/dev-asskick.db" as NSString).expandingTildeInPath
        XCTAssertEqual(
            try DatabaseManager.resolveDatabaseURL(arguments: ["AssKick", "--db", "~/dev-asskick.db"], currentDirectoryURL: cwd).path,
            URL(fileURLWithPath: expandedHome).standardizedFileURL.path
        )

        for badArgs in [
            ["AssKick", "--db"],
            ["AssKick", "--db", "   "],
            ["AssKick", "--db="],
            ["AssKick", "--db=  "]
        ] {
            XCTAssertThrowsError(try DatabaseManager.resolveDatabaseURL(arguments: badArgs, currentDirectoryURL: cwd)) { error in
                guard case AssKick.DatabaseError.invalidDatabaseArgument = error else {
                    return XCTFail("Expected invalidDatabaseArgument for \(badArgs), got \(error)")
                }
            }
        }

        XCTAssertFalse(dbManager.isCustomDatabase)
        let devDir = FileManager.default.temporaryDirectory.appendingPathComponent("asskick-custom-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: devDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: devDir) }
        let devDB = try DatabaseManager(url: devDir.appendingPathComponent("dev.db"))
        XCTAssertTrue(devDB.isCustomDatabase)
    }

    func testExistingDatabaseVersionMismatchThrowsWithoutModifyingData() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("asskick-mismatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Case 1: Legacy grdb_migrations database without schema_migrations.
        let legacyURL = tempDir.appendingPathComponent("legacy.db")
        do {
            let queue = try DatabaseQueue(path: legacyURL.path)
            try queue.write { db in
                try db.execute(sql: """
                    CREATE TABLE grdb_migrations (identifier TEXT PRIMARY KEY);
                    INSERT INTO grdb_migrations VALUES ('v9_contact_stages_v2');
                    CREATE TABLE contacts (id INTEGER PRIMARY KEY, full_name TEXT NOT NULL);
                    INSERT INTO contacts VALUES (1, 'Legacy Row');
                """)
            }
        }
        XCTAssertThrowsError(try DatabaseManager(url: legacyURL)) { error in
            guard case AssKick.DatabaseError.schemaVersionMismatch(let actual, let expected) = error else {
                return XCTFail("Expected schemaVersionMismatch, got \(error)")
            }
            XCTAssertEqual(actual, "grdb_migrations (legacy)")
            XCTAssertEqual(expected, DatabaseManager.expectedSchemaVersion)
        }
        let legacyCheck = try DatabaseQueue(path: legacyURL.path)
        XCTAssertEqual(try legacyCheck.read { db in try String.fetchOne(db, sql: "SELECT full_name FROM contacts WHERE id = 1") }, "Legacy Row")

        // Case 2: Outdated or future schema_migrations identifier.
        let outdatedURL = tempDir.appendingPathComponent("outdated.db")
        do {
            let queue = try DatabaseQueue(path: outdatedURL.path)
            try queue.write { db in
                try db.execute(sql: """
                    CREATE TABLE schema_migrations (id INTEGER PRIMARY KEY AUTOINCREMENT, identifier TEXT NOT NULL UNIQUE, applied_at INTEGER NOT NULL);
                    INSERT INTO schema_migrations (identifier, applied_at) VALUES ('v999_future', 1);
                    CREATE TABLE contacts (id INTEGER PRIMARY KEY, full_name TEXT NOT NULL);
                    INSERT INTO contacts VALUES (1, 'Preserved Row');
                """)
            }
        }
        XCTAssertThrowsError(try DatabaseManager(url: outdatedURL)) { error in
            guard case AssKick.DatabaseError.schemaVersionMismatch(let actual, let expected) = error else {
                return XCTFail("Expected schemaVersionMismatch, got \(error)")
            }
            XCTAssertEqual(actual, "v999_future")
            XCTAssertEqual(expected, DatabaseManager.expectedSchemaVersion)
        }
        let outdatedCheck = try DatabaseQueue(path: outdatedURL.path)
        XCTAssertEqual(try outdatedCheck.read { db in try String.fetchOne(db, sql: "SELECT full_name FROM contacts WHERE id = 1") }, "Preserved Row")
    }

    private func makeChannelRegistry() throws -> ContactChannelRegistry {
        let types = try dbManager.dbWriter.read { db in
            try ContactChannelType.filter(Column("is_active") == true).order(Column("sort_order").asc).fetchAll(db)
        }
        return ContactChannelRegistry(channelTypes: types)
    }

    func testChannelNormalizationSocialURLsAndHandles() throws {
        let registry = try makeChannelRegistry()

        // Telegram
        XCTAssertEqual(
            registry.evaluate("https://t.me/SomeUser?start=1"),
            .channel(NormalizedChannelInput(typeCode: "telegram", value: "someuser"))
        )
        let tgMeta = try XCTUnwrap(registry.meta(for: "telegram"))
        XCTAssertEqual(
            try registry.strategy(for: "telegram").parseManualHandle("@SomeUser", meta: tgMeta).get(),
            NormalizedChannelInput(typeCode: "telegram", value: "someuser")
        )

        // Instagram
        XCTAssertEqual(
            registry.evaluate("https://www.instagram.com/Jane.Doe/"),
            .channel(NormalizedChannelInput(typeCode: "instagram", value: "jane.doe"))
        )
        let igMeta = try XCTUnwrap(registry.meta(for: "instagram"))
        XCTAssertEqual(
            try registry.strategy(for: "instagram").parseManualHandle("@Jane.Doe", meta: igMeta).get(),
            NormalizedChannelInput(typeCode: "instagram", value: "jane.doe")
        )
        XCTAssertEqual(
            registry.evaluate("https://www.instagram.com/p/ABC123/"),
            .channel(NormalizedChannelInput(typeCode: "link", value: "https://www.instagram.com/p/ABC123"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.instagram.com/reel/XYZ789/"),
            .channel(NormalizedChannelInput(typeCode: "link", value: "https://www.instagram.com/reel/XYZ789"))
        )

        // TikTok
        XCTAssertEqual(
            registry.evaluate("https://www.tiktok.com/@Chef.Name/video/123?lang=en"),
            .channel(NormalizedChannelInput(typeCode: "tiktok", value: "chef.name"))
        )
        let ttMeta = try XCTUnwrap(registry.meta(for: "tiktok"))
        XCTAssertEqual(
            try registry.strategy(for: "tiktok").parseManualHandle("@Chef.Name", meta: ttMeta).get(),
            NormalizedChannelInput(typeCode: "tiktok", value: "chef.name")
        )
        if case .error(let msg) = registry.evaluate("https://vm.tiktok.com/ZM12345/") {
            XCTAssertTrue(msg.contains("TikTok"))
        } else {
            XCTFail("Expected explicit error for vm.tiktok.com")
        }
        if case .error(let msg) = registry.evaluate("https://vt.tiktok.com/ZS98765/") {
            XCTAssertTrue(msg.contains("TikTok"))
        } else {
            XCTFail("Expected explicit error for vt.tiktok.com")
        }

        // LinkedIn
        XCTAssertEqual(
            registry.evaluate("https://pl.linkedin.com/in/Jan-Kowalski/"),
            .channel(NormalizedChannelInput(typeCode: "linkedin", value: "jan-kowalski"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.linkedin.com/company/AcmeCorp/"),
            .channel(NormalizedChannelInput(typeCode: "link", value: "https://www.linkedin.com/company/AcmeCorp"))
        )

        // Facebook
        XCTAssertEqual(
            registry.evaluate("https://m.facebook.com/IvanPetrov"),
            .channel(NormalizedChannelInput(typeCode: "facebook", value: "ivanpetrov"))
        )
        XCTAssertEqual(
            registry.evaluate("https://fb.com/MariaS"),
            .channel(NormalizedChannelInput(typeCode: "facebook", value: "marias"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.facebook.com/profile.php?id=1000123456"),
            .channel(NormalizedChannelInput(typeCode: "facebook", value: "profile.php?id=1000123456"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.facebook.com/share/p/AbC123/"),
            .channel(NormalizedChannelInput(typeCode: "link", value: "https://www.facebook.com/share/p/AbC123"))
        )
    }

    func testChannelNewerTypesTemplateAndDottedPhones() throws {
        let registry = try makeChannelRegistry()

        // Threads
        XCTAssertEqual(
            registry.evaluate("https://www.threads.net/@SomeUser"),
            .channel(NormalizedChannelInput(typeCode: "threads", value: "someuser"))
        )
        XCTAssertEqual(
            registry.evaluate("https://threads.com/@OtherUser"),
            .channel(NormalizedChannelInput(typeCode: "threads", value: "otheruser"))
        )
        let threadsMeta = try XCTUnwrap(registry.meta(for: "threads"))
        XCTAssertEqual(
            try registry.strategy(for: "threads").parseManualHandle("@ThreadsHandle", meta: threadsMeta).get(),
            NormalizedChannelInput(typeCode: "threads", value: "threadshandle")
        )

        // YouTube
        let ytMeta = try XCTUnwrap(registry.meta(for: "youtube"))
        XCTAssertEqual(
            try registry.strategy(for: "youtube").parseManualHandle("@MyChannel", meta: ytMeta).get(),
            NormalizedChannelInput(typeCode: "youtube", value: "https://www.youtube.com/@mychannel")
        )
        XCTAssertEqual(
            registry.evaluate("https://www.youtube.com/@CoolCreator"),
            .channel(NormalizedChannelInput(typeCode: "youtube", value: "https://www.youtube.com/@CoolCreator"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.youtube.com/channel/UC_x5XG1OV2P6uZZ5FSM9Ttw"),
            .channel(NormalizedChannelInput(typeCode: "youtube", value: "https://www.youtube.com/channel/UC_x5XG1OV2P6uZZ5FSM9Ttw"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.youtube.com/c/SomeBrand"),
            .channel(NormalizedChannelInput(typeCode: "youtube", value: "https://www.youtube.com/c/SomeBrand"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.youtube.com/user/LegacyUser"),
            .channel(NormalizedChannelInput(typeCode: "youtube", value: "https://www.youtube.com/user/LegacyUser"))
        )
        XCTAssertEqual(
            registry.evaluate("https://youtu.be/dQw4w9WgXcQ?t=42"),
            .channel(NormalizedChannelInput(typeCode: "youtube", value: "https://youtu.be/dQw4w9WgXcQ?t=42"))
        )

        // WhatsApp & Viber
        XCTAssertEqual(
            registry.evaluate("https://wa.me/48501234567"),
            .channel(NormalizedChannelInput(typeCode: "whatsapp", value: "48501234567"))
        )
        XCTAssertEqual(
            registry.evaluate("https://api.whatsapp.com/send?phone=48501234567&text=Hi"),
            .channel(NormalizedChannelInput(typeCode: "whatsapp", value: "48501234567"))
        )
        XCTAssertEqual(
            registry.evaluate("viber://chat/?number=%2B48501234567"),
            .channel(NormalizedChannelInput(typeCode: "viber", value: "48501234567"))
        )

        // GenericLink
        XCTAssertEqual(
            registry.evaluate("https://Example.COM/PathCase?Foo=Bar"),
            .channel(NormalizedChannelInput(typeCode: "link", value: "https://example.com/PathCase?Foo=Bar"))
        )
        XCTAssertEqual(
            registry.evaluate("https://example.com/"),
            .channel(NormalizedChannelInput(typeCode: "link", value: "https://example.com"))
        )
        for bad in ["javascript:alert(1)", "file:///etc/passwd", "mailto:test@example.com", "data:text/plain,hi", "bareword"] {
            if bad == "bareword" {
                if case .ambiguous(let choices) = registry.evaluate(bad) {
                    XCTAssertFalse(choices.contains("link"))
                } else {
                    XCTFail("Expected ambiguous without link for \(bad)")
                }
            } else {
                let linkMeta = try XCTUnwrap(registry.meta(for: "link"))
                if case .success = registry.strategy(for: "link").parseAndNormalize(bad, meta: linkMeta) {
                    XCTFail("Expected GenericLink to reject \(bad)")
                }
            }
        }

        // TemplateChannelStrategy
        let customMeta = ContactChannelType(
            code: "vk_custom",
            title: "VK",
            icon: "link",
            urlTemplate: "https://example.com/u?id={value}",
            matchRegex: "^[a-z0-9._-]+$",
            sortOrder: 99,
            isActive: true
        )
        let templateStrategy = registry.strategy(for: "vk_custom")
        if case .success = templateStrategy.parseAndNormalize("Bad Space", meta: customMeta) {
            XCTFail("Expected regex rejection for invalid template value")
        }
        let encodedChannel = ContactChannel(contactId: 1, typeCode: "vk_custom", value: "a&b+c=d/e")
        XCTAssertEqual(
            templateStrategy.openURL(for: encodedChannel, meta: customMeta)?.absoluteString,
            "https://example.com/u?id=a%26b%2Bc%3Dd%2Fe"
        )
        let directURLChannel = ContactChannel(contactId: 1, typeCode: "vk_custom", value: "https://example.com/direct?x=1")
        XCTAssertEqual(
            templateStrategy.openURL(for: directURLChannel, meta: customMeta)?.absoluteString,
            "https://example.com/direct?x=1"
        )

        // Dotted phone vs dotted handle vs domain
        XCTAssertEqual(
            registry.evaluate("48.501.234.567"),
            .channel(NormalizedChannelInput(typeCode: "phone", value: "48501234567"))
        )
        XCTAssertNil(Normalization.normalizePhone("12.34.5"))
        XCTAssertNil(Normalization.normalizePhone("ivan.petrov"))
        XCTAssertNil(Normalization.normalizePhone("123.456.com"))
        if case .ambiguous(let choices) = registry.evaluate("ivan.petrov") {
            XCTAssertTrue(choices.contains("telegram"))
        } else {
            XCTFail("Expected ambiguous for dotted handle ivan.petrov")
        }
    }

    func testMessengerDeepLinksAndFallbackURLs() throws {
        let store = CRMStore(databaseManager: dbManager)
        let registry = store.channelRegistry

        let tgMeta = try XCTUnwrap(registry.meta(for: "telegram"))
        let waMeta = try XCTUnwrap(registry.meta(for: "whatsapp"))
        let viberMeta = try XCTUnwrap(registry.meta(for: "viber"))

        let tgStrategy = registry.strategy(for: "telegram")
        let waStrategy = registry.strategy(for: "whatsapp")
        let viberStrategy = registry.strategy(for: "viber")

        // Telegram handles
        for value in ["ivan", "@ivan"] {
            let channel = ContactChannel(contactId: 1, typeCode: "telegram", value: value)
            XCTAssertEqual(tgStrategy.openURL(for: channel, meta: tgMeta)?.absoluteString, "tg://resolve?domain=ivan")
            XCTAssertEqual(tgStrategy.fallbackOpenURL(for: channel, meta: tgMeta)?.absoluteString, "https://t.me/ivan")
            XCTAssertTrue(tgStrategy.commands(for: channel, meta: tgMeta).contains(where: { $0.id == "copyURL" }))
        }

        // Telegram phones
        for value in ["+48501234567", "48501234567"] {
            let channel = ContactChannel(contactId: 1, typeCode: "telegram", value: value)
            XCTAssertEqual(tgStrategy.openURL(for: channel, meta: tgMeta)?.absoluteString, "tg://resolve?phone=48501234567")
            XCTAssertEqual(tgStrategy.fallbackOpenURL(for: channel, meta: tgMeta)?.absoluteString, "https://t.me/+48501234567")
            XCTAssertTrue(tgStrategy.commands(for: channel, meta: tgMeta).contains(where: { $0.id == "copyURL" }))
        }

        // WhatsApp
        for value in ["48501234567", "+48501234567"] {
            let channel = ContactChannel(contactId: 1, typeCode: "whatsapp", value: value)
            XCTAssertEqual(waStrategy.openURL(for: channel, meta: waMeta)?.absoluteString, "whatsapp://send?phone=48501234567")
            XCTAssertEqual(waStrategy.fallbackOpenURL(for: channel, meta: waMeta)?.absoluteString, "https://wa.me/48501234567")
            XCTAssertTrue(waStrategy.commands(for: channel, meta: waMeta).contains(where: { $0.id == "copyURL" }))
        }

        // Viber (exact %2B encoding)
        for value in ["48501234567", "+48501234567"] {
            let channel = ContactChannel(contactId: 1, typeCode: "viber", value: value)
            XCTAssertEqual(viberStrategy.openURL(for: channel, meta: viberMeta)?.absoluteString, "viber://chat?number=%2B48501234567")
            XCTAssertNil(viberStrategy.fallbackOpenURL(for: channel, meta: viberMeta))
            XCTAssertTrue(viberStrategy.commands(for: channel, meta: viberMeta).contains(where: { $0.id == "copyURL" }))
        }

        // Legacy full URLs pass through openURL with nil fallback
        let tgLegacy = ContactChannel(contactId: 1, typeCode: "telegram", value: "https://t.me/legacy_user")
        XCTAssertEqual(tgStrategy.openURL(for: tgLegacy, meta: tgMeta)?.absoluteString, "https://t.me/legacy_user")
        XCTAssertNil(tgStrategy.fallbackOpenURL(for: tgLegacy, meta: tgMeta))

        let waLegacy = ContactChannel(contactId: 1, typeCode: "whatsapp", value: "https://wa.me/48501234567")
        XCTAssertEqual(waStrategy.openURL(for: waLegacy, meta: waMeta)?.absoluteString, "https://wa.me/48501234567")
        XCTAssertNil(waStrategy.fallbackOpenURL(for: waLegacy, meta: waMeta))

        let viberLegacy = ContactChannel(contactId: 1, typeCode: "viber", value: "http://example.com/viber")
        XCTAssertEqual(viberStrategy.openURL(for: viberLegacy, meta: viberMeta)?.absoluteString, "http://example.com/viber")
        XCTAssertNil(viberStrategy.fallbackOpenURL(for: viberLegacy, meta: viberMeta))

        // Empty / whitespace values return nil
        for empty in ["", "   \n\t  "] {
            let tgEmpty = ContactChannel(contactId: 1, typeCode: "telegram", value: empty)
            XCTAssertNil(tgStrategy.openURL(for: tgEmpty, meta: tgMeta))
            XCTAssertNil(tgStrategy.fallbackOpenURL(for: tgEmpty, meta: tgMeta))

            let waEmpty = ContactChannel(contactId: 1, typeCode: "whatsapp", value: empty)
            XCTAssertNil(waStrategy.openURL(for: waEmpty, meta: waMeta))
            XCTAssertNil(waStrategy.fallbackOpenURL(for: waEmpty, meta: waMeta))

            let viberEmpty = ContactChannel(contactId: 1, typeCode: "viber", value: empty)
            XCTAssertNil(viberStrategy.openURL(for: viberEmpty, meta: viberMeta))
            XCTAssertNil(viberStrategy.fallbackOpenURL(for: viberEmpty, meta: viberMeta))
        }

        // TemplateChannelStrategy remains unchanged with nil fallback
        let customMeta = ContactChannelType(
            code: "vk_custom",
            title: "VK",
            icon: "link",
            urlTemplate: "https://example.com/u?id={value}",
            matchRegex: nil,
            sortOrder: 99,
            isActive: true
        )
        let templateStrategy = registry.strategy(for: "vk_custom")
        let customChannel = ContactChannel(contactId: 1, typeCode: "vk_custom", value: "user1")
        XCTAssertEqual(templateStrategy.openURL(for: customChannel, meta: customMeta)?.absoluteString, "https://example.com/u?id=user1")
        XCTAssertNil(templateStrategy.fallbackOpenURL(for: customChannel, meta: customMeta))
    }

    func testPrimaryChannelSwitchingOrderingAndDeletePromotion() throws {
        let store = CRMStore(databaseManager: dbManager)
        let contact = try makeStoreContact("Тест Основной")
        let contactId = try XCTUnwrap(contact.id)

        XCTAssertTrue(store.addChannel(NormalizedChannelInput(typeCode: "email", value: "first@example.com"), to: contactId))
        XCTAssertTrue(store.addChannel(NormalizedChannelInput(typeCode: "phone", value: "48501234567"), to: contactId))
        XCTAssertTrue(store.addChannel(NormalizedChannelInput(typeCode: "telegram", value: "myhandle"), to: contactId))

        var channels = try dbManager.dbWriter.read { db in
            try dbManager.fetchChannels(for: contactId, in: db)
        }
        XCTAssertEqual(channels.count, 3)
        XCTAssertEqual(channels.filter(\.isPrimary).count, 1)
        XCTAssertEqual(channels.first?.typeCode, "email")
        XCTAssertEqual(channels.first?.isPrimary, true)

        // Phone has lower type sort_order than telegram, so without primary they follow type order
        let phone = try XCTUnwrap(channels.first(where: { $0.typeCode == "phone" }))
        let phoneId = try XCTUnwrap(phone.id)
        let tg = try XCTUnwrap(channels.first(where: { $0.typeCode == "telegram" }))

        // Commands: setPrimary only on non-primary channels
        let emailMeta = try XCTUnwrap(store.channelRegistry.meta(for: "email"))
        let tgMeta = try XCTUnwrap(store.channelRegistry.meta(for: "telegram"))
        XCTAssertFalse(store.channelRegistry.strategy(for: "email").commands(for: channels[0], meta: emailMeta).contains(where: { $0.id == "setPrimary" }))
        XCTAssertTrue(store.channelRegistry.strategy(for: "telegram").commands(for: tg, meta: tgMeta).contains(where: { $0.id == "setPrimary" }))

        // Atomic switch
        XCTAssertTrue(store.setPrimaryChannel(channelId: phoneId, contactId: contactId))
        channels = try dbManager.dbWriter.read { db in
            try dbManager.fetchChannels(for: contactId, in: db)
        }
        XCTAssertEqual(channels.filter(\.isPrimary).count, 1)
        XCTAssertEqual(channels.first?.id, phoneId)

        // Delete primary promotes next channel by canonical order (telegram vs email by type sort_order)
        let expectedPromoted = channels[1].id
        store.deleteChannel(channels[0])
        channels = try dbManager.dbWriter.read { db in
            try dbManager.fetchChannels(for: contactId, in: db)
        }
        XCTAssertEqual(channels.count, 2)
        XCTAssertEqual(channels.filter(\.isPrimary).count, 1)
        XCTAssertEqual(channels.first?.id, expectedPromoted)
        XCTAssertEqual(channels.first?.isPrimary, true)
    }

    func testChannelDuplicatesCountryAutoDetectCascadeMergeSearchAndCalendar() throws {
        let store = CRMStore(databaseManager: dbManager)
        let contactA = try makeStoreContact("Контакт Альфа")
        let contactAId = try XCTUnwrap(contactA.id)

        // Duplicate rejection on add
        XCTAssertTrue(store.addChannel(NormalizedChannelInput(typeCode: "telegram", value: "alpha_tg"), to: contactAId))
        XCTAssertFalse(store.addChannel(NormalizedChannelInput(typeCode: "telegram", value: "alpha_tg"), to: contactAId))
        XCTAssertEqual(store.lastErrorMessage, "Такой способ связи уже добавлен.")

        // Duplicate rejection and country auto-detection on update
        XCTAssertTrue(store.addChannel(NormalizedChannelInput(typeCode: "email", value: "alpha@example.com"), to: contactAId))
        let emailCh = try XCTUnwrap(try dbManager.dbWriter.read { db in
            try ContactChannel.filter(Column("contact_id") == contactAId && Column("type_code") == "email").fetchOne(db)
        })
        let emailId = try XCTUnwrap(emailCh.id)
        XCTAssertFalse(store.updateChannel(id: emailId, input: NormalizedChannelInput(typeCode: "telegram", value: "alpha_tg"), contactId: contactAId))
        XCTAssertEqual(store.lastErrorMessage, "Такой способ связи уже добавлен.")

        XCTAssertTrue(store.updateChannel(id: emailId, input: NormalizedChannelInput(typeCode: "phone", value: "48501234567"), contactId: contactAId))
        let updatedA = try XCTUnwrap(try dbManager.dbWriter.read { db in try Contact.fetchOne(db, key: contactAId) })
        XCTAssertEqual(updatedA.countryCode, "PL")

        // Merge preserves unique channels and enforces at most one primary
        let contactB = try makeStoreContact("Контакт Бета")
        let contactBId = try XCTUnwrap(contactB.id)
        XCTAssertTrue(store.addChannel(NormalizedChannelInput(typeCode: "phone", value: "48501234567"), to: contactBId))
        XCTAssertTrue(store.addChannel(NormalizedChannelInput(typeCode: "link", value: "https://example.org/beta"), to: contactBId))

        var suggestion = MergeSuggestion(
            contactIdA: contactAId,
            contactIdB: contactBId,
            confidence: 95,
            matchReason: "phone_match",
            status: .pending
        )
        try dbManager.dbWriter.write { db in try suggestion.insert(db) }
        store.mergeSuggestion(suggestion)

        let mergedChannels = try dbManager.dbWriter.read { db in
            try dbManager.fetchChannels(for: contactAId, in: db)
        }
        XCTAssertEqual(mergedChannels.count, 3)
        XCTAssertEqual(mergedChannels.filter(\.isPrimary).count, 1)

        // Search finds by phone (with & without +), handle, link URL after reindexContact and rebuildFullSearchIndex
        func assertSearchable() throws {
            let queries = ["48501234567", "+48501234567", "alpha_tg", "example.org"]
            for q in queries {
                let ids = try dbManager.dbWriter.read { db in
                    try dbManager.searchContactIDs(query: q, in: db)
                }
                XCTAssertTrue(ids.contains(contactAId), "Expected search hit for \(q)")
            }
            let item = try XCTUnwrap(try dbManager.dbWriter.read { db in
                try dbManager.fetchContactListItem(id: contactAId, in: db)
            })
            XCTAssertTrue(item.searchBlob.contains("+48501234567"))
            XCTAssertTrue(item.searchBlob.contains("48501234567"))
        }
        try assertSearchable()
        try dbManager.rebuildFullSearchIndex()
        try assertSearchable()

        // CalendarExportService outputs Russian channel title and prefers isPrimary
        let secondaryPhone = ContactChannel(id: 1, contactId: contactAId, typeCode: "phone", value: "48500000000", isPrimary: false, sortOrder: 0)
        let primaryPhone = ContactChannel(id: 2, contactId: contactAId, typeCode: "phone", value: "48501234567", isPrimary: true, sortOrder: 10)
        let reminder = Reminder(id: 99, contactId: contactAId, dueAt: 1_797_350_400, title: "Проверка")
        let titles = Dictionary(uniqueKeysWithValues: store.channelRegistry.channelTypes.map { ($0.code, $0.title) })
        let ics = CalendarExportService.makeICSContent(
            reminder: reminder,
            contact: updatedA,
            channels: [secondaryPhone, primaryPhone],
            channelTitles: titles
        )
        let expectedTitle = try XCTUnwrap(titles["phone"])
        XCTAssertTrue(ics.contains("Способ связи: \(expectedTitle) — +48501234567"))

        // Cascade delete of contact_channels when contact is deleted
        try dbManager.deleteContact(id: contactAId)
        let remainingCount = try dbManager.dbWriter.read { db in
            try ContactChannel.filter(Column("contact_id") == contactAId).fetchCount(db)
        }
        XCTAssertEqual(remainingCount, 0)
    }

    func testPromoteDerivedChannelToPrimary() throws {
        let store = CRMStore(databaseManager: dbManager)
        let contact = try makeStoreContact("Тест Продвижения")
        let contactId = try XCTUnwrap(contact.id)

        XCTAssertTrue(store.addChannel(NormalizedChannelInput(typeCode: "phone", value: "48501234567"), to: contactId))

        func fetchChannels() throws -> [ContactChannel] {
            try dbManager.dbWriter.read { db in
                try dbManager.fetchChannels(for: contactId, in: db)
            }
        }

        func derivedChips(for channels: [ContactChannel]) -> [DerivedChannelChip] {
            let existingTypeCodes = Set(channels.map(\.typeCode))
            return channels.flatMap { ch in
                store.channelRegistry.strategy(for: ch.typeCode)
                    .derivedChips(from: ch, existingTypeCodes: existingTypeCodes)
            }
        }

        var channels = try fetchChannels()
        XCTAssertEqual(channels.count, 1)
        XCTAssertEqual(channels[0].typeCode, "phone")
        XCTAssertTrue(channels[0].isPrimary)
        XCTAssertEqual(Set(derivedChips(for: channels).map(\.typeCode)), Set(["whatsapp", "viber", "telegram"]))

        // Promote derived whatsapp -> materializes row, demotes phone, hides whatsapp from derivedChips
        XCTAssertTrue(store.promoteChannelToPrimary(contactId: contactId, typeCode: "whatsapp", value: "48501234567"))
        channels = try fetchChannels()
        XCTAssertEqual(channels.count, 2)
        XCTAssertEqual(channels.filter(\.isPrimary).count, 1)
        let whatsapp = try XCTUnwrap(channels.first(where: { $0.typeCode == "whatsapp" }))
        let phone = try XCTUnwrap(channels.first(where: { $0.typeCode == "phone" }))
        XCTAssertEqual(whatsapp.value, "48501234567")
        XCTAssertTrue(whatsapp.isPrimary)
        XCTAssertFalse(phone.isPrimary)
        XCTAssertEqual(Set(derivedChips(for: channels).map(\.typeCode)), Set(["viber", "telegram"]))

        // CalendarExportService selects promoted WhatsApp primary channel
        let reminder = Reminder(id: 100, contactId: contactId, dueAt: 1_797_350_400, title: "Проверка WA")
        let titles = Dictionary(uniqueKeysWithValues: store.channelRegistry.channelTypes.map { ($0.code, $0.title) })
        let ics = CalendarExportService.makeICSContent(
            reminder: reminder,
            contact: contact,
            channels: channels,
            channelTitles: titles
        )
        let expectedWhatsAppTitle = try XCTUnwrap(titles["whatsapp"])
        XCTAssertTrue(ics.contains("Способ связи: \(expectedWhatsAppTitle) — +48501234567"))

        // copyValue formats numeric whatsapp/viber with leading '+' and leaves legacy URLs untouched
        let waMeta = try XCTUnwrap(store.channelRegistry.meta(for: "whatsapp"))
        let waStrategy = store.channelRegistry.strategy(for: "whatsapp")
        XCTAssertEqual(waStrategy.copyValue(for: whatsapp, meta: waMeta), "+48501234567")
        let waLegacyURL = ContactChannel(id: nil, contactId: contactId, typeCode: "whatsapp", value: "https://wa.me/48501234567", isPrimary: false, sortOrder: 0)
        XCTAssertEqual(waStrategy.copyValue(for: waLegacyURL, meta: waMeta), "https://wa.me/48501234567")

        let viberMeta = try XCTUnwrap(store.channelRegistry.meta(for: "viber"))
        let viberStrategy = store.channelRegistry.strategy(for: "viber")
        let viberNumeric = ContactChannel(id: nil, contactId: contactId, typeCode: "viber", value: "48501234567", isPrimary: false, sortOrder: 0)
        XCTAssertEqual(viberStrategy.copyValue(for: viberNumeric, meta: viberMeta), "+48501234567")
        let viberLegacyURL = ContactChannel(id: nil, contactId: contactId, typeCode: "viber", value: "https://viber.click/48501234567", isPrimary: false, sortOrder: 0)
        XCTAssertEqual(viberStrategy.copyValue(for: viberLegacyURL, meta: viberMeta), "https://viber.click/48501234567")

        // CalendarExportService formats numeric phone/whatsapp/viber with '+' and does not double-prefix '++'
        let phonePrefixed = ContactChannel(id: 1, contactId: contactId, typeCode: "phone", value: "+48501234567", isPrimary: true, sortOrder: 0)
        let icsPhonePrefixed = CalendarExportService.makeICSContent(reminder: reminder, contact: contact, channels: [phonePrefixed], channelTitles: titles)
        XCTAssertTrue(icsPhonePrefixed.contains("— +48501234567"))
        XCTAssertFalse(icsPhonePrefixed.contains("++48501234567"))

        let icsPhoneNumeric = CalendarExportService.makeICSContent(reminder: reminder, contact: contact, channels: [phone], channelTitles: titles)
        XCTAssertTrue(icsPhoneNumeric.contains("— +48501234567"))

        let viberPrimary = ContactChannel(id: 2, contactId: contactId, typeCode: "viber", value: "48501234567", isPrimary: true, sortOrder: 0)
        let icsViberNumeric = CalendarExportService.makeICSContent(reminder: reminder, contact: contact, channels: [viberPrimary], channelTitles: titles)
        let expectedViberTitle = try XCTUnwrap(titles["viber"])
        XCTAssertTrue(icsViberNumeric.contains("Способ связи: \(expectedViberTitle) — +48501234567"))

        // Promote phone-derived telegram -> stores +digits cleanly and yields phone tg:// and t.me URLs
        XCTAssertTrue(store.promoteChannelToPrimary(contactId: contactId, typeCode: "telegram", value: "+48501234567"))
        channels = try fetchChannels()
        XCTAssertEqual(channels.count, 3)
        XCTAssertEqual(channels.filter(\.isPrimary).count, 1)
        let telegram = try XCTUnwrap(channels.first(where: { $0.typeCode == "telegram" }))
        XCTAssertEqual(telegram.value, "+48501234567")
        XCTAssertTrue(telegram.isPrimary)
        let tgMeta = try XCTUnwrap(store.channelRegistry.meta(for: "telegram"))
        let tgStrategy = store.channelRegistry.strategy(for: "telegram")
        XCTAssertEqual(tgStrategy.openURL(for: telegram, meta: tgMeta)?.absoluteString, "tg://resolve?phone=48501234567")
        XCTAssertEqual(tgStrategy.fallbackOpenURL(for: telegram, meta: tgMeta)?.absoluteString, "https://t.me/+48501234567")

        // Promoting an already-existing (contactId, typeCode, value) reuses the row (no duplicate)
        let whatsappId = whatsapp.id
        XCTAssertTrue(store.promoteChannelToPrimary(contactId: contactId, typeCode: "whatsapp", value: "48501234567"))
        channels = try fetchChannels()
        XCTAssertEqual(channels.count, 3)
        XCTAssertEqual(channels.filter(\.isPrimary).count, 1)
        let repromotedWhatsApp = try XCTUnwrap(channels.first(where: { $0.typeCode == "whatsapp" }))
        XCTAssertEqual(repromotedWhatsApp.id, whatsappId)
        XCTAssertTrue(repromotedWhatsApp.isPrimary)

        // Deleting promoted whatsapp promotes phone back to primary and whatsapp reappears in derivedChips
        store.deleteChannel(repromotedWhatsApp)
        channels = try fetchChannels()
        XCTAssertEqual(channels.count, 2)
        XCTAssertEqual(channels.filter(\.isPrimary).count, 1)
        XCTAssertEqual(channels.first?.typeCode, "phone")
        XCTAssertEqual(channels.first?.isPrimary, true)
        XCTAssertEqual(Set(derivedChips(for: channels).map(\.typeCode)), Set(["whatsapp", "viber"]))
    }

    private func makeStoreContact(_ name: String) throws -> Contact {
        try dbManager.saveContact(Contact(fullName: name))
    }
}
