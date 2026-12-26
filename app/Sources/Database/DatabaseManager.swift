import Foundation
import GRDB

private final class BundleToken {}

/// Errors produced by DatabaseManager and SQL resource loading.
enum DatabaseError: LocalizedError {
    case sqlResourceNotFound(String)
    case invalidContactID
    case invalidSocialHandle(String)

    var errorDescription: String? {
        switch self {
        case .sqlResourceNotFound(let name):
            return "SQL resource '\(name).sql' not found in application bundle."
        case .invalidContactID:
            return "Contact ID is missing after database operation."
        case .invalidSocialHandle(let platform):
            return "Не удалось распознать хендл \(platform)."
        }
    }
}

/// Loads shared SQL files from `sql/` bundled under `Resources/sql`.
enum SQLResourceLoader {
    static func loadSQL(named name: String) throws -> String {
        let bundles = [Bundle.main, Bundle(for: BundleToken.self)]
        for bundle in bundles {
            if let url = bundle.url(forResource: name, withExtension: "sql", subdirectory: "sql")
                ?? bundle.url(forResource: name, withExtension: "sql") {
                return try String(contentsOf: url, encoding: .utf8)
            }
        }
        throw DatabaseError.sqlResourceNotFound(name)
    }
}

/// Manages SQLite storage, migrations, FTS5 search synchronization, and core writes.
final class DatabaseManager {
    static let shared: DatabaseManager = {
        do {
            return try DatabaseManager()
        } catch {
            fatalError("Failed to initialize AssKick database: \(error)")
        }
    }()

    let dbWriter: any DatabaseWriter

