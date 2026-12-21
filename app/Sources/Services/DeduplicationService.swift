import Foundation
import GRDB

/// Input draft used for duplicate checking and creating/merging contacts.
struct ContactDraft {
    var fullName: String
    var phones: [String]
    var tgUsername: String?
    var tgId: String?
    var waJid: String?
    var igHandle: String?
    var fbUrl: String?
    var tiktokHandle: String?
    var linkedinHandle: String?
    var ccClubId: String?
    var countryCode: String?
    var city: String?
    var birthDay: Int?
    var birthMonth: Int?
    var birthYear: Int?
    var relationshipLevel: RelationshipLevel
    var stage: ContactStage
    var interestProduct: InterestStatus
    var interestBusiness: InterestStatus
    var dossierSummary: String?
    var referredByContactId: Int64?

    init(
        fullName: String,
        phone: String? = nil,
        phones: [String] = [],
        tgUsername: String? = nil,
        tgId: String? = nil,
        waJid: String? = nil,
        igHandle: String? = nil,
        fbUrl: String? = nil,
        tiktokHandle: String? = nil,
        linkedinHandle: String? = nil,
        ccClubId: String? = nil,
        countryCode: String? = nil,
        city: String? = nil,
        birthDay: Int? = nil,
        birthMonth: Int? = nil,
        birthYear: Int? = nil,
        relationshipLevel: RelationshipLevel = .unknown,
        stage: ContactStage = .new,
        interestProduct: InterestStatus = .none,
        interestBusiness: InterestStatus = .none,
        dossierSummary: String? = nil,
        referredByContactId: Int64? = nil
    ) {
        self.fullName = fullName
        var combinedPhones = phones
        if let phone, !phone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            combinedPhones.insert(phone, at: 0)
        }
        self.phones = combinedPhones
        self.tgUsername = tgUsername
        self.tgId = tgId
        self.waJid = waJid
        self.igHandle = igHandle
        self.fbUrl = fbUrl
        self.tiktokHandle = tiktokHandle
        self.linkedinHandle = linkedinHandle
        self.ccClubId = ccClubId
        self.countryCode = countryCode
        self.city = city
        self.birthDay = birthDay
        self.birthMonth = birthMonth
        self.birthYear = birthYear
        self.relationshipLevel = relationshipLevel
        self.stage = stage
        self.interestProduct = interestProduct
        self.interestBusiness = interestBusiness
        self.dossierSummary = dossierSummary
        self.referredByContactId = referredByContactId
    }
}

/// Candidate returned by `sql/find_matches.sql`.
struct DuplicateCandidate: Identifiable, Hashable {
    var id: Int64 { contact.id ?? -1 }
    let contact: Contact
    let confidence: Int
    let matchReasons: [String]
}

/// Outcome of `DeduplicationService.saveOrMerge`.
enum SaveOrMergeResult {
    case created(Contact)
    case merged(Contact, confidence: Int, reasons: [String])
    case needsConfirmation(candidates: [DuplicateCandidate])
}

/// Upcoming birthday entry computed across year boundaries.
struct UpcomingBirthday: Identifiable, Hashable {
    var id: Int64 { contact.id ?? -1 }
    let contact: Contact
    let daysUntil: Int
    let nextBirthday: Date
    let turningAge: Int?
}

/// Handles duplicate detection using `sql/find_matches.sql`, smart merging, and birthday queries.
final class DeduplicationService {
    private let databaseManager: DatabaseManager

    init(databaseManager: DatabaseManager = .shared) {
        self.databaseManager = databaseManager
    }

    // MARK: - Duplicate Detection

    /// Finds potential duplicate contacts for the given draft using `sql/find_matches.sql`.
    func findMatches(for input: ContactDraft) throws -> [DuplicateCandidate] {
        try databaseManager.dbWriter.read { db in
            try findMatches(for: input, in: db)
        }
    }

