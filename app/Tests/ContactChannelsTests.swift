import XCTest
import GRDB
@testable import AssKick

extension AssKickCoreTests {
    func testContactChannelsArePersistedWithNormalizedStrategies() throws {
        let channelTypes = try dbManager.dbWriter.read { db in try ContactChannelType.fetchAll(db) }
        let registry = ContactChannelRegistry(channelTypes: channelTypes)
        let telegramMeta = try XCTUnwrap(registry.meta(for: "telegram"))
        let instagramMeta = try XCTUnwrap(registry.meta(for: "instagram"))
        guard case .success(let telegram) = registry.strategy(for: "telegram")
            .parseManualHandle("  @@Elena_SM ", meta: telegramMeta),
              case .success(let instagram) = registry.strategy(for: "instagram")
            .parseManualHandle("@Elena.Gram", meta: instagramMeta) else {
            return XCTFail("Expected valid handles")
        }
        let draft = ContactDraft(
            fullName: "Елена Смирнова",
            channels: [telegram, instagram]
        )

        let result = try dedupService.saveOrMerge(draft: draft)
        guard case .created(let created) = result else {
            return XCTFail("Expected new contact to be created")
        }

        let contactId = try XCTUnwrap(created.id)
        let savedChannels = try dbManager.dbWriter.read { db in
            try ContactChannel.filter(Column("contact_id") == contactId).fetchAll(db)
        }
        XCTAssertEqual(savedChannels.first(where: { $0.typeCode == "telegram" })?.value, "elena_sm")
        XCTAssertEqual(savedChannels.first(where: { $0.typeCode == "instagram" })?.value, "elena.gram")
    }


    func testChannelRegistryRoutesURLsAndKeepsDottedHandlesAmbiguous() throws {
        let channelTypes = try dbManager.dbWriter.read { db in try ContactChannelType.fetchAll(db) }
        let registry = ContactChannelRegistry(channelTypes: channelTypes)
        XCTAssertEqual(registry.evaluate("https://www.instagram.com/Anna.Gram/"),
                       .channel(.init(typeCode: "instagram", value: "anna.gram")))
        XCTAssertEqual(registry.evaluate("ivan.petrov"), .ambiguous(["telegram","instagram","threads","youtube","tiktok","linkedin","facebook","link"]))
        XCTAssertEqual(registry.evaluate("@ivan.petrov"), .ambiguous(["telegram","instagram","threads","youtube","tiktok","linkedin","facebook"]))
        XCTAssertEqual(registry.evaluate("https://www.linkedin.com/company/acme/"),
                       .channel(.init(typeCode: "link", value: "https://www.linkedin.com/company/acme")))
        XCTAssertEqual(registry.evaluate("https://vm.tiktok.com/abc"), .error("Короткие ссылки TikTok не поддерживаются"))
    }


