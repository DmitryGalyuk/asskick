import Foundation
import GRDB

extension CRMStore {
    // MARK: - Merge Suggestions

    func mergeSuggestion(_ suggestion: MergeSuggestion) {
        do {
            try databaseManager.dbWriter.write { db in
                guard var primary = try Contact.fetchOne(db, key: suggestion.contactIdA),
                      let secondary = try Contact.fetchOne(db, key: suggestion.contactIdB) else {
                    var updatedSuggestion = suggestion
                    updatedSuggestion.status = .dismissed
                    try updatedSuggestion.update(db)
                    return
                }

                // Fill empty fields from secondary into primary
                primary.tgId = Normalization.nilIfBlank(primary.tgId) ?? secondary.tgId
                primary.waJid = Normalization.nilIfBlank(primary.waJid) ?? secondary.waJid
                primary.ccClubId = Normalization.nilIfBlank(primary.ccClubId) ?? secondary.ccClubId
                primary.countryCode = Normalization.nilIfBlank(primary.countryCode) ?? secondary.countryCode
                primary.city = Normalization.nilIfBlank(primary.city) ?? secondary.city
                if let secDossier = Normalization.nilIfBlank(secondary.dossierSummary) {
                    if let primDossier = Normalization.nilIfBlank(primary.dossierSummary) {
                        primary.dossierSummary = "\(primDossier)\n\(secDossier)"
                    } else {
                        primary.dossierSummary = secDossier
                    }
                }
                if primary.birthDay == nil && primary.birthMonth == nil {
                    primary.birthDay = secondary.birthDay
                    primary.birthMonth = secondary.birthMonth
                    primary.birthYear = primary.birthYear ?? secondary.birthYear
                }

                // Reassign child records from secondary to primary, keeping at most one primary channel
                var primaryHasMainChannel = try ContactChannel
                    .filter(Column("contact_id") == suggestion.contactIdA && Column("is_primary") == true)
                    .fetchCount(db) > 0
                let secondaryChannels = try ContactChannel
                    .filter(Column("contact_id") == suggestion.contactIdB)
                    .order(Column("is_primary").desc, Column("sort_order").asc, Column("id").asc)
                    .fetchAll(db)
                for channel in secondaryChannels {
                    let shouldBePrimary = !primaryHasMainChannel && channel.isPrimary
                    try db.execute(
                        sql: """
                        INSERT OR IGNORE INTO contact_channels(contact_id, type_code, value, is_primary, sort_order, created_at)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """,
                        arguments: [
                            suggestion.contactIdA,
                            channel.typeCode,
                            channel.value,
                            shouldBePrimary,
                            channel.sortOrder,
                            channel.createdAt
                        ]
                    )
                    if shouldBePrimary && db.changesCount > 0 {
                        primaryHasMainChannel = true
                    }
                }
                try db.execute(sql: "DELETE FROM contact_channels WHERE contact_id = ?", arguments: [suggestion.contactIdB])
                try db.execute(
                    sql: "UPDATE interactions SET contact_id = ? WHERE contact_id = ?",
                    arguments: [suggestion.contactIdA, suggestion.contactIdB]
                )
                try db.execute(
                    sql: "UPDATE reminders SET contact_id = ? WHERE contact_id = ?",
                    arguments: [suggestion.contactIdA, suggestion.contactIdB]
                )
                try db.execute(
                    sql: "UPDATE OR IGNORE event_participants SET contact_id = ? WHERE contact_id = ?",
                    arguments: [suggestion.contactIdA, suggestion.contactIdB]
                )
                try db.execute(
                    sql: "UPDATE contacts SET referred_by_contact_id = ? WHERE referred_by_contact_id = ?",
                    arguments: [suggestion.contactIdA, suggestion.contactIdB]
                )

                var updatedSuggestion = suggestion
                updatedSuggestion.status = .merged
                try updatedSuggestion.update(db)

                _ = try databaseManager.saveContact(primary, in: db)
                _ = try Contact.deleteOne(db, key: suggestion.contactIdB)
                try databaseManager.removeSearchIndex(forContactId: suggestion.contactIdB, in: db)
                try databaseManager.reindexContact(contactId: suggestion.contactIdA, in: db)
            }

            refreshContactListItem(contactId: suggestion.contactIdA)
            refreshContactListItem(contactId: suggestion.contactIdB)
            if selectedContactId == suggestion.contactIdB {
                selectContact(suggestion.contactIdA)
            } else {
                clearStaleListAnchorIfNeeded(deletedContactId: suggestion.contactIdB)
            }
            inspectorStore.reloadSelectedContact()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func dismissSuggestion(_ suggestion: MergeSuggestion) {
        do {
            try databaseManager.dbWriter.write { db in
                var updated = suggestion
                updated.status = .dismissed
                try updated.update(db)
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Smart Lists

    /// Validates and runs a Smart List SQL query without modifying the database.
    func previewSmartListSQL(_ rawSQL: String) throws -> [Int64] {
        try databaseManager.dbWriter.read { db in
            try SmartListSQLService.execute(sql: rawSQL, in: db)
        }
    }

    @discardableResult
    func createSmartList(title: String, icon: String, sqlQuery: String) throws -> SmartList {
        guard let cleanedTitle = Normalization.nilIfBlank(title) else {
            throw NSError(
                domain: "AssKick.SmartList",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Введите название списка."]
            )
        }

        let cleanedSQL = try SmartListSQLService.validateAndNormalize(sqlQuery)
        let normalizedIcon = Normalization.nilIfBlank(icon) ?? "line.3.horizontal.decrease.circle"

        let created = try databaseManager.dbWriter.write { db -> SmartList in
            _ = try SmartListSQLService.execute(sql: cleanedSQL, in: db)
            let maxOrder = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sort_order), -1) FROM smart_lists") ?? -1
            var list = SmartList(
                title: cleanedTitle,
                icon: normalizedIcon,
                sqlQuery: cleanedSQL,
                sortOrder: maxOrder + 1
            )
            try list.insert(db)
            return list
        }

        if let listId = created.id {
            sidebarSelection = .smartList(listId)
        }
        return created
    }

    func updateSmartList(_ smartList: SmartList, title: String, icon: String, sqlQuery: String) throws {
        guard let cleanedTitle = Normalization.nilIfBlank(title) else {
            throw NSError(
                domain: "AssKick.SmartList",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Введите название списка."]
            )
        }

        let cleanedSQL = try SmartListSQLService.validateAndNormalize(sqlQuery)
        let normalizedIcon = Normalization.nilIfBlank(icon) ?? "line.3.horizontal.decrease.circle"

        try databaseManager.dbWriter.write { db in
            _ = try SmartListSQLService.execute(sql: cleanedSQL, in: db)
            var updated = smartList
            updated.title = cleanedTitle
            updated.icon = normalizedIcon
            updated.sqlQuery = cleanedSQL
            try updated.update(db)
        }
    }

    func deleteSmartList(_ smartList: SmartList) {
        guard let id = smartList.id else { return }
        do {
            try databaseManager.dbWriter.write { db in
                _ = try SmartList.deleteOne(db, key: id)
            }
            if sidebarSelection == .smartList(id) {
                sidebarSelection = .allContacts
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Demo Data

    func loadDemoData() {
        do {
            try DemoDataService.loadDemoData(into: databaseManager)
            refreshAllContacts()
            if selectedContactId == nil, let firstId = allContacts.first?.id {
                selectContact(firstId)
            } else {
                inspectorStore.reloadSelectedContact()
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }
}
