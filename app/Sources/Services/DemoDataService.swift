import Foundation
import GRDB

/// Populates sample contacts, events, reminders, offers, and interactions for testing the UI.
enum DemoDataService {
    /// Inserts realistic demo data. Safe to call when database is empty or already populated.
    static func loadDemoData(into databaseManager: DatabaseManager = .shared) throws {
        let dedup = DeduplicationService(databaseManager: databaseManager)
        let now = Date()
        let calendar = Calendar.current
        let nowEpoch = Int64(now.timeIntervalSince1970)
        let daySeconds: Int64 = 86_400

        // Upcoming birthday in 5 days for demo verification
        let bdaySoon = calendar.date(byAdding: .day, value: 5, to: now) ?? now
        let bdaySoonComponents = calendar.dateComponents([.day, .month], from: bdaySoon)

        let bdayTodayComponents = calendar.dateComponents([.day, .month], from: now)

        let drafts: [(ContactDraft, Bool)] = [
            (
                ContactDraft(
                    fullName: "Анна Ковалёва",
                    phone: "+48501234567",
                    tgUsername: "anna_kovaleva",
                    igHandle: "anna.wellness.pl",
                    countryCode: "PL",
                    city: "Варшава",
                    birthDay: bdaySoonComponents.day,
                    birthMonth: bdaySoonComponents.month,
                    birthYear: 1992,
                    relationshipLevel: .goodContact,
                    stage: .warming,
                    interestProduct: .yes,
                    interestBusiness: .none,
                    dossierSummary: "Переехала в Варшаву год назад. Ищет качественные витамины и детокс-программу после зимы."
                ),
                false
            ),
            (
                ContactDraft(
                    fullName: "Максим Орлов",
                    phone: "+48602987654",
                    tgUsername: "max_orlov_biz",
                    countryCode: "PL",
                    city: "Варшава",
                    birthDay: 18,
                    birthMonth: 7,
                    birthYear: 1988,
                    relationshipLevel: .close,
                    stage: .partner,
                    interestProduct: .yes,
                    interestBusiness: .yes,
                    dossierSummary: "Активный партнёр в Польше, помогает организовывать оффлайн-встречи в Варшаве."
                ),
                false
            ),
            (
                ContactDraft(
                    fullName: "Елена Морозова",
                    phone: "+4917611223344",
                    tgUsername: "elena_berlin",
                    igHandle: "elena.morozova.de",
                    countryCode: "DE",
                    city: "Берлин",
                    birthDay: bdayTodayComponents.day,
                    birthMonth: bdayTodayComponents.month,
                    birthYear: 1985,
                    relationshipLevel: .goodContact,
                    stage: .client,
                    interestProduct: .yes,
                    interestBusiness: .no,
                    dossierSummary: "Постоянный клиент на программе воды и коллагена. Любит подробные голосовые разборы."
                ),
                false
            ),
            (
                ContactDraft(
                    fullName: "Дмитрий Волков",
                    phone: "+48511333444",
                    tgUsername: "dvolkov_pl",
                    countryCode: "PL",
                    city: "Краков",
                    birthDay: 11,
                    birthMonth: 4,
                    relationshipLevel: .acquaintance,
                    stage: .pitched,
                    interestProduct: .none,
                    interestBusiness: .yes,
                    dossierSummary: "Предприниматель, интересуется дополнительным источником дохода онлайн."
                ),
                false
            ),
            (
                ContactDraft(
                    fullName: "Светлана Белова",
                    phone: "+420777888999",
                    tgUsername: "sveta_prague",
                    countryCode: "CZ",
                    city: "Прага",
                    birthDay: 22,
                    birthMonth: 9,
                    relationshipLevel: .acquaintance,
                    stage: .needFound,
                    interestProduct: .yes,
                    interestBusiness: .none,
                    dossierSummary: "Усталость и нехватка энергии, обсуждали базовый старт."
                ),
                false
            ),
            (
                ContactDraft(
                    fullName: "Артём Громов",
                    phone: "+79165550011",
                    tgUsername: "artem_grom",
                    countryCode: "RU",
                    city: "Москва",
                    relationshipLevel: .unknown,
                    stage: .paused,
                    interestProduct: .no,
                    interestBusiness: .no,
                    dossierSummary: "Просил не писать до весны — сложный период на работе."
                ),
                true
            )
        ]

        var createdContacts: [Contact] = []
        for (draft, isDnd) in drafts {
            let result = try dedup.saveOrMerge(draft: draft, forceCreate: false)
            var contact: Contact
            switch result {
            case .created(let c), .merged(let c, _, _):
                contact = c
            case .needsConfirmation(let candidates):
                if let existing = candidates.first?.contact {
                    contact = existing
                } else if case .created(let forced) = try dedup.saveOrMerge(draft: draft, forceCreate: true) {
                    contact = forced
                } else {
                    continue
                }
            }

            if isDnd && !contact.doNotDisturb {
                contact.doNotDisturb = true
                contact = try databaseManager.saveContact(contact)
            }
            createdContacts.append(contact)
        }

        // Link referral if both contacts exist
        if createdContacts.count >= 4, let referrerId = createdContacts[1].id, var referred = Optional(createdContacts[3]), referred.referredByContactId == nil {
            referred.referredByContactId = referrerId
            createdContacts[3] = try databaseManager.saveContact(referred)
        }

        // Create interactions (only if contacts currently have no interactions, to keep repeated clicks clean)
        if let anna = createdContacts[safe: 0], let annaId = anna.id {
            try databaseManager.recordInteraction(Interaction(
                contactId: annaId,
                source: InteractionSource.telegram.rawValue,
                type: InteractionType.messageOut.rawValue,
                content: "Отправил чек-лист по весеннему детоксу",
                happenedAt: nowEpoch - 3600,
                isMeaningfulTouch: true,
                externalHash: "demo_anna_touch_1"
            ))
            try databaseManager.recordInteraction(Interaction(
                contactId: annaId,
                source: InteractionSource.manual.rawValue,
                type: InteractionType.note.rawValue,
                content: "Уточнить по доставке в Варшаву на следующей неделе",
                happenedAt: nowEpoch - 7200,
                isMeaningfulTouch: false,
                externalHash: "demo_anna_note_1"
            ))
        }

        if let max = createdContacts[safe: 1], let maxId = max.id {
            try databaseManager.recordInteraction(Interaction(
                contactId: maxId,
                source: InteractionSource.telegram.rawValue,
                type: InteractionType.call.rawValue,
                content: "Созвонились по оффлайн-встрече в центре Варшавы",
                happenedAt: nowEpoch - 1800,
                isMeaningfulTouch: true,
                externalHash: "demo_max_call_1"
            ))
        }

        if let sveta = createdContacts[safe: 4], let svetaId = sveta.id {
            try databaseManager.recordInteraction(Interaction(
                contactId: svetaId,
                source: InteractionSource.whatsapp.rawValue,
                type: InteractionType.messageIn.rawValue,
                content: "Давно не общались — старый контакт из Праги",
                happenedAt: nowEpoch - 40 * daySeconds,
                isMeaningfulTouch: true,
                externalHash: "demo_sveta_old_1"
            ))
        }

        try databaseManager.dbWriter.write { db in
            // Demo offers if empty
            if try Offer.fetchCount(db) == 0, let annaId = createdContacts[safe: 0]?.id, let dmitryId = createdContacts[safe: 3]?.id {
                var offer1 = Offer(
                    contactId: annaId,
                    offeredAt: nowEpoch - 2 * daySeconds,
                    topic: "Детокс-программа на 30 дней",
                    reaction: .positive,
                    note: "Хочет начать с понедельника"
                )
                try offer1.insert(db)

                var offer2 = Offer(
                    contactId: dmitryId,
                    offeredAt: nowEpoch - 5 * daySeconds,
                    topic: "Партнёрская презентация бизнеса",
                    reaction: .neutral,
                    note: "Изучает материалы"
                )
                try offer2.insert(db)
            }

            // Demo events if empty
            if try Event.fetchCount(db) == 0 {
                var offlineEvent = Event(
                    title: "Бизнес-завтрак в Варшаве",
                    eventType: .webinarMeeting,
                    format: .offline,
                    countryCode: "PL",
                    city: "Варшава",
                    startsAt: nowEpoch + 4 * daySeconds,
                    description: "Живая встреча по продукту и возможностям бизнеса"
                )
                try offlineEvent.insert(db)

                var marathon = Event(
                    title: "Онлайн-марафон энергии",
                    eventType: .marathon,
                    format: .online,
                    startsAt: nowEpoch + 7 * daySeconds,
                    description: "7-дневный онлайн-интенсив с разборами"
                )
                try marathon.insert(db)

                if let eventId = offlineEvent.id, let maxId = createdContacts[safe: 1]?.id {
                    let p1 = EventParticipant(eventId: eventId, contactId: maxId, status: ParticipantStatus.confirmed.rawValue)
                    try p1.save(db)
                }
                if let eventId = offlineEvent.id, let annaId = createdContacts[safe: 0]?.id {
                    let p2 = EventParticipant(eventId: eventId, contactId: annaId, status: ParticipantStatus.invited.rawValue)
                    try p2.save(db)
                }
            }

            // Demo reminders if empty
            if try Reminder.fetchCount(db) == 0 {
                if let annaId = createdContacts[safe: 0]?.id {
                    var r1 = Reminder(
                        contactId: annaId,
                        dueAt: nowEpoch + 3600,
                        title: "Скинуть ссылку на оформление заказа",
                        isDone: false,
                        source: "manual"
                    )
                    try r1.insert(db)
                }
                if let dmitryId = createdContacts[safe: 3]?.id {
                    var r2 = Reminder(
                        contactId: dmitryId,
                        dueAt: nowEpoch - 3600,
                        title: "Уточнить обратную связь после презентации",
                        isDone: false,
                        source: "manual"
                    )
                    try r2.insert(db)
                }
                if let elenaId = createdContacts[safe: 2]?.id {
                    var r3 = Reminder(
                        contactId: elenaId,
                        dueAt: nowEpoch + 1800,
                        title: "Поздравить с днём рождения!",
                        isDone: false,
                        source: "auto_rule"
                    )
                    try r3.insert(db)
                }
            }

            // Demo potential duplicate suggestion if empty and at least 2 contacts exist
            if try MergeSuggestion.fetchCount(db) == 0,
               let idA = createdContacts[safe: 0]?.id,
               let idB = createdContacts[safe: 4]?.id {
                var dupeCandidate = Contact(
                    fullName: "Аня Ковалёва (Заметки)",
                    countryCode: "PL",
                    city: "Варшава",
                    dossierSummary: "Старая запись из заметок"
                )
                dupeCandidate = try databaseManager.saveContact(dupeCandidate, in: db)
                if let dupeId = dupeCandidate.id {
                    let orderedA = min(idA, dupeId)
                    let orderedB = max(idA, dupeId)
                    var suggestion = MergeSuggestion(
                        contactIdA: orderedA,
                        contactIdB: orderedB,
                        confidence: 60,
                        matchReason: "name_similar",
                        status: .pending
                    )
                    try suggestion.insert(db)
                }
                _ = idB
            }
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
