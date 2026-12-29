import XCTest
import GRDB
@testable import AssKick

extension AssKickCoreTests {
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

}
