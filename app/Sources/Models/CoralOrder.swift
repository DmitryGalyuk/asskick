import Foundation
import GRDB

struct CoralOrder: Codable, Equatable, FetchableRecord, MutablePersistableRecord, Identifiable {
    static let databaseTableName = "coral_orders"

    var orderId: String
    var contactId: Int64
    var memberId: Int
    var periodMonth: String
    var operatingDay: String?
    var amount: Double
    var currency: String
    var points: Double
    var syncedAt: String

    var id: String { orderId }

    enum CodingKeys: String, CodingKey {
        case orderId = "order_id"
        case contactId = "contact_id"
        case memberId = "member_id"
        case periodMonth = "period_month"
        case operatingDay = "operating_day"
        case amount
        case currency
        case points
        case syncedAt = "synced_at"
    }

    init(
        orderId: String,
        contactId: Int64 = 0,
        memberId: Int,
        periodMonth: String,
        operatingDay: String? = nil,
        amount: Double = 0,
        currency: String = "",
        points: Double = 0,
        syncedAt: String = CoralOrder.iso8601UTCNow()
    ) {
        self.orderId = orderId
        self.contactId = contactId
        self.memberId = memberId
        self.periodMonth = periodMonth
        self.operatingDay = operatingDay
        self.amount = amount
        self.currency = currency
        self.points = points
        self.syncedAt = syncedAt
    }

    static func iso8601UTCNow() -> String {
        ISO8601DateFormatter().string(from: Date())
    }
}

struct CoralOrderItem: Codable, Equatable, FetchableRecord, MutablePersistableRecord, Identifiable {
    static let databaseTableName = "coral_order_items"

    var id: Int64?
    var orderId: String
    var productCode: String?
    var productName: String
    var quantity: Double?
    var amount: Double?
    var points: Double?

    enum CodingKeys: String, CodingKey {
        case id
        case orderId = "order_id"
        case productCode = "product_code"
        case productName = "product_name"
        case quantity
        case amount
        case points
    }

    init(
        id: Int64? = nil,
        orderId: String,
        productCode: String? = nil,
        productName: String,
        quantity: Double? = nil,
        amount: Double? = nil,
        points: Double? = nil
    ) {
        self.id = id
        self.orderId = orderId
        self.productCode = productCode
        self.productName = productName
        self.quantity = quantity
        self.amount = amount
        self.points = points
    }
}

struct CoralOrderWithItems: Equatable, Identifiable {
    var order: CoralOrder
    var items: [CoralOrderItem]

    var id: String { order.orderId }
}

struct CoralPurchaseSummary: Equatable {
    var orderCount: Int
    var lastPurchaseDay: String?
    var totalPoints: Double
    var totalsByCurrency: [String: Double]
}

struct CoralMonthlyPoint: Equatable, Identifiable {
    var month: String
    var points: Double
    var orderCount: Int
    var totalsByCurrency: [String: Double]

    var id: String { month }
}

struct CoralMonthlyProductRow: Equatable, Identifiable {
    var productKey: String
    var productCode: String?
    var productName: String
    var totalQuantity: Double?
    var orderCount: Int
    var monthsBoughtTotal: Int

    var id: String { productKey }
}

struct CoralMonthlyBucket: Equatable, Identifiable {
    var month: String
    var totalPoints: Double
    var orderCount: Int
    var totalsByCurrency: [String: Double]
    var orderDates: [String]
    var products: [CoralMonthlyProductRow]
    var orders: [CoralOrderWithItems]

    var id: String { month }
}

struct CoralPurchaseSnapshot: Equatable {
    var summary: CoralPurchaseSummary
    var monthlyBuckets: [CoralMonthlyBucket]
}