    func findMatches(for input: ContactDraft, in db: Database) throws -> [DuplicateCandidate] {
        let rawQuery = try SQLResourceLoader.loadSQL(named: "find_matches")
        let matchSQL = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        let normalizedPhones = input.phones.compactMap { Normalization.normalizePhone($0)?.digits }
        let phoneParams: [String?] = normalizedPhones.isEmpty ? [nil] : normalizedPhones

        let ftsNameQuery = Normalization.buildFTSPrefixQuery(from: input.fullName)
        let ccClubId = Normalization.nilIfBlank(input.ccClubId)
        let tgId = Normalization.nilIfBlank(input.tgId)
        let waJid = Normalization.nilIfBlank(input.waJid)
        let tgUsername = Normalization.normalizeHandle(input.tgUsername)
        let igHandle = Normalization.normalizeHandle(input.igHandle)

        // Skip querying if every identifying input is empty.
        if ccClubId == nil, tgId == nil, waJid == nil, normalizedPhones.isEmpty,
           tgUsername == nil, igHandle == nil, ftsNameQuery == nil {
            return []
        }

        var mergedByContactId: [Int64: DuplicateCandidate] = [:]

        for phoneDigits in phoneParams {
            let arguments: StatementArguments = [
                "cc_club_id": ccClubId,
                "tg_id": tgId,
                "wa_jid": waJid,
                "phone_digits": phoneDigits,
                "tg_username": tgUsername,
                "ig_handle": igHandle,
                "fts_name_query": ftsNameQuery
            ]

            let rows = try Row.fetchAll(db, sql: matchSQL, arguments: arguments)
            for row in rows {
                let contact = try Contact(row: row)
                guard let contactId = contact.id else { continue }
                let confidence: Int = row["confidence"]
                let rawReasons: String? = row["match_reasons"]
                let reasons = (rawReasons ?? "")
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }

                if let existing = mergedByContactId[contactId] {
                    let combinedReasons = Array(Set(existing.matchReasons).union(reasons)).sorted()
                    mergedByContactId[contactId] = DuplicateCandidate(
                        contact: contact,
                        confidence: max(existing.confidence, confidence),
                        matchReasons: combinedReasons
                    )
                } else {
                    mergedByContactId[contactId] = DuplicateCandidate(
                        contact: contact,
                        confidence: confidence,
                        matchReasons: reasons.sorted()
                    )
                }
            }
        }

