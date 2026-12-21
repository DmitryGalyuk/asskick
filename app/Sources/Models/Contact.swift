import Foundation
import GRDB

/// Core CRM contact record mapped to the `contacts` table.
struct Contact: Identifiable, Codable, Hashable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "contacts"

    var id: Int64?
    var fullName: String

    var tgUsername: String?
    var tgId: String?
    var waJid: String?
    var igHandle: String?
    var fbUrl: String?
    var tiktokHandle: String?
    var linkedinHandle: String?

    var ccClubId: String?
    var ccRegistered: Bool
    var ccUplineId: String?

    var birthDay: Int?
    var birthMonth: Int?
    var birthYear: Int?

    var countryCode: String?
    var city: String?
    var dossierSummary: String?

    var relationshipLevel: RelationshipLevel
    var stage: ContactStage
    var interestProduct: InterestStatus
    var interestBusiness: InterestStatus
    var doNotDisturb: Bool

    var referredByContactId: Int64?

    var extraJson: String
    var lastInteractionAt: Int64?
    var createdAt: Int64
    var updatedAt: Int64

    enum CodingKeys: String, CodingKey {
        case id
        case fullName = "full_name"
        case tgUsername = "tg_username"
        case tgId = "tg_id"
        case waJid = "wa_jid"
        case igHandle = "ig_handle"
        case fbUrl = "fb_url"
        case tiktokHandle = "tiktok_handle"
        case linkedinHandle = "linkedin_handle"
        case ccClubId = "cc_club_id"
        case ccRegistered = "cc_registered"
        case ccUplineId = "cc_upline_id"
        case birthDay = "birth_day"
        case birthMonth = "birth_month"
        case birthYear = "birth_year"
        case countryCode = "country_code"
        case city
        case dossierSummary = "dossier_summary"
        case relationshipLevel = "relationship_level"
        case stage
        case interestProduct = "interest_product"
        case interestBusiness = "interest_business"
        case doNotDisturb = "do_not_disturb"
        case referredByContactId = "referred_by_contact_id"
        case extraJson = "extra_json"
        case lastInteractionAt = "last_interaction_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    init(
        id: Int64? = nil,
        fullName: String,
        tgUsername: String? = nil,
        tgId: String? = nil,
        waJid: String? = nil,
        igHandle: String? = nil,
        fbUrl: String? = nil,
        tiktokHandle: String? = nil,
        linkedinHandle: String? = nil,
        ccClubId: String? = nil,
        ccRegistered: Bool = false,
        ccUplineId: String? = nil,
        birthDay: Int? = nil,
        birthMonth: Int? = nil,
        birthYear: Int? = nil,
        countryCode: String? = nil,
        city: String? = nil,
        dossierSummary: String? = nil,
        relationshipLevel: RelationshipLevel = .unknown,
        stage: ContactStage = .new,
        interestProduct: InterestStatus = .none,
        interestBusiness: InterestStatus = .none,
        doNotDisturb: Bool = false,
        referredByContactId: Int64? = nil,
        extraJson: String = "{}",
        lastInteractionAt: Int64? = nil,
        createdAt: Int64 = Int64(Date().timeIntervalSince1970),
        updatedAt: Int64 = Int64(Date().timeIntervalSince1970)
    ) {
        self.id = id
        self.fullName = fullName
        self.tgUsername = tgUsername
        self.tgId = tgId
        self.waJid = waJid
        self.igHandle = igHandle
        self.fbUrl = fbUrl
        self.tiktokHandle = tiktokHandle
        self.linkedinHandle = linkedinHandle
        self.ccClubId = ccClubId
        self.ccRegistered = ccRegistered
        self.ccUplineId = ccUplineId
        self.birthDay = birthDay
        self.birthMonth = birthMonth
        self.birthYear = birthYear
        self.countryCode = countryCode
        self.city = city
        self.dossierSummary = dossierSummary
        self.relationshipLevel = relationshipLevel
        self.stage = stage
        self.interestProduct = interestProduct
        self.interestBusiness = interestBusiness
        self.doNotDisturb = doNotDisturb
        self.referredByContactId = referredByContactId
        self.extraJson = extraJson
        self.lastInteractionAt = lastInteractionAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    func socialHandle(for platform: SocialPlatform) -> String? {
        switch platform {
        case .telegram: return tgUsername
        case .instagram: return igHandle
        case .tiktok: return tiktokHandle
        case .linkedin: return linkedinHandle
        case .facebook: return fbUrl
        }
    }
}

/// Normalized phone number belonging to a contact (`contact_phones` table).
struct ContactPhone: Identifiable, Codable, Hashable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "contact_phones"

    var id: Int64?
    var contactId: Int64
    var phoneE164: String
    var phoneDigits: String
    var label: String?

    enum CodingKeys: String, CodingKey {
        case id
        case contactId = "contact_id"
        case phoneE164 = "phone_e164"
        case phoneDigits = "phone_digits"
        case label
    }

    init(
        id: Int64? = nil,
        contactId: Int64,
        phoneE164: String,
        phoneDigits: String,
        label: String? = "mobile"
    ) {
        self.id = id
        self.contactId = contactId
        self.phoneE164 = phoneE164
        self.phoneDigits = phoneDigits
        self.label = label
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
