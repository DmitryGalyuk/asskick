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
}
