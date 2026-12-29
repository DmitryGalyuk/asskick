import Foundation
import GRDB

private final class BundleToken {}

/// Errors produced by DatabaseManager and SQL resource loading.
enum DatabaseError: LocalizedError {
    case sqlResourceNotFound(String)
    case invalidContactID
    case invalidSocialHandle(String)
    case schemaVersionMismatch(actual: String?, expected: String)
    case invalidDatabaseArgument(String)

    var errorDescription: String? {
        switch self {
        case .sqlResourceNotFound(let name):
            return "SQL resource '\(name).sql' not found in application bundle."
        case .invalidContactID:
            return "Contact ID is missing after database operation."
        case .invalidSocialHandle(let platform):
            return "Не удалось распознать хендл \(platform)."
        case .schemaVersionMismatch(let actual, let expected):
            let actualText = actual ?? "неизвестна"
            return "Версия схемы базы данных (\(actualText)) не совпадает с ожидаемой версией приложения (\(expected)).\n\nЗакройте AssKick и выполните `make release`, чтобы создать резервную копию и применить migrations/pending/\(expected).sql."
        case .invalidDatabaseArgument(let message):
            return message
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

/// Manages SQLite storage, fresh schema bootstrap, version checks, FTS5 search synchronization, and core writes.
final class DatabaseManager {
    static let expectedSchemaVersion = "v11_contact_channels"

    private static let shortVersionRegex = try! NSRegularExpression(pattern: #"^(v\d+)(?:_|$)"#)

    static let shared: DatabaseManager = {
        do {
            return try DatabaseManager()
        } catch {
            fatalError("Failed to initialize AssKick database: \(error)")
        }
    }()

    let dbWriter: any DatabaseWriter
    let databaseURL: URL?

    var isCustomDatabase: Bool {
        guard let databaseURL else { return false }
        return databaseURL.standardizedFileURL != Self.defaultDatabaseURL.standardizedFileURL
    }

    /// Default persistent database path: `~/Library/Application Support/AssKick/asskick.db`.
    static var defaultDatabaseURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appendingPathComponent("AssKick", isDirectory: true)
            .appendingPathComponent("asskick.db")
    }

    /// Extracts the leading `v<N>` short tag from a migration identifier (e.g. `v10_enum_lookup_tables` -> `v10`).
    static func shortVersionTag(for identifier: String) -> String? {
        let fullRange = NSRange(location: 0, length: identifier.utf16.count)
        guard let match = shortVersionRegex.firstMatch(in: identifier, range: fullRange),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: identifier) else {
            return nil
        }
        return String(identifier[range])
    }

    /// Resolves the database URL from CLI arguments (`--db <path>` or `--db=<path>`), falling back to `defaultDatabaseURL`.
    static func resolveDatabaseURL(
        arguments: [String] = CommandLine.arguments,
        currentDirectoryURL: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    ) throws -> URL {
        var idx = 1
        while idx < arguments.count {
            let arg = arguments[idx]
            if arg == "--db" {
                guard idx + 1 < arguments.count else {
                    throw DatabaseError.invalidDatabaseArgument(
                        "Аргумент --db указан без пути к файлу базы данных."
                    )
                }
                let rawPath = arguments[idx + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawPath.isEmpty else {
                    throw DatabaseError.invalidDatabaseArgument(
                        "Аргумент --db содержит пустой путь к файлу базы данных."
                    )
                }
                return normalizeDatabasePath(rawPath, relativeTo: currentDirectoryURL)
            } else if arg.hasPrefix("--db=") {
                let rawPath = String(arg.dropFirst("--db=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawPath.isEmpty else {
                    throw DatabaseError.invalidDatabaseArgument(
                        "Аргумент --db= содержит пустой путь к файлу базы данных."
                    )
                }
                return normalizeDatabasePath(rawPath, relativeTo: currentDirectoryURL)
            }
            idx += 1
        }
        return defaultDatabaseURL
    }

    private static func normalizeDatabasePath(_ rawPath: String, relativeTo currentDirectoryURL: URL) -> URL {
        let expanded = (rawPath as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        return URL(fileURLWithPath: expanded, relativeTo: currentDirectoryURL).standardizedFileURL
    }

    /// Reads the latest applied schema identifier from a SQLite file in read-only mode.
    static func readSchemaVersion(from fileURL: URL) throws -> String {
        var config = Configuration()
        config.readonly = true
        let queue = try DatabaseQueue(path: fileURL.path, configuration: config)
        let version: String? = try queue.read { db in
            let hasSchemaMigrations = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS (SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'schema_migrations')"
            ) ?? false
            guard hasSchemaMigrations else {
                return nil
            }
            return try String.fetchOne(
                db,
                sql: "SELECT identifier FROM schema_migrations ORDER BY id DESC LIMIT 1"
            )
        }
        guard let version, !version.isEmpty else {
            throw DatabaseError.schemaVersionMismatch(actual: nil, expected: expectedSchemaVersion)
        }
        return version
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
        try self.init(dbWriter: pool, databaseURL: url)
    }

    /// Initializes an isolated in-memory database (intended for unit tests and previews).
    static func inMemory() throws -> DatabaseManager {
        var config = Configuration()
        config.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON;")
        }
        let queue = try DatabaseQueue(configuration: config)
        return try DatabaseManager(dbWriter: queue, databaseURL: nil)
    }

    init(dbWriter: any DatabaseWriter, databaseURL: URL? = nil) throws {
        self.dbWriter = dbWriter
        self.databaseURL = databaseURL
        do {
            try initializeOrVerifySchema()
            AppLog.info("Database initialized and schema verified: version=\(Self.expectedSchemaVersion)", category: .db)
        } catch {
            AppLog.error(
                "Database initialization or schema verification failed: errorType=\(String(reflecting: type(of: error))), at \(#fileID):\(#line) \(#function)",
                category: .db
            )
            throw error
        }
    }

    private func initializeOrVerifySchema() throws {
        let state = try dbWriter.read { db -> (hasSchemaMigrations: Bool, hasGrdbMigrations: Bool, hasContacts: Bool) in
            let names = Set(try String.fetchAll(
                db,
                sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('schema_migrations', 'grdb_migrations', 'contacts')"
            ))
            return (
                hasSchemaMigrations: names.contains("schema_migrations"),
                hasGrdbMigrations: names.contains("grdb_migrations"),
                hasContacts: names.contains("contacts")
            )
        }

        if !state.hasSchemaMigrations && !state.hasGrdbMigrations && !state.hasContacts {
            let schemaSQL = try Self.loadExecutableSQL(named: "schema")
            let seedSQL = try SQLResourceLoader.loadSQL(named: "seed")
            let now = Int64(Date().timeIntervalSince1970)
            try dbWriter.write { db in
                try db.execute(sql: schemaSQL)
                try db.execute(sql: seedSQL)
                try db.execute(
                    sql: "INSERT INTO schema_migrations (identifier, applied_at) VALUES (?, ?)",
                    arguments: [Self.expectedSchemaVersion, now]
                )
            }
            AppLog.info("Bootstrapped fresh database schema: version=\(Self.expectedSchemaVersion)", category: .db)
            return
        }

        guard state.hasSchemaMigrations else {
            let actual = state.hasGrdbMigrations ? "grdb_migrations (legacy)" : nil
            AppLog.error(
                "Schema version mismatch: actual=\(actual ?? "none"), expected=\(Self.expectedSchemaVersion), at \(#fileID):\(#line) \(#function)",
                category: .db
            )
            throw DatabaseError.schemaVersionMismatch(actual: actual, expected: Self.expectedSchemaVersion)
        }

        let actualVersion = try dbWriter.read { db in
            try String.fetchOne(db, sql: "SELECT identifier FROM schema_migrations ORDER BY id DESC LIMIT 1")
        }
        guard actualVersion == Self.expectedSchemaVersion else {
            AppLog.error(
                "Schema version mismatch: actual=\(actualVersion ?? "none"), expected=\(Self.expectedSchemaVersion), at \(#fileID):\(#line) \(#function)",
                category: .db
            )
            throw DatabaseError.schemaVersionMismatch(actual: actualVersion, expected: Self.expectedSchemaVersion)
        }
    }

    private static func loadExecutableSQL(named name: String) throws -> String {
        let rawSQL = try SQLResourceLoader.loadSQL(named: name)
        // PRAGMA journal_mode cannot be altered inside a transaction or on :memory: DBs;
        // WAL mode is managed by DatabasePool outside transactions.
        return rawSQL
            .components(separatedBy: .newlines)
            .filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                return !trimmed.hasPrefix("PRAGMA JOURNAL_MODE")
            }
            .joined(separator: "\n")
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

    /// Fetches a contact's channels in canonical order:
    /// `is_primary DESC`, channel type `sort_order ASC`, channel `sort_order ASC`, `id ASC`.
    func fetchChannels(for contactId: Int64, in db: Database) throws -> [ContactChannel] {
        try ContactChannel.fetchAll(
            db,
            sql: """
            SELECT ch.*
            FROM contact_channels ch
            LEFT JOIN contact_channel_types t ON t.code = ch.type_code
            WHERE ch.contact_id = ?
            ORDER BY ch.is_primary DESC, COALESCE(t.sort_order, 9999) ASC, ch.sort_order ASC, ch.id ASC
            """,
            arguments: [contactId]
        )
    }

    @discardableResult
    func addChannel(_ input: NormalizedChannelInput, to contactId: Int64, in db: Database) throws -> ContactChannel {
        if let existing = try ContactChannel
            .filter(Column("contact_id") == contactId && Column("type_code") == input.typeCode && Column("value") == input.value)
            .fetchOne(db) {
            return existing
        }
        let hasPrimary = try ContactChannel
            .filter(Column("contact_id") == contactId && Column("is_primary") == true)
            .fetchCount(db) > 0
        var channel = ContactChannel(
            contactId: contactId,
            typeCode: input.typeCode,
            value: input.value,
            isPrimary: !hasPrimary
        )
        try channel.insert(db)
        try reindexContact(contactId: contactId, in: db)
        return channel
    }

    @discardableResult
    func addChannel(_ input: NormalizedChannelInput, to contactId: Int64) throws -> ContactChannel {
        try dbWriter.write { db in
            try addChannel(input, to: contactId, in: db)
        }
    }

    /// Atomically promotes `channelId` to the sole primary channel for `contactId`.
    func setPrimaryChannel(channelId: Int64, contactId: Int64, in db: Database) throws {
        guard let target = try ContactChannel.fetchOne(db, key: channelId),
              target.contactId == contactId else {
            throw DatabaseError.invalidDatabaseArgument("Способ связи не найден.")
        }
        try db.execute(
            sql: "UPDATE contact_channels SET is_primary = 0 WHERE contact_id = ?",
            arguments: [contactId]
        )
        try db.execute(
            sql: "UPDATE contact_channels SET is_primary = 1 WHERE id = ? AND contact_id = ?",
            arguments: [channelId, contactId]
        )
    }

    func setPrimaryChannel(channelId: Int64, contactId: Int64) throws {
        try dbWriter.write { db in
            try setPrimaryChannel(channelId: channelId, contactId: contactId, in: db)
        }
    }

    /// Atomically finds or inserts a channel for `(contactId, typeCode, value)` and promotes it to the sole primary channel.
    @discardableResult
    func promoteChannelToPrimary(
        contactId: Int64,
        typeCode: String,
        value: String,
        sortOrder: Int = 0,
        in db: Database
    ) throws -> ContactChannel {
        let target: ContactChannel
        if let existing = try ContactChannel
            .filter(Column("contact_id") == contactId && Column("type_code") == typeCode && Column("value") == value)
            .fetchOne(db) {
            target = existing
        } else {
            var channel = ContactChannel(
                contactId: contactId,
                typeCode: typeCode,
                value: value,
                isPrimary: false,
                sortOrder: sortOrder
            )
            try channel.insert(db)
            target = channel
        }
        guard let channelId = target.id else {
            throw DatabaseError.invalidDatabaseArgument("Способ связи не найден.")
        }
        try db.execute(
            sql: "UPDATE contact_channels SET is_primary = 0 WHERE contact_id = ?",
            arguments: [contactId]
        )
        try db.execute(
            sql: "UPDATE contact_channels SET is_primary = 1 WHERE id = ? AND contact_id = ?",
            arguments: [channelId, contactId]
        )
        try reindexContact(contactId: contactId, in: db)
        var promoted = target
        promoted.isPrimary = true
        return promoted
    }

    @discardableResult
    func promoteChannelToPrimary(
        contactId: Int64,
        typeCode: String,
        value: String,
        sortOrder: Int = 0
    ) throws -> ContactChannel {
        try dbWriter.write { db in
            try promoteChannelToPrimary(contactId: contactId, typeCode: typeCode, value: value, sortOrder: sortOrder, in: db)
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
