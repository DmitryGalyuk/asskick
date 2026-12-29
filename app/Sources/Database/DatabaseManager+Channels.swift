import GRDB

extension DatabaseManager {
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
}
