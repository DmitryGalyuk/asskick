import XCTest
import GRDB
@testable import AssKick

extension AssKickCoreTests {
    func testGlobalSearchMatchesPrefixesForEveryWord() throws {
        guard case .created(let contact) = try dedupService.saveOrMerge(
            draft: ContactDraft(fullName: "Elena Yurkova")
        ), let contactId = contact.id else {
            return XCTFail("Failed to create prefix-search contact")
        }

        let store = CRMStore(databaseManager: dbManager)
        XCTAssertEqual(try store.searchGlobalContacts(query: "Elena Yu").map(\.id), [contactId])
    }

    func testGlobalSearchMatchesMidWordSubstringsAndPartialPhoneDigits() throws {
        guard case .created(let contact) = try dedupService.saveOrMerge(
            draft: ContactDraft(fullName: "Elena Yurkova", phone: "+48 555 123 987")
        ), let contactId = contact.id else {
            return XCTFail("Failed to create substring-search contact")
        }

        let store = CRMStore(databaseManager: dbManager)
        XCTAssertEqual(try store.searchGlobalContacts(query: "lena urko").map(\.id), [contactId])
        XCTAssertEqual(try store.searchGlobalContacts(query: "123").map(\.id), [contactId])
    }

    func testGlobalSearchNormalizesDiacriticsAndYoForPartialWords() throws {
        guard case .created(let contact) = try dedupService.saveOrMerge(
            draft: ContactDraft(fullName: "Zoë Ёлкина")
        ), let contactId = contact.id else {
            return XCTFail("Failed to create normalized-search contact")
        }

        let store = CRMStore(databaseManager: dbManager)
        XCTAssertEqual(try store.searchGlobalContacts(query: "zoe ёлк").map(\.id), [contactId])
    }

    func testGlobalSearchFindsContactExcludedByActiveFilters() throws {
        guard case .created(let contact) = try dedupService.saveOrMerge(
            draft: ContactDraft(fullName: "Outside Filter", city: "Краков")
        ), let contactId = contact.id else {
            return XCTFail("Failed to create global-search contact")
        }

        let store = CRMStore(databaseManager: dbManager)
        store.locationFilter = .subset([.value("Warsaw")])
        store.stageFilter = .subset([.value(.client)])

        let results = try store.searchGlobalContacts(query: "Outside")
        XCTAssertEqual(results.map(\.id), [contactId])
    }

    func testFTSSearchIgnoresTokensThatNormalizeToEmpty() throws {
        let results = try dbManager.dbWriter.read { db in
            try dbManager.searchContactIDs(query: "☃️", in: db)
        }
        XCTAssertTrue(results.isEmpty)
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

}
