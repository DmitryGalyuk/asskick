import Foundation
import GRDB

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
        let rawTokens = query
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet.punctuationCharacters))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !rawTokens.isEmpty else {
            return []
        }

        let ftsGroups = rawTokens.map { token -> String in
            let terms = Set(SearchNormalizer.indexableText(from: token).split(separator: " ").map(String.init))
                .filter { !$0.isEmpty }
                .map { "\"\($0.replacingOccurrences(of: "\"", with: ""))*\"" }
            if terms.count <= 1 {
                return terms.first ?? "\"\(token.replacingOccurrences(of: "\"", with: ""))*\""
            }
            return "(" + terms.joined(separator: " OR ") + ")"
        }
        let ftsQuery = ftsGroups.joined(separator: " AND ")
        return try Int64.fetchAll(
            db,
            sql: "SELECT DISTINCT contact_id FROM search_index WHERE search_index MATCH ?",
            arguments: [ftsQuery]
        )
    }
}