        return mergedByContactId.values
            .sorted { lhs, rhs in
                if lhs.confidence != rhs.confidence {
                    return lhs.confidence > rhs.confidence
                }
                return lhs.contact.updatedAt > rhs.contact.updatedAt
            }
            .prefix(5)
            .map { $0 }
    }

    // MARK: - Save or Merge

    /// Saves a new contact or merges into an existing one when confidence >= 90.
    /// When confidence == 60 and `forceCreate == false`, returns `.needsConfirmation`.
    func saveOrMerge(draft: ContactDraft, forceCreate: Bool = false) throws -> SaveOrMergeResult {
        try databaseManager.dbWriter.write { db in
            let candidates = try findMatches(for: draft, in: db)

            if !forceCreate, let topCandidate = candidates.first {
                if topCandidate.confidence >= 90 {
                    let merged = try merge(draft: draft, into: topCandidate.contact, in: db)
                    return .merged(merged, confidence: topCandidate.confidence, reasons: topCandidate.matchReasons)
                } else {
                    return .needsConfirmation(candidates: candidates)
                }
            }

            let created = try createContact(from: draft, in: db)
            return .created(created)
        }
    }

    private func createContact(from draft: ContactDraft, in db: Database) throws -> Contact {
        let now = Int64(Date().timeIntervalSince1970)
        let newContact = Contact(
            fullName: draft.fullName.trimmingCharacters(in: .whitespacesAndNewlines),
            tgUsername: SocialHandleNormalizer.normalize(draft.tgUsername ?? "", for: .telegram),
            tgId: Normalization.nilIfBlank(draft.tgId),
            waJid: Normalization.nilIfBlank(draft.waJid),
            igHandle: SocialHandleNormalizer.normalize(draft.igHandle ?? "", for: .instagram),
            fbUrl: SocialHandleNormalizer.normalize(draft.fbUrl ?? "", for: .facebook),
            tiktokHandle: SocialHandleNormalizer.normalize(draft.tiktokHandle ?? "", for: .tiktok),
            linkedinHandle: SocialHandleNormalizer.normalize(draft.linkedinHandle ?? "", for: .linkedin),
            ccClubId: Normalization.nilIfBlank(draft.ccClubId),
            birthDay: draft.birthDay,
            birthMonth: draft.birthMonth,
            birthYear: draft.birthYear,
            countryCode: Normalization.nilIfBlank(draft.countryCode)?.uppercased(),
            city: Normalization.nilIfBlank(draft.city),
            dossierSummary: Normalization.nilIfBlank(draft.dossierSummary),
            relationshipLevel: draft.relationshipLevel,
            stage: draft.stage,
            interestProduct: draft.interestProduct,
            interestBusiness: draft.interestBusiness,
            referredByContactId: draft.referredByContactId,
            createdAt: now,
            updatedAt: now
        )

        let saved = try databaseManager.saveContact(newContact, in: db)
        guard let contactId = saved.id else {
            throw DatabaseError.invalidContactID
        }

        for rawPhone in draft.phones {
            try databaseManager.addPhone(rawPhone, to: contactId, in: db)
        }

        return try Contact.fetchOne(db, key: contactId) ?? saved
    }

    private func merge(draft: ContactDraft, into existing: Contact, in db: Database) throws -> Contact {
        var updated = existing

        func fillIfEmpty(_ current: String?, with incoming: String?) -> String? {
            if let current = Normalization.nilIfBlank(current) {
                return current
            }
            return Normalization.nilIfBlank(incoming)
        }

        updated.tgUsername = fillIfEmpty(
            updated.tgUsername,
            with: SocialHandleNormalizer.normalize(draft.tgUsername ?? "", for: .telegram)
        )
        updated.tgId = fillIfEmpty(updated.tgId, with: draft.tgId)
        updated.waJid = fillIfEmpty(updated.waJid, with: draft.waJid)
        updated.igHandle = fillIfEmpty(
            updated.igHandle,
            with: SocialHandleNormalizer.normalize(draft.igHandle ?? "", for: .instagram)
        )
        updated.fbUrl = fillIfEmpty(
            updated.fbUrl,
            with: SocialHandleNormalizer.normalize(draft.fbUrl ?? "", for: .facebook)
        )
        updated.tiktokHandle = fillIfEmpty(
            updated.tiktokHandle,
            with: SocialHandleNormalizer.normalize(draft.tiktokHandle ?? "", for: .tiktok)
        )
        updated.linkedinHandle = fillIfEmpty(
            updated.linkedinHandle,
            with: SocialHandleNormalizer.normalize(draft.linkedinHandle ?? "", for: .linkedin)
        )
        updated.ccClubId = fillIfEmpty(updated.ccClubId, with: draft.ccClubId)
        updated.countryCode = fillIfEmpty(updated.countryCode, with: draft.countryCode?.uppercased())
        updated.city = fillIfEmpty(updated.city, with: draft.city)
        updated.dossierSummary = fillIfEmpty(updated.dossierSummary, with: draft.dossierSummary)

        if updated.birthDay == nil && updated.birthMonth == nil {
            updated.birthDay = draft.birthDay
            updated.birthMonth = draft.birthMonth
            updated.birthYear = updated.birthYear ?? draft.birthYear
        } else if updated.birthYear == nil {
            updated.birthYear = draft.birthYear
        }

        if updated.relationshipLevel == .unknown && draft.relationshipLevel != .unknown {
            updated.relationshipLevel = draft.relationshipLevel
        }
        if updated.stage == .new && draft.stage != .new {
            updated.stage = draft.stage
        }
        if updated.interestProduct == .none && draft.interestProduct != .none {
            updated.interestProduct = draft.interestProduct
        }
        if updated.interestBusiness == .none && draft.interestBusiness != .none {
            updated.interestBusiness = draft.interestBusiness
        }
        if updated.referredByContactId == nil {
            updated.referredByContactId = draft.referredByContactId
        }

        let saved = try databaseManager.saveContact(updated, in: db)
        guard let contactId = saved.id else {
            throw DatabaseError.invalidContactID
        }

        for rawPhone in draft.phones {
            try databaseManager.addPhone(rawPhone, to: contactId, in: db)
        }

        return try Contact.fetchOne(db, key: contactId) ?? saved
    }

    // MARK: - Upcoming Birthdays

    /// Fetches contacts whose birthday occurs within `days` from `referenceDate`,
    /// accurately handling year-end wrap-around (e.g. December -> January).
    func fetchUpcomingBirthdays(
        withinDays days: Int = 14,
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) throws -> [UpcomingBirthday] {
        guard days >= 0 else { return [] }

        let contacts = try databaseManager.dbWriter.read { db in
            try Contact
                .filter(Column("birth_month") != nil && Column("birth_day") != nil)
                .fetchAll(db)
        }

        let startOfToday = calendar.startOfDay(for: referenceDate)
        let currentYear = calendar.component(.year, from: startOfToday)

        var upcoming: [UpcomingBirthday] = []
        for contact in contacts {
            guard let month = contact.birthMonth, let day = contact.birthDay else {
                continue
            }

            guard let nextDate = nextBirthdayDate(
                month: month,
                day: day,
                startingFrom: startOfToday,
                baseYear: currentYear,
                calendar: calendar
            ) else {
                continue
            }

            let daysUntil = calendar.dateComponents([.day], from: startOfToday, to: nextDate).day ?? Int.max
            guard daysUntil >= 0 && daysUntil <= days else {
                continue
            }

            let targetYear = calendar.component(.year, from: nextDate)
            let turningAge = contact.birthYear.map { targetYear - $0 }
            upcoming.append(
                UpcomingBirthday(
                    contact: contact,
                    daysUntil: daysUntil,
                    nextBirthday: nextDate,
                    turningAge: turningAge
                )
            )
        }

        return upcoming.sorted { lhs, rhs in
            if lhs.daysUntil != rhs.daysUntil {
                return lhs.daysUntil < rhs.daysUntil
            }
            return lhs.contact.fullName.localizedCaseInsensitiveCompare(rhs.contact.fullName) == .orderedAscending
        }
    }

    private func nextBirthdayDate(
        month: Int,
        day: Int,
        startingFrom startOfToday: Date,
        baseYear: Int,
        calendar: Calendar
    ) -> Date? {
        for yearOffset in 0...1 {
            let candidateYear = baseYear + yearOffset
            var components = DateComponents(year: candidateYear, month: month, day: day)
            if !components.isValidDate(in: calendar), month == 2, day == 29 {
                components.day = 28
            }
            guard let date = calendar.date(from: components) else { continue }
            let dayStart = calendar.startOfDay(for: date)
            if dayStart >= startOfToday {
                return dayStart
            }
        }
        return nil
    }
}
