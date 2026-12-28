import Foundation
import GRDB

/// Core CRM contact record mapped to the `contacts` table.
struct Contact: Identifiable, Codable, Hashable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "contacts"

    var id: Int64?
    var fullName: String
    var tgId: String?
    var waJid: String?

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
        case tgId = "tg_id"
        case waJid = "wa_jid"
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
        tgId: String? = nil,
        waJid: String? = nil,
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
        self.tgId = tgId
        self.waJid = waJid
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

}