    /// Default persistent database path: `~/Library/Application Support/AssKick/asskick.db`.
    static var defaultDatabaseURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appendingPathComponent("AssKick", isDirectory: true)
            .appendingPathComponent("asskick.db")
    }

    /// Initializes a persistent WAL-mode database at `url` (defaults to `defaultDatabaseURL`).
    convenience init(url: URL = DatabaseManager.defaultDatabaseURL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON;")
        }

        let pool = try DatabasePool(path: url.path, configuration: config)
        try self.init(dbWriter: pool)
    }

    /// Initializes an isolated in-memory database (intended for unit tests and previews).
    static func inMemory() throws -> DatabaseManager {
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON;")
        }
        let queue = try DatabaseQueue(configuration: config)
        return try DatabaseManager(dbWriter: queue)
    }

    init(dbWriter: any DatabaseWriter) throws {
        self.dbWriter = dbWriter
        do {
            try runMigrations()
            AppLog.info("Database initialized and migrations completed.", category: .db)
        } catch {
            AppLog.error("Database initialization or migration failed.", category: .db)
            throw error
        }
    }

    private func runMigrations() throws {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1_initial_schema") { db in
            let rawSchema = try SQLResourceLoader.loadSQL(named: "schema")
            // PRAGMA journal_mode cannot be altered inside a migration transaction or on :memory: DBs;
            // WAL mode is managed by DatabasePool outside transactions.
            let executableSQL = rawSchema
                .components(separatedBy: .newlines)
                .filter { line in
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    return !trimmed.hasPrefix("PRAGMA JOURNAL_MODE")
                }
                .joined(separator: "\n")

            try db.execute(sql: executableSQL)
        }

        migrator.registerMigration("v2_smart_lists") { db in
            try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS smart_lists (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                title TEXT NOT NULL,
                icon TEXT NOT NULL DEFAULT 'line.3.horizontal.decrease.circle',
                sql_query TEXT NOT NULL,
                sort_order INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL
            );
            """)

            let existingCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM smart_lists") ?? 0
            if existingCount == 0 {
                let now = Int64(Date().timeIntervalSince1970)
                let starterLists: [(title: String, icon: String, sqlQuery: String, sortOrder: Int)] = [
                    (
                        title: "Позитив на предложение",
                        icon: "hand.thumbsup",
                        sqlQuery: "SELECT DISTINCT contact_id FROM offers WHERE reaction = 'positive'",
                        sortOrder: 0
                    ),
                    (
                        title: "Без предложений",
                        icon: "tray",
                        sqlQuery: "SELECT id FROM contacts WHERE id NOT IN (SELECT DISTINCT contact_id FROM offers)",
                        sortOrder: 1
                    ),
                    (
                        title: "Возражения по предложениям",
                        icon: "exclamationmark.bubble",
                        sqlQuery: "SELECT DISTINCT contact_id FROM offers WHERE reaction = 'objection'",
                        sortOrder: 2
                    )
                ]

                for item in starterLists {
                    try db.execute(
                        sql: """
                        INSERT INTO smart_lists (title, icon, sql_query, sort_order, created_at)
                        VALUES (?, ?, ?, ?, ?)
                        """,
                        arguments: [item.title, item.icon, item.sqlQuery, item.sortOrder, now]
                    )
                }
            }
        }

        migrator.registerMigration("v3_contact_detail_indexes") { db in
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_reminders_contact_id ON reminders(contact_id, is_done, due_at);")
            try db.execute(sql: "CREATE INDEX IF NOT EXISTS idx_event_participants_contact_id ON event_participants(contact_id);")
        }

        migrator.registerMigration("v4_drop_offers") { db in
            let offerSmartLists: [(String, String)] = [
                (
                    "Позитив на предложение",
                    "SELECT DISTINCT contact_id FROM offers WHERE reaction = 'positive'"
                ),
                (
                    "Без предложений",
                    "SELECT id FROM contacts WHERE id NOT IN (SELECT DISTINCT contact_id FROM offers)"
                ),
                (
                    "Возражения по предложениям",
                    "SELECT DISTINCT contact_id FROM offers WHERE reaction = 'objection'"
                )
            ]
            for (title, sqlQuery) in offerSmartLists {
                try db.execute(
                    sql: "DELETE FROM smart_lists WHERE title = ? AND sql_query = ?",
                    arguments: [title, sqlQuery]
                )
            }
            try db.execute(sql: "DROP TABLE IF EXISTS offers")
        }

        migrator.registerMigration("v5_search_normalizer_rebuild") { db in
            try db.execute(sql: "DELETE FROM search_index")

            let contacts = try Contact.fetchAll(db)
            for contact in contacts {
                guard let contactId = contact.id else { continue }
                let phones = try ContactPhone
                    .filter(Column("contact_id") == contactId)
                    .fetchAll(db)
                var parts: [String] = [
                    contact.fullName,
                    SearchNormalizer.indexableText(from: contact.fullName)
                ]
                let optionalStrings: [String?] = [
                    contact.tgUsername, contact.tgId, contact.waJid, contact.igHandle,
                    contact.fbUrl, contact.tiktokHandle, contact.linkedinHandle,
                    contact.ccClubId, contact.ccUplineId, contact.countryCode,
                    contact.city, contact.dossierSummary, contact.extraJson
                ]
                for value in optionalStrings {
                    if let nonBlank = Normalization.nilIfBlank(value) {
                        parts.append(nonBlank)
                        if value == contact.countryCode,
                           let entry = CountryCatalog.entry(for: nonBlank) {
                            parts.append(entry.nameRU)
                            parts.append(entry.nameEN)
                            parts.append(entry.alpha2)
                            parts.append(entry.alpha3)
                            parts.append(contentsOf: entry.aliases)
                        }
                        if value == contact.city,
                           let city = Normalization.nilIfBlank(nonBlank) {
                            parts.append(CityCatalog.displayName(for: city, countryCode: contact.countryCode))
                        }
                    }
                }
                for phone in phones {
                    parts.append(phone.phoneE164)
                    parts.append(phone.phoneDigits)
                }
                try db.execute(
                    sql: """
                    INSERT INTO search_index (entity_type, entity_id, contact_id, content)
                    VALUES ('contact', ?, ?, ?)
                    """,
                    arguments: [contactId, contactId, parts.joined(separator: " ")]
                )
            }

            let interactions = try Interaction.fetchAll(db)
            for interaction in interactions {
                guard let interactionId = interaction.id else { continue }
                try db.execute(
                    sql: """
                    INSERT INTO search_index (entity_type, entity_id, contact_id, content)
                    VALUES ('interaction', ?, ?, ?)
                    """,
                    arguments: [interactionId, interaction.contactId, SearchNormalizer.indexableText(from: interaction.content)]
                )
            }
        }

        migrator.registerMigration("v6_event_end_date") { db in
            let eventColumns = try db.columns(in: "events")
            if !eventColumns.contains(where: { $0.name == "ends_at" }) {
                try db.execute(sql: "ALTER TABLE events ADD COLUMN ends_at INTEGER")
            }
        }

        migrator.registerMigration("v7_coral_orders") { db in
            try db.execute(sql: """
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

            CREATE INDEX idx_coral_orders_contact_period
                ON coral_orders (contact_id, period_month DESC, operating_day DESC);
            CREATE INDEX idx_coral_orders_member_period
                ON coral_orders (member_id, period_month DESC, operating_day DESC);
            CREATE INDEX idx_coral_orders_period
                ON coral_orders (period_month DESC);
            CREATE INDEX idx_coral_order_items_order_id
                ON coral_order_items (order_id);
            """)
        }

        migrator.registerMigration("v8_social_handles") { db in
            let columns = try db.columns(in: "contacts").map(\.name)
            if !columns.contains("tiktok_handle") {
                try db.execute(sql: "ALTER TABLE contacts ADD COLUMN tiktok_handle TEXT")
            }
            if !columns.contains("linkedin_handle") {
                try db.execute(sql: "ALTER TABLE contacts ADD COLUMN linkedin_handle TEXT")
            }
        }

        migrator.registerMigration("v9_contact_stages_v2", foreignKeyChecks: .deferred) { db in
            let tableSQL = try String.fetchOne(
                db,
                sql: "SELECT sql FROM sqlite_master WHERE type = 'table' AND name = 'contacts'"
            ) ?? ""
            if tableSQL.contains("'declined'") {
                return
            }

            try db.execute(sql: """
            CREATE TABLE contacts_new (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                full_name TEXT NOT NULL,

                -- Messenger & Social Handles (auto-normalized via triggers)
                tg_username TEXT,
                tg_id TEXT,
                wa_jid TEXT,
                ig_handle TEXT,
                fb_url TEXT,
                tiktok_handle TEXT,
                linkedin_handle TEXT,

                -- External Backoffice Identifiers
                cc_club_id TEXT,
                cc_registered INTEGER NOT NULL DEFAULT 0,
                cc_upline_id TEXT,

                -- Birthday (year is optional)
                birth_day INTEGER CHECK (birth_day BETWEEN 1 AND 31),
                birth_month INTEGER CHECK (birth_month BETWEEN 1 AND 12),
                birth_year INTEGER,

                -- Location & Pinned Context
                country_code TEXT,
                city TEXT,
                dossier_summary TEXT,

                -- Relationship & Funnel Status
                relationship_level TEXT NOT NULL DEFAULT 'unknown'
                    CHECK (relationship_level IN ('unknown', 'acquaintance', 'good_contact', 'close')),
                stage TEXT NOT NULL DEFAULT 'new'
                    CHECK (stage IN ('new', 'warming', 'need_found', 'pitched', 'client', 'partner', 'declined')),
                interest_product TEXT NOT NULL DEFAULT 'none'
                    CHECK (interest_product IN ('none', 'yes', 'no')),
                interest_business TEXT NOT NULL DEFAULT 'none'
                    CHECK (interest_business IN ('none', 'yes', 'no')),
                do_not_disturb INTEGER NOT NULL DEFAULT 0,

                -- Referral Link
                referred_by_contact_id INTEGER REFERENCES contacts(id) ON DELETE SET NULL,

                -- Flexible Metadata & Timestamps
                extra_json TEXT NOT NULL DEFAULT '{}',
                last_interaction_at INTEGER,
                created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL
            );

            INSERT INTO contacts_new (
                id, full_name, tg_username, tg_id, wa_jid, ig_handle, fb_url, tiktok_handle, linkedin_handle,
                cc_club_id, cc_registered, cc_upline_id, birth_day, birth_month, birth_year,
                country_code, city, dossier_summary, relationship_level, stage, interest_product, interest_business,
                do_not_disturb, referred_by_contact_id, extra_json, last_interaction_at, created_at, updated_at
            )
            SELECT
                id, full_name, tg_username, tg_id, wa_jid, ig_handle, fb_url, tiktok_handle, linkedin_handle,
                cc_club_id, cc_registered, cc_upline_id, birth_day, birth_month, birth_year,
                country_code, city, dossier_summary, relationship_level,
                CASE
                    WHEN stage IN ('thinking', 'paused') THEN 'pitched'
                    ELSE stage
                END,
                interest_product, interest_business,
                do_not_disturb, referred_by_contact_id, extra_json, last_interaction_at, created_at, updated_at
            FROM contacts;

            DROP TABLE contacts;
            ALTER TABLE contacts_new RENAME TO contacts;

            CREATE INDEX IF NOT EXISTS idx_contacts_tg_username ON contacts(tg_username);
            CREATE INDEX IF NOT EXISTS idx_contacts_tg_id ON contacts(tg_id);
            CREATE INDEX IF NOT EXISTS idx_contacts_wa_jid ON contacts(wa_jid);
            CREATE INDEX IF NOT EXISTS idx_contacts_ig_handle ON contacts(ig_handle);
            CREATE INDEX IF NOT EXISTS idx_contacts_cc_club_id ON contacts(cc_club_id);
            CREATE INDEX IF NOT EXISTS idx_contacts_birthday ON contacts(birth_month, birth_day);
            CREATE INDEX IF NOT EXISTS idx_contacts_stage ON contacts(stage);

            CREATE TRIGGER IF NOT EXISTS trg_contacts_normalize_insert
            AFTER INSERT ON contacts
            BEGIN
                UPDATE contacts
                SET tg_username = NULLIF(LOWER(TRIM(LTRIM(NEW.tg_username, '@'))), ''),
                    ig_handle   = NULLIF(LOWER(TRIM(LTRIM(NEW.ig_handle, '@'))), '')
                WHERE id = NEW.id;
            END;

            CREATE TRIGGER IF NOT EXISTS trg_contacts_normalize_update
            AFTER UPDATE OF tg_username, ig_handle ON contacts
            BEGIN
                UPDATE contacts
                SET tg_username = NULLIF(LOWER(TRIM(LTRIM(NEW.tg_username, '@'))), ''),
                    ig_handle   = NULLIF(LOWER(TRIM(LTRIM(NEW.ig_handle, '@'))), '')
                WHERE id = NEW.id;
            END;
            """)
        }

        try migrator.migrate(dbWriter)
    }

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

        let phones = try ContactPhone
            .filter(Column("contact_id") == contactId)
            .fetchAll(db)

        var parts: [String] = [
            contact.fullName,
            SearchNormalizer.indexableText(from: contact.fullName)
        ]
        let optionalStrings: [String?] = [
            contact.tgUsername,
            contact.tgId,
            contact.waJid,
            contact.igHandle,
            contact.fbUrl,
            contact.tiktokHandle,
            contact.linkedinHandle,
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
        for phone in phones {
            parts.append(phone.phoneE164)
            parts.append(phone.phoneDigits)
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
            c.tg_username,
            c.full_name || ' ' ||
                COALESCE(c.tg_username, '') || ' ' ||
                COALESCE(c.tg_id, '') || ' ' ||
                COALESCE(c.wa_jid, '') || ' ' ||
                COALESCE(c.ig_handle, '') || ' ' ||
                COALESCE(c.fb_url, '') || ' ' ||
                COALESCE(c.tiktok_handle, '') || ' ' ||
                COALESCE(c.linkedin_handle, '') || ' ' ||
                COALESCE(c.cc_club_id, '') || ' ' ||
                COALESCE(c.cc_upline_id, '') || ' ' ||
                COALESCE(c.country_code, '') || ' ' ||
                COALESCE(c.city, '') || ' ' ||
                COALESCE(c.dossier_summary, '') || ' ' ||
                COALESCE(c.extra_json, '') || ' ' ||
                COALESCE((
                    SELECT group_concat(
                        p.phone_e164 || ' ' || p.phone_digits || ' ' || COALESCE(p.label, ''),
                        ' '
                    )
                    FROM contact_phones p
                    WHERE p.contact_id = c.id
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

    // MARK: - Core Write Helpers

    /// Inserts or updates a contact, reloads trigger-normalized columns, and refreshes FTS5.
    @discardableResult
    func saveContact(_ contact: Contact, in db: Database) throws -> Contact {
        var mutable = contact
        mutable.updatedAt = Int64(Date().timeIntervalSince1970)
        try mutable.save(db)

        guard let contactId = mutable.id else {
            throw DatabaseError.invalidContactID
        }

        try reindexContact(contactId: contactId, in: db)
        return try Contact.fetchOne(db, key: contactId) ?? mutable
    }

    @discardableResult
    func saveContact(_ contact: Contact) throws -> Contact {
        try dbWriter.write { db in
            try saveContact(contact, in: db)
        }
    }

    /// Deletes a contact and cleans up its `search_index` entries.
    func deleteContact(id contactId: Int64) throws {
        try dbWriter.write { db in
            _ = try Contact.deleteOne(db, key: contactId)
            try removeSearchIndex(forContactId: contactId, in: db)
        }
    }

    /// Normalizes and attaches a phone number to a contact if not already present, then refreshes FTS5.
    @discardableResult
    func addPhone(_ rawPhone: String, label: String = "mobile", to contactId: Int64, in db: Database) throws -> ContactPhone? {
        guard let normalized = Normalization.normalizePhone(rawPhone) else {
            return nil
        }

        if let existing = try ContactPhone
            .filter(Column("phone_digits") == normalized.digits || Column("phone_e164") == normalized.e164)
            .fetchOne(db) {
            return existing
        }

        var phone = ContactPhone(
            contactId: contactId,
            phoneE164: normalized.e164,
            phoneDigits: normalized.digits,
            label: label
        )
        try phone.insert(db)
        try reindexContact(contactId: contactId, in: db)
        return phone
    }

    @discardableResult
    func addPhone(_ rawPhone: String, label: String = "mobile", to contactId: Int64) throws -> ContactPhone? {
        try dbWriter.write { db in
            try addPhone(rawPhone, label: label, to: contactId, in: db)
        }
    }

    /// Records an interaction idempotently by `external_hash`, updates meaningful touches, and updates FTS5.
    @discardableResult
    func recordInteraction(_ interaction: Interaction, in db: Database) throws -> (inserted: Bool, interaction: Interaction) {
        if let hash = Normalization.nilIfBlank(interaction.externalHash),
           let existing = try Interaction.filter(Column("external_hash") == hash).fetchOne(db) {
            return (false, existing)
        }

        var mutable = interaction
        mutable.externalHash = Normalization.nilIfBlank(interaction.externalHash)
        try mutable.insert(db)

        if mutable.isMeaningfulTouch {
            try db.execute(
                sql: """
                UPDATE contacts
                SET last_interaction_at = MAX(COALESCE(last_interaction_at, 0), ?),
                    updated_at = ?
                WHERE id = ?
                """,
                arguments: [mutable.happenedAt, Int64(Date().timeIntervalSince1970), mutable.contactId]
            )
        }

        try syncInteractionSearchIndex(interaction: mutable, in: db)
        try reindexContact(contactId: mutable.contactId, in: db)
        return (true, mutable)
    }

    @discardableResult
    func recordInteraction(_ interaction: Interaction) throws -> (inserted: Bool, interaction: Interaction) {
        try dbWriter.write { db in
            try recordInteraction(interaction, in: db)
        }
    }
}
