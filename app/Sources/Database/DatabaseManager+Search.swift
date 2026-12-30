import Foundation
import GRDB

struct GlobalSearchResult: Identifiable, Equatable, Sendable {
    let id: Int64
    let displayName: String
    let secondaryIdentifier: String?
}

extension DatabaseManager {
    // MARK: - FTS5 Search Index Synchronization

    /// Rebuilds the `search_index` row for a contact using its profile fields, dossier, and phones.
    func reindexContact(contactId: Int64, in db: Database) throws {
        try db.execute(
            sql: "DELETE FROM search_index WHERE entity_type = 'contact' AND contact_id = ?",
            arguments: [contactId]
        )

        guard let contact = try Contact.fetchOne(db, key: contactId) else {
            return
        }

        let channels = try ContactChannel
            .filter(Column("contact_id") == contactId)
            .fetchAll(db)

        var parts: [String] = [
            contact.fullName,
            SearchNormalizer.indexableText(from: contact.fullName)
        ]
        let optionalStrings: [String?] = [
            contact.tgId,
            contact.waJid,
            contact.ccClubId,
            contact.ccUplineId,
            contact.countryCode,
            contact.city,
            contact.dossierSummary,
            contact.extraJson
        ]
        for value in optionalStrings {
            if let nonBlank = Normalization.nilIfBlank(value) {
                parts.append(nonBlank)
            }
        }
        for channel in channels {
            parts.append(channel.value)
            if channel.typeCode == "phone" { parts.append("+\(channel.value)") }
        }

        let content = parts.joined(separator: " ")
        try db.execute(
            sql: """
            INSERT INTO search_index (entity_type, entity_id, contact_id, content)
            VALUES ('contact', ?, ?, ?)
            """,
            arguments: [contactId, contactId, content]
        )
    }

    /// Rebuilds all contact and interaction rows in the FTS5 index.
    func rebuildFullSearchIndex() throws {
        try dbWriter.write { db in
            try db.execute(sql: "DELETE FROM search_index")
            let contacts = try Contact.fetchAll(db)
            for contact in contacts {
                guard let contactId = contact.id else { continue }
                try reindexContact(contactId: contactId, in: db)
            }
            let interactions = try Interaction.fetchAll(db)
            for interaction in interactions {
                try syncInteractionSearchIndex(interaction: interaction, in: db)
            }
        }
    }

    /// Loads the lightweight list representation, including all text needed for local filtering.
    func fetchContactListItems(in db: Database) throws -> [ContactListItem] {
        try ContactListItem.fetchAll(db, sql: Self.contactListItemsSQL + " ORDER BY c.updated_at DESC, c.full_name ASC")
    }

    func fetchContactListItem(id contactId: Int64, in db: Database) throws -> ContactListItem? {
        try ContactListItem.fetchOne(
            db,
            sql: Self.contactListItemsSQL + " WHERE c.id = ?",
            arguments: [contactId]
        )
    }

    private static let contactListItemsSQL = """
        SELECT
            c.id,
            c.full_name,
            c.relationship_level,
            c.stage,
            c.interest_product,
            c.interest_business,
            c.do_not_disturb,
            c.country_code,
            c.city,
            c.last_interaction_at,
            (
                SELECT MIN(r.due_at)
                FROM reminders r
                WHERE r.contact_id = c.id AND r.is_done = 0
            ) AS next_reminder_at,
            c.created_at,
            c.updated_at,
            c.full_name || ' ' ||
                COALESCE(c.tg_id, '') || ' ' ||
                COALESCE(c.wa_jid, '') || ' ' ||
                COALESCE(c.cc_club_id, '') || ' ' ||
                COALESCE(c.cc_upline_id, '') || ' ' ||
                COALESCE(c.country_code, '') || ' ' ||
                COALESCE(c.city, '') || ' ' ||
                COALESCE(c.dossier_summary, '') || ' ' ||
                COALESCE(c.extra_json, '') || ' ' ||
                COALESCE((
                    SELECT group_concat(
                        CASE
                            WHEN ch.type_code = 'phone' THEN ch.value || ' +' || ch.value
                            ELSE ch.value
                        END,
                        ' '
                    )
                    FROM contact_channels ch
                    WHERE ch.contact_id = c.id
                ), '') || ' ' ||
                COALESCE((
                    SELECT group_concat(i.content, ' ')
                    FROM interactions i
                    WHERE i.contact_id = c.id
                ), '') AS search_content
        FROM contacts c
        """

    /// Rebuilds the `search_index` row for a single interaction.
    func syncInteractionSearchIndex(interaction: Interaction, in db: Database) throws {
        guard let interactionId = interaction.id else { return }

        try db.execute(
            sql: "DELETE FROM search_index WHERE entity_type = 'interaction' AND entity_id = ?",
            arguments: [interactionId]
        )

        guard let content = Normalization.nilIfBlank(interaction.content) else { return }

        try db.execute(
            sql: """
            INSERT INTO search_index (entity_type, entity_id, contact_id, content)
            VALUES ('interaction', ?, ?, ?)
            """,
            arguments: [interactionId, interaction.contactId, SearchNormalizer.indexableText(from: content)]
        )
    }

