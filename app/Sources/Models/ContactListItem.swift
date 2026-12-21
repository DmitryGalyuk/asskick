import Foundation
import GRDB

/// Lightweight contact data used by the in-memory contacts list and its filters.
struct ContactListItem: Identifiable, Hashable, FetchableRecord, Sendable {
    let id: Int64
    var displayName: String
    var relationshipLevel: RelationshipLevel
    var stage: ContactStage
    var interestProduct: InterestStatus
    var interestBusiness: InterestStatus
    var doNotDisturb: Bool
    var countryCode: String?
    var city: String?
    var lastInteractionAt: Int64?
    var nextReminderAt: Int64?
    var createdAt: Int64
    var updatedAt: Int64
    var tgUsername: String?
    var searchBlob: String

    func matches(searchText: String) -> Bool {
        let tokens = SearchNormalizer.queryTokens(from: searchText)
        guard !tokens.isEmpty else { return true }
        return tokens.allSatisfy { searchBlob.contains($0) }
    }

    init(row: Row) {
        id = row["id"]
        displayName = row["full_name"]
        relationshipLevel = row["relationship_level"]
        stage = row["stage"]
        interestProduct = row["interest_product"]
        interestBusiness = row["interest_business"]
        doNotDisturb = row["do_not_disturb"]
        countryCode = row["country_code"]
        city = row["city"]
        lastInteractionAt = row["last_interaction_at"]
        nextReminderAt = row["next_reminder_at"]
        createdAt = row["created_at"]
        updatedAt = row["updated_at"]
        tgUsername = row["tg_username"]
        let searchContent: String = row["search_content"]
        var catalogContent = ""
        if let countryCode,
           let entry = CountryCatalog.entry(for: countryCode) {
            catalogContent += " \(entry.alpha2) \(entry.alpha3) \(entry.nameRU) \(entry.nameEN) " + entry.aliases.joined(separator: " ")
        }
        if let city {
            catalogContent += " \(CityCatalog.displayName(for: city, countryCode: countryCode)) \(city)"
        }
        searchBlob = SearchNormalizer.indexableText(from: searchContent + " " + catalogContent)
    }
}
