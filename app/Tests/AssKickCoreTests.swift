import XCTest
import GRDB
@testable import AssKick

final class AssKickCoreTests: XCTestCase {
    var dbManager: DatabaseManager!
    var dedupService: DeduplicationService!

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


    func makeStoreContact(_ name: String) throws -> Contact {
        try dbManager.saveContact(Contact(fullName: name))
    }

}