    func testChannelRegistryDoesNotMisclassifyNumericURLsAndHandlesAsPhone() throws {
        let channelTypes = try dbManager.dbWriter.read { db in try ContactChannelType.fetchAll(db) }
        let registry = ContactChannelRegistry(channelTypes: channelTypes)

        XCTAssertEqual(
            registry.evaluate("https://www.facebook.com/profile.php?id=100012345678901"),
            .channel(.init(typeCode: "facebook", value: "profile.php?id=100012345678901"))
        )
        XCTAssertEqual(
            registry.evaluate("https://wa.me/48500123456"),
            .channel(.init(typeCode: "whatsapp", value: "48500123456"))
        )
        XCTAssertEqual(
            registry.evaluate("viber://chat/?number=%2B48500123456"),
            .channel(.init(typeCode: "viber", value: "48500123456"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.youtube.com/watch?v=12345678901"),
            .channel(.init(typeCode: "youtube", value: "https://www.youtube.com/watch?v=12345678901"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.tiktok.com/@user/video/7123456789012345678"),
            .channel(.init(typeCode: "tiktok", value: "user"))
        )
        XCTAssertEqual(
            registry.evaluate("anna_19905"),
            .ambiguous(["telegram","instagram","threads","youtube","tiktok","linkedin","facebook"])
        )

        XCTAssertNil(Normalization.normalizePhone("anna_19905"))
        XCTAssertNil(Normalization.normalizePhone("https://wa.me/48500123456"))
        XCTAssertNil(Normalization.normalizePhone("viber://chat/?number=%2B48500123456"))
        XCTAssertNil(Normalization.normalizePhone("a@b12345.com"))
        XCTAssertEqual(Normalization.normalizePhone("+48 (500) 123-456")?.digits, "48500123456")
    }


    func testEmailRejectsDoubleAtAndEmptyLocalPart() throws {
        let channelTypes = try dbManager.dbWriter.read { db in try ContactChannelType.fetchAll(db) }
        let registry = ContactChannelRegistry(channelTypes: channelTypes)
        let emailMeta = try XCTUnwrap(registry.meta(for: "email"))

        if case .success = EmailChannelStrategy().parseAndNormalize("a@@example.com", meta: emailMeta) {
            XCTFail("Expected double-@ email to fail")
        }
        if case .success = EmailChannelStrategy().parseAndNormalize("@example.com", meta: emailMeta) {
            XCTFail("Expected empty local-part email to fail")
        }
        if case .channel(let input) = registry.evaluate("a@@example.com"), input.typeCode == "email" {
            XCTFail("Registry must not classify double-@ input as email")
        }
    }


    func testThreadsRejectsSubdomainSpoofing() throws {
        let channelTypes = try dbManager.dbWriter.read { db in try ContactChannelType.fetchAll(db) }
        let registry = ContactChannelRegistry(channelTypes: channelTypes)
        let threadsMeta = try XCTUnwrap(registry.meta(for: "threads"))

        XCTAssertEqual(
            registry.evaluate("https://threads.net/@anna"),
            .channel(.init(typeCode: "threads", value: "anna"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.threads.com/@anna"),
            .channel(.init(typeCode: "threads", value: "anna"))
        )
        XCTAssertEqual(
            registry.evaluate("https://threads.net.evil.com/@anna"),
            .channel(.init(typeCode: "link", value: "https://threads.net.evil.com/@anna"))
        )
        XCTAssertEqual(
            registry.evaluate("https://evil.threads.net/@anna"),
            .channel(.init(typeCode: "link", value: "https://evil.threads.net/@anna"))
        )
        if case .success = ThreadsChannelStrategy().parseAndNormalize("https://threads.net.evil.com/@anna", meta: threadsMeta) {
            XCTFail("Expected spoofed threads host to fail")
        }
        if case .success = ThreadsChannelStrategy().parseAndNormalize("https://evil.threads.net/@anna", meta: threadsMeta) {
            XCTFail("Expected unauthorized threads subdomain to fail")
        }
    }


    func testPhoneDerivedChipsHaveUniqueIDsAcrossMultiplePhones() {
        let strategy = PhoneChannelStrategy()
        let first = ContactChannel(contactId: 1, typeCode: "phone", value: "48500111222")
        let second = ContactChannel(contactId: 1, typeCode: "phone", value: "48500333444")

        let chips = [first, second].flatMap {
            strategy.derivedChips(from: $0, existingTypeCodes: [])
        }
        XCTAssertEqual(chips.count, 6)
        XCTAssertEqual(Set(chips.map(\.id)).count, 6)
    }


    @MainActor
    func testAddPhoneDetectsCountryAndPreservesExistingCountry() throws {
        let poland = try dbManager.saveContact(Contact(fullName: "Phone Poland"))
        let kazakhstan = try dbManager.saveContact(Contact(fullName: "Phone Kazakhstan"))
        let preserved = try dbManager.saveContact(Contact(fullName: "Preserve Belarus", countryCode: "BY"))
        let store = CRMStore(databaseManager: dbManager)

        store.addChannel(NormalizedChannelInput(typeCode: "phone", value: "48500123456"), to: try XCTUnwrap(poland.id))
        store.addChannel(NormalizedChannelInput(typeCode: "phone", value: "77011234567"), to: try XCTUnwrap(kazakhstan.id))
        store.addChannel(NormalizedChannelInput(typeCode: "phone", value: "48500123456"), to: try XCTUnwrap(preserved.id))

        let saved = try dbManager.dbWriter.read { db in
            try Contact.fetchAll(db)
        }
        XCTAssertEqual(saved.first { $0.id == poland.id }?.countryCode, "PL")
        XCTAssertEqual(saved.first { $0.id == kazakhstan.id }?.countryCode, "KZ")
        XCTAssertEqual(saved.first { $0.id == preserved.id }?.countryCode, "BY")
    }


    private func makeChannelRegistry() throws -> ContactChannelRegistry {
        let types = try dbManager.dbWriter.read { db in
            try ContactChannelType.filter(Column("is_active") == true).order(Column("sort_order").asc).fetchAll(db)
        }
        return ContactChannelRegistry(channelTypes: types)
    }


    func testChannelNormalizationSocialURLsAndHandles() throws {
        let registry = try makeChannelRegistry()

        // Telegram
        XCTAssertEqual(
            registry.evaluate("https://t.me/SomeUser?start=1"),
            .channel(NormalizedChannelInput(typeCode: "telegram", value: "someuser"))
        )
        let tgMeta = try XCTUnwrap(registry.meta(for: "telegram"))
        XCTAssertEqual(
            try registry.strategy(for: "telegram").parseManualHandle("@SomeUser", meta: tgMeta).get(),
            NormalizedChannelInput(typeCode: "telegram", value: "someuser")
        )

        // Instagram
        XCTAssertEqual(
            registry.evaluate("https://www.instagram.com/Jane.Doe/"),
            .channel(NormalizedChannelInput(typeCode: "instagram", value: "jane.doe"))
        )
        let igMeta = try XCTUnwrap(registry.meta(for: "instagram"))
        XCTAssertEqual(
            try registry.strategy(for: "instagram").parseManualHandle("@Jane.Doe", meta: igMeta).get(),
            NormalizedChannelInput(typeCode: "instagram", value: "jane.doe")
        )
        XCTAssertEqual(
            registry.evaluate("https://www.instagram.com/p/ABC123/"),
            .channel(NormalizedChannelInput(typeCode: "link", value: "https://www.instagram.com/p/ABC123"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.instagram.com/reel/XYZ789/"),
            .channel(NormalizedChannelInput(typeCode: "link", value: "https://www.instagram.com/reel/XYZ789"))
        )

        // TikTok
        XCTAssertEqual(
            registry.evaluate("https://www.tiktok.com/@Chef.Name/video/123?lang=en"),
            .channel(NormalizedChannelInput(typeCode: "tiktok", value: "chef.name"))
        )
        let ttMeta = try XCTUnwrap(registry.meta(for: "tiktok"))
        XCTAssertEqual(
            try registry.strategy(for: "tiktok").parseManualHandle("@Chef.Name", meta: ttMeta).get(),
            NormalizedChannelInput(typeCode: "tiktok", value: "chef.name")
        )
        if case .error(let msg) = registry.evaluate("https://vm.tiktok.com/ZM12345/") {
            XCTAssertTrue(msg.contains("TikTok"))
        } else {
            XCTFail("Expected explicit error for vm.tiktok.com")
        }
        if case .error(let msg) = registry.evaluate("https://vt.tiktok.com/ZS98765/") {
            XCTAssertTrue(msg.contains("TikTok"))
        } else {
            XCTFail("Expected explicit error for vt.tiktok.com")
        }

        // LinkedIn
        XCTAssertEqual(
            registry.evaluate("https://pl.linkedin.com/in/Jan-Kowalski/"),
            .channel(NormalizedChannelInput(typeCode: "linkedin", value: "jan-kowalski"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.linkedin.com/company/AcmeCorp/"),
            .channel(NormalizedChannelInput(typeCode: "link", value: "https://www.linkedin.com/company/AcmeCorp"))
        )

        // Facebook
        XCTAssertEqual(
            registry.evaluate("https://m.facebook.com/IvanPetrov"),
            .channel(NormalizedChannelInput(typeCode: "facebook", value: "ivanpetrov"))
        )
        XCTAssertEqual(
            registry.evaluate("https://fb.com/MariaS"),
            .channel(NormalizedChannelInput(typeCode: "facebook", value: "marias"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.facebook.com/profile.php?id=1000123456"),
            .channel(NormalizedChannelInput(typeCode: "facebook", value: "profile.php?id=1000123456"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.facebook.com/share/p/AbC123/"),
            .channel(NormalizedChannelInput(typeCode: "link", value: "https://www.facebook.com/share/p/AbC123"))
        )
    }


    func testChannelNewerTypesTemplateAndDottedPhones() throws {
        let registry = try makeChannelRegistry()

        // Threads
        XCTAssertEqual(
            registry.evaluate("https://www.threads.net/@SomeUser"),
            .channel(NormalizedChannelInput(typeCode: "threads", value: "someuser"))
        )
        XCTAssertEqual(
            registry.evaluate("https://threads.com/@OtherUser"),
            .channel(NormalizedChannelInput(typeCode: "threads", value: "otheruser"))
        )
        let threadsMeta = try XCTUnwrap(registry.meta(for: "threads"))
        XCTAssertEqual(
            try registry.strategy(for: "threads").parseManualHandle("@ThreadsHandle", meta: threadsMeta).get(),
            NormalizedChannelInput(typeCode: "threads", value: "threadshandle")
        )

        // YouTube
        let ytMeta = try XCTUnwrap(registry.meta(for: "youtube"))
        XCTAssertEqual(
            try registry.strategy(for: "youtube").parseManualHandle("@MyChannel", meta: ytMeta).get(),
            NormalizedChannelInput(typeCode: "youtube", value: "https://www.youtube.com/@mychannel")
        )
        XCTAssertEqual(
            registry.evaluate("https://www.youtube.com/@CoolCreator"),
            .channel(NormalizedChannelInput(typeCode: "youtube", value: "https://www.youtube.com/@CoolCreator"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.youtube.com/channel/UC_x5XG1OV2P6uZZ5FSM9Ttw"),
            .channel(NormalizedChannelInput(typeCode: "youtube", value: "https://www.youtube.com/channel/UC_x5XG1OV2P6uZZ5FSM9Ttw"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.youtube.com/c/SomeBrand"),
            .channel(NormalizedChannelInput(typeCode: "youtube", value: "https://www.youtube.com/c/SomeBrand"))
        )
        XCTAssertEqual(
            registry.evaluate("https://www.youtube.com/user/LegacyUser"),
            .channel(NormalizedChannelInput(typeCode: "youtube", value: "https://www.youtube.com/user/LegacyUser"))
        )
        XCTAssertEqual(
            registry.evaluate("https://youtu.be/dQw4w9WgXcQ?t=42"),
            .channel(NormalizedChannelInput(typeCode: "youtube", value: "https://youtu.be/dQw4w9WgXcQ?t=42"))
        )

        // WhatsApp & Viber
        XCTAssertEqual(
            registry.evaluate("https://wa.me/48501234567"),
            .channel(NormalizedChannelInput(typeCode: "whatsapp", value: "48501234567"))
        )
        XCTAssertEqual(
            registry.evaluate("https://api.whatsapp.com/send?phone=48501234567&text=Hi"),
            .channel(NormalizedChannelInput(typeCode: "whatsapp", value: "48501234567"))
        )
        XCTAssertEqual(
            registry.evaluate("viber://chat/?number=%2B48501234567"),
            .channel(NormalizedChannelInput(typeCode: "viber", value: "48501234567"))
        )

        // GenericLink
        XCTAssertEqual(
            registry.evaluate("https://Example.COM/PathCase?Foo=Bar"),
            .channel(NormalizedChannelInput(typeCode: "link", value: "https://example.com/PathCase?Foo=Bar"))
        )
        XCTAssertEqual(
            registry.evaluate("https://example.com/"),
            .channel(NormalizedChannelInput(typeCode: "link", value: "https://example.com"))
        )
        for bad in ["javascript:alert(1)", "file:///etc/passwd", "mailto:test@example.com", "data:text/plain,hi", "bareword"] {
            if bad == "bareword" {
                if case .ambiguous(let choices) = registry.evaluate(bad) {
                    XCTAssertFalse(choices.contains("link"))
                } else {
                    XCTFail("Expected ambiguous without link for \(bad)")
                }
            } else {
                let linkMeta = try XCTUnwrap(registry.meta(for: "link"))
                if case .success = registry.strategy(for: "link").parseAndNormalize(bad, meta: linkMeta) {
                    XCTFail("Expected GenericLink to reject \(bad)")
                }
            }
        }

        // TemplateChannelStrategy
        let customMeta = ContactChannelType(
            code: "vk_custom",
            title: "VK",
            icon: "link",
            urlTemplate: "https://example.com/u?id={value}",
            matchRegex: "^[a-z0-9._-]+$",
            sortOrder: 99,
            isActive: true
        )
        let templateStrategy = registry.strategy(for: "vk_custom")
        if case .success = templateStrategy.parseAndNormalize("Bad Space", meta: customMeta) {
            XCTFail("Expected regex rejection for invalid template value")
        }
        let encodedChannel = ContactChannel(contactId: 1, typeCode: "vk_custom", value: "a&b+c=d/e")
        XCTAssertEqual(
            templateStrategy.openURL(for: encodedChannel, meta: customMeta)?.absoluteString,
            "https://example.com/u?id=a%26b%2Bc%3Dd%2Fe"
        )
        let directURLChannel = ContactChannel(contactId: 1, typeCode: "vk_custom", value: "https://example.com/direct?x=1")
        XCTAssertEqual(
            templateStrategy.openURL(for: directURLChannel, meta: customMeta)?.absoluteString,
            "https://example.com/direct?x=1"
        )

        // Dotted phone vs dotted handle vs domain
        XCTAssertEqual(
            registry.evaluate("48.501.234.567"),
            .channel(NormalizedChannelInput(typeCode: "phone", value: "48501234567"))
        )
        XCTAssertNil(Normalization.normalizePhone("12.34.5"))
        XCTAssertNil(Normalization.normalizePhone("ivan.petrov"))
        XCTAssertNil(Normalization.normalizePhone("123.456.com"))
        if case .ambiguous(let choices) = registry.evaluate("ivan.petrov") {
            XCTAssertTrue(choices.contains("telegram"))
        } else {
            XCTFail("Expected ambiguous for dotted handle ivan.petrov")
        }
    }


    func testMessengerDeepLinksAndFallbackURLs() throws {
        let store = CRMStore(databaseManager: dbManager)
        let registry = store.channelRegistry

        let tgMeta = try XCTUnwrap(registry.meta(for: "telegram"))
        let waMeta = try XCTUnwrap(registry.meta(for: "whatsapp"))
        let viberMeta = try XCTUnwrap(registry.meta(for: "viber"))

        let tgStrategy = registry.strategy(for: "telegram")
        let waStrategy = registry.strategy(for: "whatsapp")
        let viberStrategy = registry.strategy(for: "viber")

        // Telegram handles
        for value in ["ivan", "@ivan"] {
            let channel = ContactChannel(contactId: 1, typeCode: "telegram", value: value)
            XCTAssertEqual(tgStrategy.openURL(for: channel, meta: tgMeta)?.absoluteString, "tg://resolve?domain=ivan")
            XCTAssertEqual(tgStrategy.fallbackOpenURL(for: channel, meta: tgMeta)?.absoluteString, "https://t.me/ivan")
            XCTAssertTrue(tgStrategy.commands(for: channel, meta: tgMeta).contains(where: { $0.id == "copyURL" }))
        }

        // Telegram phones
        for value in ["+48501234567", "48501234567"] {
            let channel = ContactChannel(contactId: 1, typeCode: "telegram", value: value)
            XCTAssertEqual(tgStrategy.openURL(for: channel, meta: tgMeta)?.absoluteString, "tg://resolve?phone=48501234567")
            XCTAssertEqual(tgStrategy.fallbackOpenURL(for: channel, meta: tgMeta)?.absoluteString, "https://t.me/+48501234567")
            XCTAssertTrue(tgStrategy.commands(for: channel, meta: tgMeta).contains(where: { $0.id == "copyURL" }))
        }

        // WhatsApp
        for value in ["48501234567", "+48501234567"] {
            let channel = ContactChannel(contactId: 1, typeCode: "whatsapp", value: value)
            XCTAssertEqual(waStrategy.openURL(for: channel, meta: waMeta)?.absoluteString, "whatsapp://send?phone=48501234567")
            XCTAssertEqual(waStrategy.fallbackOpenURL(for: channel, meta: waMeta)?.absoluteString, "https://wa.me/48501234567")
            XCTAssertTrue(waStrategy.commands(for: channel, meta: waMeta).contains(where: { $0.id == "copyURL" }))
        }

        // Viber (exact %2B encoding)
        for value in ["48501234567", "+48501234567"] {
            let channel = ContactChannel(contactId: 1, typeCode: "viber", value: value)
            XCTAssertEqual(viberStrategy.openURL(for: channel, meta: viberMeta)?.absoluteString, "viber://chat?number=%2B48501234567")
            XCTAssertNil(viberStrategy.fallbackOpenURL(for: channel, meta: viberMeta))
            XCTAssertTrue(viberStrategy.commands(for: channel, meta: viberMeta).contains(where: { $0.id == "copyURL" }))
        }

        // Legacy full URLs pass through openURL with nil fallback
        let tgLegacy = ContactChannel(contactId: 1, typeCode: "telegram", value: "https://t.me/legacy_user")
        XCTAssertEqual(tgStrategy.openURL(for: tgLegacy, meta: tgMeta)?.absoluteString, "https://t.me/legacy_user")
        XCTAssertNil(tgStrategy.fallbackOpenURL(for: tgLegacy, meta: tgMeta))

        let waLegacy = ContactChannel(contactId: 1, typeCode: "whatsapp", value: "https://wa.me/48501234567")
        XCTAssertEqual(waStrategy.openURL(for: waLegacy, meta: waMeta)?.absoluteString, "https://wa.me/48501234567")
        XCTAssertNil(waStrategy.fallbackOpenURL(for: waLegacy, meta: waMeta))

        let viberLegacy = ContactChannel(contactId: 1, typeCode: "viber", value: "http://example.com/viber")
        XCTAssertEqual(viberStrategy.openURL(for: viberLegacy, meta: viberMeta)?.absoluteString, "http://example.com/viber")
        XCTAssertNil(viberStrategy.fallbackOpenURL(for: viberLegacy, meta: viberMeta))

        // Empty / whitespace values return nil
        for empty in ["", "   \n\t  "] {
            let tgEmpty = ContactChannel(contactId: 1, typeCode: "telegram", value: empty)
            XCTAssertNil(tgStrategy.openURL(for: tgEmpty, meta: tgMeta))
            XCTAssertNil(tgStrategy.fallbackOpenURL(for: tgEmpty, meta: tgMeta))

            let waEmpty = ContactChannel(contactId: 1, typeCode: "whatsapp", value: empty)
            XCTAssertNil(waStrategy.openURL(for: waEmpty, meta: waMeta))
            XCTAssertNil(waStrategy.fallbackOpenURL(for: waEmpty, meta: waMeta))

            let viberEmpty = ContactChannel(contactId: 1, typeCode: "viber", value: empty)
            XCTAssertNil(viberStrategy.openURL(for: viberEmpty, meta: viberMeta))
            XCTAssertNil(viberStrategy.fallbackOpenURL(for: viberEmpty, meta: viberMeta))
        }

        // TemplateChannelStrategy remains unchanged with nil fallback
        let customMeta = ContactChannelType(
            code: "vk_custom",
            title: "VK",
            icon: "link",
            urlTemplate: "https://example.com/u?id={value}",
            matchRegex: nil,
            sortOrder: 99,
            isActive: true
        )
        let templateStrategy = registry.strategy(for: "vk_custom")
        let customChannel = ContactChannel(contactId: 1, typeCode: "vk_custom", value: "user1")
        XCTAssertEqual(templateStrategy.openURL(for: customChannel, meta: customMeta)?.absoluteString, "https://example.com/u?id=user1")
        XCTAssertNil(templateStrategy.fallbackOpenURL(for: customChannel, meta: customMeta))
    }


    func testPrimaryChannelSwitchingOrderingAndDeletePromotion() throws {
        let store = CRMStore(databaseManager: dbManager)
        let contact = try makeStoreContact("Тест Основной")
        let contactId = try XCTUnwrap(contact.id)

        XCTAssertTrue(store.addChannel(NormalizedChannelInput(typeCode: "email", value: "first@example.com"), to: contactId))
        XCTAssertTrue(store.addChannel(NormalizedChannelInput(typeCode: "phone", value: "48501234567"), to: contactId))
        XCTAssertTrue(store.addChannel(NormalizedChannelInput(typeCode: "telegram", value: "myhandle"), to: contactId))

        var channels = try dbManager.dbWriter.read { db in
            try dbManager.fetchChannels(for: contactId, in: db)
        }
        XCTAssertEqual(channels.count, 3)
        XCTAssertEqual(channels.filter(\.isPrimary).count, 1)
        XCTAssertEqual(channels.first?.typeCode, "email")
        XCTAssertEqual(channels.first?.isPrimary, true)

        // Phone has lower type sort_order than telegram, so without primary they follow type order
        let phone = try XCTUnwrap(channels.first(where: { $0.typeCode == "phone" }))
        let phoneId = try XCTUnwrap(phone.id)
        let tg = try XCTUnwrap(channels.first(where: { $0.typeCode == "telegram" }))

        // Commands: setPrimary only on non-primary channels
        let emailMeta = try XCTUnwrap(store.channelRegistry.meta(for: "email"))
        let tgMeta = try XCTUnwrap(store.channelRegistry.meta(for: "telegram"))
        XCTAssertFalse(store.channelRegistry.strategy(for: "email").commands(for: channels[0], meta: emailMeta).contains(where: { $0.id == "setPrimary" }))
        XCTAssertTrue(store.channelRegistry.strategy(for: "telegram").commands(for: tg, meta: tgMeta).contains(where: { $0.id == "setPrimary" }))

        // Atomic switch
        XCTAssertTrue(store.setPrimaryChannel(channelId: phoneId, contactId: contactId))
        channels = try dbManager.dbWriter.read { db in
            try dbManager.fetchChannels(for: contactId, in: db)
        }
        XCTAssertEqual(channels.filter(\.isPrimary).count, 1)
        XCTAssertEqual(channels.first?.id, phoneId)

        // Delete primary promotes next channel by canonical order (telegram vs email by type sort_order)
        let expectedPromoted = channels[1].id
        store.deleteChannel(channels[0])
        channels = try dbManager.dbWriter.read { db in
            try dbManager.fetchChannels(for: contactId, in: db)
        }
        XCTAssertEqual(channels.count, 2)
        XCTAssertEqual(channels.filter(\.isPrimary).count, 1)
        XCTAssertEqual(channels.first?.id, expectedPromoted)
        XCTAssertEqual(channels.first?.isPrimary, true)
    }


    func testPromoteDerivedChannelToPrimary() throws {
        let store = CRMStore(databaseManager: dbManager)
        let contact = try makeStoreContact("Тест Продвижения")
        let contactId = try XCTUnwrap(contact.id)

        XCTAssertTrue(store.addChannel(NormalizedChannelInput(typeCode: "phone", value: "48501234567"), to: contactId))

        func fetchChannels() throws -> [ContactChannel] {
            try dbManager.dbWriter.read { db in
                try dbManager.fetchChannels(for: contactId, in: db)
            }
        }

        func derivedChips(for channels: [ContactChannel]) -> [DerivedChannelChip] {
            let existingTypeCodes = Set(channels.map(\.typeCode))
            return channels.flatMap { ch in
                store.channelRegistry.strategy(for: ch.typeCode)
                    .derivedChips(from: ch, existingTypeCodes: existingTypeCodes)
            }
        }

        var channels = try fetchChannels()
        XCTAssertEqual(channels.count, 1)
        XCTAssertEqual(channels[0].typeCode, "phone")
        XCTAssertTrue(channels[0].isPrimary)
        XCTAssertEqual(Set(derivedChips(for: channels).map(\.typeCode)), Set(["whatsapp", "viber", "telegram"]))

        // Promote derived whatsapp -> materializes row, demotes phone, hides whatsapp from derivedChips
        XCTAssertTrue(store.promoteChannelToPrimary(contactId: contactId, typeCode: "whatsapp", value: "48501234567"))
        channels = try fetchChannels()
        XCTAssertEqual(channels.count, 2)
        XCTAssertEqual(channels.filter(\.isPrimary).count, 1)
        let whatsapp = try XCTUnwrap(channels.first(where: { $0.typeCode == "whatsapp" }))
        let phone = try XCTUnwrap(channels.first(where: { $0.typeCode == "phone" }))
        XCTAssertEqual(whatsapp.value, "48501234567")
        XCTAssertTrue(whatsapp.isPrimary)
        XCTAssertFalse(phone.isPrimary)
        XCTAssertEqual(Set(derivedChips(for: channels).map(\.typeCode)), Set(["viber", "telegram"]))

        // CalendarExportService selects promoted WhatsApp primary channel
        let reminder = Reminder(id: 100, contactId: contactId, dueAt: 1_797_350_400, title: "Проверка WA")
        let titles = Dictionary(uniqueKeysWithValues: store.channelRegistry.channelTypes.map { ($0.code, $0.title) })
        let ics = CalendarExportService.makeICSContent(
            reminder: reminder,
            contact: contact,
            channels: channels,
            channelTitles: titles
        )
        let expectedWhatsAppTitle = try XCTUnwrap(titles["whatsapp"])
        XCTAssertTrue(ics.contains("Способ связи: \(expectedWhatsAppTitle) — +48501234567"))

        // copyValue formats numeric whatsapp/viber with leading '+' and leaves legacy URLs untouched
        let waMeta = try XCTUnwrap(store.channelRegistry.meta(for: "whatsapp"))
        let waStrategy = store.channelRegistry.strategy(for: "whatsapp")
        XCTAssertEqual(waStrategy.copyValue(for: whatsapp, meta: waMeta), "+48501234567")
        let waLegacyURL = ContactChannel(id: nil, contactId: contactId, typeCode: "whatsapp", value: "https://wa.me/48501234567", isPrimary: false, sortOrder: 0)
        XCTAssertEqual(waStrategy.copyValue(for: waLegacyURL, meta: waMeta), "https://wa.me/48501234567")

        let viberMeta = try XCTUnwrap(store.channelRegistry.meta(for: "viber"))
        let viberStrategy = store.channelRegistry.strategy(for: "viber")
        let viberNumeric = ContactChannel(id: nil, contactId: contactId, typeCode: "viber", value: "48501234567", isPrimary: false, sortOrder: 0)
        XCTAssertEqual(viberStrategy.copyValue(for: viberNumeric, meta: viberMeta), "+48501234567")
        let viberLegacyURL = ContactChannel(id: nil, contactId: contactId, typeCode: "viber", value: "https://viber.click/48501234567", isPrimary: false, sortOrder: 0)
        XCTAssertEqual(viberStrategy.copyValue(for: viberLegacyURL, meta: viberMeta), "https://viber.click/48501234567")

        // CalendarExportService formats numeric phone/whatsapp/viber with '+' and does not double-prefix '++'
        let phonePrefixed = ContactChannel(id: 1, contactId: contactId, typeCode: "phone", value: "+48501234567", isPrimary: true, sortOrder: 0)
        let icsPhonePrefixed = CalendarExportService.makeICSContent(reminder: reminder, contact: contact, channels: [phonePrefixed], channelTitles: titles)
        XCTAssertTrue(icsPhonePrefixed.contains("— +48501234567"))
        XCTAssertFalse(icsPhonePrefixed.contains("++48501234567"))

        let icsPhoneNumeric = CalendarExportService.makeICSContent(reminder: reminder, contact: contact, channels: [phone], channelTitles: titles)
        XCTAssertTrue(icsPhoneNumeric.contains("— +48501234567"))

        let viberPrimary = ContactChannel(id: 2, contactId: contactId, typeCode: "viber", value: "48501234567", isPrimary: true, sortOrder: 0)
        let icsViberNumeric = CalendarExportService.makeICSContent(reminder: reminder, contact: contact, channels: [viberPrimary], channelTitles: titles)
        let expectedViberTitle = try XCTUnwrap(titles["viber"])
        XCTAssertTrue(icsViberNumeric.contains("Способ связи: \(expectedViberTitle) — +48501234567"))

        // Promote phone-derived telegram -> stores +digits cleanly and yields phone tg:// and t.me URLs
        XCTAssertTrue(store.promoteChannelToPrimary(contactId: contactId, typeCode: "telegram", value: "+48501234567"))
        channels = try fetchChannels()
        XCTAssertEqual(channels.count, 3)
        XCTAssertEqual(channels.filter(\.isPrimary).count, 1)
        let telegram = try XCTUnwrap(channels.first(where: { $0.typeCode == "telegram" }))
        XCTAssertEqual(telegram.value, "+48501234567")
        XCTAssertTrue(telegram.isPrimary)
        let tgMeta = try XCTUnwrap(store.channelRegistry.meta(for: "telegram"))
        let tgStrategy = store.channelRegistry.strategy(for: "telegram")
        XCTAssertEqual(tgStrategy.openURL(for: telegram, meta: tgMeta)?.absoluteString, "tg://resolve?phone=48501234567")
        XCTAssertEqual(tgStrategy.fallbackOpenURL(for: telegram, meta: tgMeta)?.absoluteString, "https://t.me/+48501234567")

        // Promoting an already-existing (contactId, typeCode, value) reuses the row (no duplicate)
        let whatsappId = whatsapp.id
        XCTAssertTrue(store.promoteChannelToPrimary(contactId: contactId, typeCode: "whatsapp", value: "48501234567"))
        channels = try fetchChannels()
        XCTAssertEqual(channels.count, 3)
        XCTAssertEqual(channels.filter(\.isPrimary).count, 1)
        let repromotedWhatsApp = try XCTUnwrap(channels.first(where: { $0.typeCode == "whatsapp" }))
        XCTAssertEqual(repromotedWhatsApp.id, whatsappId)
        XCTAssertTrue(repromotedWhatsApp.isPrimary)

        // Deleting promoted whatsapp promotes phone back to primary and whatsapp reappears in derivedChips
        store.deleteChannel(repromotedWhatsApp)
        channels = try fetchChannels()
        XCTAssertEqual(channels.count, 2)
        XCTAssertEqual(channels.filter(\.isPrimary).count, 1)
        XCTAssertEqual(channels.first?.typeCode, "phone")
        XCTAssertEqual(channels.first?.isPrimary, true)
        XCTAssertEqual(Set(derivedChips(for: channels).map(\.typeCode)), Set(["whatsapp", "viber"]))
    }

}