    /// Removes all `search_index` rows associated with a deleted contact.
    func removeSearchIndex(forContactId contactId: Int64, in db: Database) throws {
        try db.execute(
            sql: "DELETE FROM search_index WHERE contact_id = ?",
            arguments: [contactId]
        )
    }

    /// Searches `search_index` (`FTS5`) and returns matching unique `contact_id` values.
    func searchContactIDs(query: String, in db: Database) throws -> [Int64] {
        let tokens = query
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet.punctuationCharacters))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else {
            return []
        }

        let ftsGroups = tokens.compactMap { token -> String? in
            let terms = Set(SearchNormalizer.indexableText(from: token).split(whereSeparator: \.isWhitespace).map(String.init))
                .filter { term in
                    term.contains(where: { $0.isLetter || $0.isNumber })
                }
            guard !terms.isEmpty else { return nil }
            let prefixTerms = terms.map { term in
                    let escapedTerm = term.replacingOccurrences(of: "\"", with: "\"\"")
                    return "\"\(escapedTerm)\"*"
                }
            return "(" + prefixTerms.joined(separator: " OR ") + ")"
        }
        guard !ftsGroups.isEmpty else { return [] }
        let ftsQuery = ftsGroups.joined(separator: " AND ")
        return try Int64.fetchAll(
            db,
            sql: "SELECT DISTINCT contact_id FROM search_index WHERE search_index MATCH ?",
            arguments: [ftsQuery]
        )
    }

    /// Searches all contacts independently of the active list filters.
    func searchGlobalContacts(
        query: String,
        limit: Int = 30,
        cachedContacts: [ContactListItem],
        cachedChannels: [Int64: [ContactChannel]],
        in db: Database
    ) throws -> [GlobalSearchResult] {
        let queryTokens = SearchNormalizer.queryTokens(from: query)
        guard !queryTokens.isEmpty else { return [] }

        let ftsMatches = Set(try searchContactIDs(query: query, in: db))
        let matchedContacts = cachedContacts.filter { contact in
            ftsMatches.contains(contact.id) ||
                matchesCachedSearchText(
                    contact,
                    channels: cachedChannels[contact.id] ?? [],
                    queryTokens: queryTokens
                )
        }
        let rankedContacts = matchedContacts.map { contact in
            (contact: contact, rank: nameMatchRank(contact.displayName, queryTokens: queryTokens))
        }.sorted { lhs, rhs in
            if lhs.rank != rhs.rank {
                return lhs.rank < rhs.rank
            }
            let nameOrder = lhs.contact.displayName.localizedCaseInsensitiveCompare(rhs.contact.displayName)
            return nameOrder == .orderedSame
                ? lhs.contact.id < rhs.contact.id
                : nameOrder == .orderedAscending
        }

        return rankedContacts.prefix(max(0, min(limit, 30))).map { ranked in
            let item = ranked.contact
            let contactId = item.id
            let channels = cachedChannels[contactId] ?? []
            let phone = channels.first(where: { $0.typeCode == "phone" && $0.isPrimary })?.value
                ?? channels.first(where: { $0.typeCode == "phone" })?.value
            let handle = channels.first(where: { $0.isPrimary && $0.typeCode != "phone" })?.value
                ?? channels.first(where: { $0.typeCode != "phone" })?.value
            let secondary = phone
                ?? handle
                ?? Normalization.nilIfBlank(item.city)
            return GlobalSearchResult(
                id: contactId,
                displayName: item.displayName,
                secondaryIdentifier: secondary
            )
        }
    }

    private func matchesCachedSearchText(
        _ contact: ContactListItem,
        channels: [ContactChannel],
        queryTokens: [String]
    ) -> Bool {
        if queryTokens.allSatisfy({ contact.searchBlob.contains($0) }) {
            return true
        }
        guard !channels.isEmpty else { return false }
        let channelText = SearchNormalizer.indexableText(
            from: channels.map(\.value).joined(separator: " ")
        )
        return queryTokens.allSatisfy { contact.searchBlob.contains($0) || channelText.contains($0) }
    }

    private func nameMatchRank(_ name: String, queryTokens: [String]) -> Int {
        let nameTokens = SearchNormalizer.indexableText(from: name)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        let ranks = queryTokens.map { queryToken in
            if nameTokens.contains(queryToken) { return 0 }
            if nameTokens.contains(where: { $0.hasPrefix(queryToken) }) { return 1 }
            if nameTokens.contains(where: { $0.contains(queryToken) }) { return 2 }
            return 3
        }
        return ranks.max() ?? 3
    }
}
