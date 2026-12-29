import Foundation
import GRDB

extension CRMStore {
    // MARK: - Contact Actions

    @discardableResult
    func updateContact(_ contact: Contact) -> Bool {
        do {
            let isNewContact = contact.id == nil
            var normalized = contact
            normalized.countryCode = CountryCatalog.normalize(contact.countryCode ?? "")
            let canonicalCity = CityCatalog.canonicalize(
                Normalization.nilIfBlank(contact.city) ?? "",
                countryCode: normalized.countryCode
            )
            normalized.city = Normalization.nilIfBlank(canonicalCity.city)
            let saved = try databaseManager.saveContact(normalized)
            if let contactId = saved.id {
                if isNewContact {
                    refreshContactListItem(contactId: contactId)
                } else {
                    handleContactListMutation(for: contactId)
                }
            }
            inspectorStore.updateContact(saved)
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func addChannel(_ input: NormalizedChannelInput, to contactId: Int64) -> Bool {
        do {
            try databaseManager.dbWriter.write { db in
                let existing = try ContactChannel
                    .filter(Column("contact_id") == contactId
                            && Column("type_code") == input.typeCode
                            && Column("value") == input.value)
                    .fetchOne(db)
                guard existing == nil else {
                    throw DatabaseError.invalidDatabaseArgument("Такой способ связи уже добавлен.")
                }
                _ = try databaseManager.addChannel(input, to: contactId, in: db)
                guard input.typeCode == "phone" else { return }
                guard var contact = try Contact.fetchOne(db, key: contactId),
                      Normalization.nilIfBlank(contact.countryCode) == nil,
                      let detected = CountryCatalog.detectCountry(fromPhone: "+\(input.value)") else {
                    return
                }
                contact.countryCode = detected
                _ = try databaseManager.saveContact(contact, in: db)
            }
            handleContactListMutation(for: contactId)
            refreshInspectorChannels(for: contactId)
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func updateChannel(id: Int64, input: NormalizedChannelInput, contactId: Int64) -> Bool {
        do {
            try databaseManager.dbWriter.write { db in
                let duplicate = try ContactChannel
                    .filter(Column("contact_id") == contactId
                            && Column("type_code") == input.typeCode
                            && Column("value") == input.value
                            && Column("id") != id)
                    .fetchOne(db)
                guard duplicate == nil else {
                    throw DatabaseError.invalidDatabaseArgument("Такой способ связи уже добавлен.")
                }
                try db.execute(
                    sql: "UPDATE contact_channels SET type_code = ?, value = ? WHERE id = ? AND contact_id = ?",
                    arguments: [input.typeCode, input.value, id, contactId]
                )
                try databaseManager.reindexContact(contactId: contactId, in: db)
                guard input.typeCode == "phone" else { return }
                guard var contact = try Contact.fetchOne(db, key: contactId),
                      Normalization.nilIfBlank(contact.countryCode) == nil,
                      let detected = CountryCatalog.detectCountry(fromPhone: "+\(input.value)") else {
                    return
                }
                contact.countryCode = detected
                _ = try databaseManager.saveContact(contact, in: db)
            }
            handleContactListMutation(for: contactId)
            refreshInspectorChannels(for: contactId)
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func setPrimaryChannel(channelId: Int64, contactId: Int64) -> Bool {
        do {
            try databaseManager.setPrimaryChannel(channelId: channelId, contactId: contactId)
            handleContactListMutation(for: contactId)
            refreshInspectorChannels(for: contactId)
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func promoteChannelToPrimary(
        contactId: Int64,
        typeCode: String,
        value: String,
        sortOrder: Int = 0
    ) -> Bool {
        guard let meta = channelRegistry.meta(for: typeCode) else {
            lastErrorMessage = "Неизвестный тип способа связи."
            return false
        }
        let normalized: NormalizedChannelInput
        switch channelRegistry.strategy(for: typeCode).parseAndNormalize(value, meta: meta) {
        case .success(let input):
            normalized = input
        case .failure(let error):
            lastErrorMessage = error.localizedDescription
            return false
        }
        do {
            _ = try databaseManager.promoteChannelToPrimary(
                contactId: contactId,
                typeCode: normalized.typeCode,
                value: normalized.value,
                sortOrder: sortOrder
            )
            handleContactListMutation(for: contactId)
            refreshInspectorChannels(for: contactId)
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    func deleteChannel(_ channel: ContactChannel) {
        guard let channelId = channel.id else { return }
        do {
            try databaseManager.dbWriter.write { db in
                let existing = try ContactChannel.fetchOne(db, key: channelId)
                _ = try ContactChannel.deleteOne(db, key: channelId)
                if existing?.isPrimary == true {
                    let remaining = try databaseManager.fetchChannels(for: channel.contactId, in: db)
                    if let nextPrimary = remaining.first, let nextId = nextPrimary.id {
                        try db.execute(
                            sql: "UPDATE contact_channels SET is_primary = 1 WHERE id = ?",
                            arguments: [nextId]
                        )
                    }
                }
                try databaseManager.reindexContact(contactId: channel.contactId, in: db)
            }
            handleContactListMutation(for: channel.contactId)
            refreshInspectorChannels(for: channel.contactId)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }
}
