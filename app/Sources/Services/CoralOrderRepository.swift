import Foundation
import GRDB

enum CoralOrderUpsertResult: Equatable {
    case saved(orderId: String)
    case skippedContactNotFound(memberId: Int)
}

protocol ErrorNotifier {
    func notify(title: String, body: String, deduplicationKey: String)
}

protocol BackupNotifier: ErrorNotifier {
    func notifyBackupSuccess(title: String, body: String, identifier: String)
    func notifyBackupError(title: String, body: String, deduplicationKey: String, bypassCooldown: Bool)
}

struct NoopErrorNotifier: BackupNotifier {
    func notify(title: String, body: String, deduplicationKey: String) {}
    func notifyBackupSuccess(title: String, body: String, identifier: String) {}
    func notifyBackupError(title: String, body: String, deduplicationKey: String, bypassCooldown: Bool) {}
}

private struct CoralOrderUpsertReporter {
    let errorNotifier: any ErrorNotifier

    func report(_ result: CoralOrderUpsertResult, periodMonth: String) {
        guard case .skippedContactNotFound(let memberId) = result else { return }
        AppLog.warning(
            "Coral order skipped: memberId=\(memberId), periodMonth=\(periodMonth)",
            category: .sync
        )
        errorNotifier.notify(
            title: "AssKick — Клиент не найден",
            body: "Закупка пропущена: Coral ID \(memberId) отсутствует в базе. Check logs (category: sync).",
            deduplicationKey: "coral-order-contact-not-found-\(memberId)"
        )
    }
}

enum CoralOrderRepositoryError: LocalizedError {
    case invalidOrderID
    case invalidPeriodMonth(String)
    case mismatchedItemOrderID

    var errorDescription: String? {
        switch self {
        case .invalidOrderID:
            return "Coral order ID must not be empty."
        case .invalidPeriodMonth(let month):
            return "Invalid Coral order period month: \(month)."
        case .mismatchedItemOrderID:
            return "Coral order item belongs to a different order."
        }
    }
}

final class CoralOrderRepository {
    private let databaseManager: DatabaseManager
    private let reporter: CoralOrderUpsertReporter

    init(databaseManager: DatabaseManager, errorNotifier: any ErrorNotifier = NoopErrorNotifier()) {
        self.databaseManager = databaseManager
        reporter = CoralOrderUpsertReporter(errorNotifier: errorNotifier)
    }

    func upsertOrder(
        _ order: CoralOrder,
        items: [CoralOrderItem],
        notifyMissingContact: Bool = true
    ) throws -> CoralOrderUpsertResult {
        guard !order.orderId.isEmpty else { throw CoralOrderRepositoryError.invalidOrderID }
        guard Self.isValidMonth(order.periodMonth) else {
            throw CoralOrderRepositoryError.invalidPeriodMonth(order.periodMonth)
        }
        guard items.allSatisfy({ $0.orderId == order.orderId }) else {
            throw CoralOrderRepositoryError.mismatchedItemOrderID
        }

        let result: CoralOrderUpsertResult
        do {
            result = try databaseManager.dbWriter.write { db in
                let contactId = try Int64.fetchOne(
                    db,
                    sql: """
                    SELECT id
                    FROM contacts
                    WHERE TRIM(cc_club_id) = ?
                    ORDER BY id
                    LIMIT 1
                    """,
                    arguments: [String(order.memberId)]
                )
                guard let contactId else {
                    return .skippedContactNotFound(memberId: order.memberId)
                }

                try db.execute(
                    sql: """
                    INSERT INTO coral_orders (
                        order_id, contact_id, member_id, period_month, operating_day,
                        amount, currency, points, synced_at
                    )
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(order_id) DO UPDATE SET
                        contact_id = excluded.contact_id,
                        member_id = excluded.member_id,
                        period_month = excluded.period_month,
                        operating_day = excluded.operating_day,
                        amount = excluded.amount,
                        currency = excluded.currency,
                        points = excluded.points,
                        synced_at = excluded.synced_at
                    """,
                    arguments: [
                        order.orderId,
                        contactId,
                        order.memberId,
                        order.periodMonth,
                        order.operatingDay,
                        order.amount,
                        order.currency,
                        order.points,
                        order.syncedAt
                    ]
                )
                try db.execute(
                    sql: "DELETE FROM coral_order_items WHERE order_id = ?",
                    arguments: [order.orderId]
                )
                try Self.insertItems(items, orderId: order.orderId, in: db)
                return .saved(orderId: order.orderId)
            }
        } catch {
            Self.logDatabaseError(
                error,
                operation: "upsert",
                context: "orderId=\(order.orderId), memberId=\(order.memberId), periodMonth=\(order.periodMonth)"
            )
            throw error
        }

        if notifyMissingContact {
            reporter.report(result, periodMonth: order.periodMonth)
        } else if case .skippedContactNotFound(let memberId) = result {
            AppLog.warning(
                "Coral order skipped: memberId=\(memberId), periodMonth=\(order.periodMonth)",
                category: .sync
            )
        }
        return result
    }

    struct SyncTargets: Equatable {
        let memberIDs: [Int]
        let invalidClubIdCount: Int
        let contactsChecked: Int
    }

    func syncTargets() throws -> SyncTargets {
        do {
            return try databaseManager.dbWriter.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                    SELECT id, TRIM(cc_club_id) AS club_id
                    FROM contacts
                    WHERE cc_club_id IS NOT NULL AND TRIM(cc_club_id) != ''
                    ORDER BY id
                    """
                )
                var memberIDs: [Int] = []
                var seen = Set<Int>()
                var invalidClubIdCount = 0
                for row in rows {
                    let contactId: Int64 = row["id"]
                    let clubID: String = row["club_id"]
                    guard clubID.range(of: #"^[0-9]+$"#, options: .regularExpression) != nil,
                          let memberID = Int(clubID), memberID > 0 else {
                        invalidClubIdCount += 1
                        AppLog.warning(
                            "Invalid Coral Club ID skipped: contactId=\(contactId)",
                            category: .sync
                        )
                        continue
                    }
                    if seen.insert(memberID).inserted {
                        memberIDs.append(memberID)
                    }
                }
                return SyncTargets(
                    memberIDs: memberIDs,
                    invalidClubIdCount: invalidClubIdCount,
                    contactsChecked: rows.count
                )
            }
        } catch {
            Self.logDatabaseError(error, operation: "syncTargets", context: "contactIdsOnly=true")
            throw error
        }
    }

    func observe(
        contactId: Int64,
        onError: @escaping (Error) -> Void,
        onChange: @escaping (CoralPurchaseSnapshot) -> Void
    ) -> AnyDatabaseCancellable {
        let observation = ValueObservation.tracking { db in
            do {
                return try Self.fetchSnapshot(contactId: contactId, in: db)
            } catch {
                Self.logDatabaseError(error, operation: "read", context: "contactId=\(contactId)")
                throw error
            }
        }
        return observation.start(
            in: databaseManager.dbWriter,
            onError: onError,
            onChange: onChange
        )
    }

    func lastPurchaseDays(contactIds: [Int64]) throws -> [Int64: String] {
        guard !contactIds.isEmpty else { return [:] }
        do {
            return try databaseManager.dbWriter.read { db in
                let rows = try Row.fetchAll(
                    db,
                    sql: """
                    SELECT contact_id, MAX(operating_day) AS last_purchase_day
                    FROM coral_orders
                    WHERE contact_id IN (\(contactIds.map { _ in "?" }.joined(separator: ", ")))
                      AND operating_day IS NOT NULL
                    GROUP BY contact_id
                    """,
                    arguments: StatementArguments(contactIds)
                )
                return Dictionary(
                    uniqueKeysWithValues: rows.compactMap { row -> (Int64, String)? in
                        guard let day: String = row["last_purchase_day"] else { return nil }
                        return (row["contact_id"], day)
                    }
                )
            }
        } catch {
            Self.logDatabaseError(error, operation: "lastPurchaseDays", context: "contactCount=\(contactIds.count)")
            throw error
        }
    }

    private static func fetchSnapshot(contactId: Int64, in db: Database) throws -> CoralPurchaseSnapshot {
        let orders = try CoralOrder
            .filter(Column("contact_id") == contactId)
            .order(Column("period_month").desc, Column("operating_day").desc, Column("order_id").desc)
            .fetchAll(db)
        let orderIds = orders.map(\.orderId)
        let items: [CoralOrderItem]
        if orderIds.isEmpty {
            items = []
        } else {
            items = try CoralOrderItem
                .filter(orderIds.contains(Column("order_id")))
                .order(Column("id").asc)
                .fetchAll(db)
        }
        let itemsByOrderID = Dictionary(grouping: items, by: \.orderId)

        let summary = CoralPurchaseSummary(
            orderCount: orders.count,
            lastPurchaseDay: orders.compactMap(\.operatingDay).max(),
            totalPoints: orders.reduce(0) { $0 + $1.points },
            totalsByCurrency: currencyTotals(for: orders)
        )
        let monthsByProduct = productMonths(orders: orders, itemsByOrderID: itemsByOrderID)
        let groupedOrders = Dictionary(grouping: orders, by: \.periodMonth)
        var buckets: [String: CoralMonthlyBucket] = [:]

        for (month, monthOrders) in groupedOrders {
            let sortedOrders = monthOrders.sorted(by: orderIsNewer)
            var products: [String: ProductAccumulator] = [:]
            for order in sortedOrders {
                for item in itemsByOrderID[order.orderId] ?? [] {
                    let key = productKey(for: item)
                    var accumulator = products[key] ?? ProductAccumulator()
                    if accumulator.productName == nil {
                        accumulator.productName = item.productName
                    }
                    if accumulator.productCode == nil {
                        accumulator.productCode = normalizedProductCode(item.productCode)
                    }
                    if let quantity = item.quantity {
                        accumulator.totalQuantity += quantity
                        accumulator.hasQuantity = true
                    }
                    accumulator.orderIDs.insert(order.orderId)
                    products[key] = accumulator
                }
            }
            let productRows = products.map { key, accumulator in
                CoralMonthlyProductRow(
                    productKey: key,
                    productCode: accumulator.productCode,
                    productName: accumulator.productName ?? key,
                    totalQuantity: accumulator.hasQuantity ? accumulator.totalQuantity : nil,
                    orderCount: accumulator.orderIDs.count,
                    monthsBoughtTotal: monthsByProduct[key]?.count ?? 0
                )
            }
            .sorted {
                let nameOrder = $0.productName.localizedCaseInsensitiveCompare($1.productName)
                return nameOrder == .orderedSame ? $0.productKey < $1.productKey : nameOrder == .orderedAscending
            }

            buckets[month] = CoralMonthlyBucket(
                month: month,
                totalPoints: monthOrders.reduce(0) { $0 + $1.points },
                orderCount: monthOrders.count,
                totalsByCurrency: currencyTotals(for: monthOrders),
                orderDates: Array(Set(monthOrders.compactMap(\.operatingDay))).sorted(),
                products: productRows,
                orders: sortedOrders.map { CoralOrderWithItems(order: $0, items: itemsByOrderID[$0.orderId] ?? []) }
            )
        }

        let monthRange = zeroFilledMonths(from: groupedOrders.keys)
        let monthlyBuckets = monthRange.map { month in
            buckets[month] ?? CoralMonthlyBucket(
                month: month,
                totalPoints: 0,
                orderCount: 0,
                totalsByCurrency: [:],
                orderDates: [],
                products: [],
                orders: []
            )
        }
        return CoralPurchaseSnapshot(summary: summary, monthlyBuckets: monthlyBuckets)
    }

    private struct ProductAccumulator {
        var productCode: String?
        var productName: String?
        var totalQuantity = 0.0
        var hasQuantity = false
        var orderIDs = Set<String>()
    }

    private static func insertItems(_ items: [CoralOrderItem], orderId: String, in db: Database) throws {
        let itemsPerStatement = 150
        for startIndex in stride(from: 0, to: items.count, by: itemsPerStatement) {
            let endIndex = min(startIndex + itemsPerStatement, items.count)
            let batch = items[startIndex..<endIndex]
            let values = batch.map { _ in "(?, ?, ?, ?, ?, ?)" }.joined(separator: ", ")
            var arguments = StatementArguments()
            for item in batch {
                let itemArguments: [(any DatabaseValueConvertible)?] = [
                    orderId,
                    item.productCode,
                    item.productName,
                    item.quantity,
                    item.amount,
                    item.points
                ]
                arguments += StatementArguments(itemArguments)
            }
            try db.execute(
                sql: """
                INSERT INTO coral_order_items (
                    order_id, product_code, product_name, quantity, amount, points
                )
                VALUES \(values)
                """,
                arguments: arguments
            )
        }
    }

    private static func currencyTotals(for orders: [CoralOrder]) -> [String: Double] {
        orders.reduce(into: [:]) { totals, order in
            let currency = order.currency.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !currency.isEmpty else { return }
            totals[currency, default: 0] += order.amount
        }
    }

    private static func productMonths(
        orders: [CoralOrder],
        itemsByOrderID: [String: [CoralOrderItem]]
    ) -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for order in orders {
            for item in itemsByOrderID[order.orderId] ?? [] {
                result[productKey(for: item), default: []].insert(order.periodMonth)
            }
        }
        return result
    }

    private static func productKey(for item: CoralOrderItem) -> String {
        if let code = normalizedProductCode(item.productCode) {
            return code
        }
        return item.productName
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .lowercased()
    }

    private static func normalizedProductCode(_ value: String?) -> String? {
        guard let value else { return nil }
        let code = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return code.isEmpty ? nil : code
    }

    private static func orderIsNewer(_ lhs: CoralOrder, _ rhs: CoralOrder) -> Bool {
        let lhsDate = lhs.operatingDay ?? lhs.periodMonth
        let rhsDate = rhs.operatingDay ?? rhs.periodMonth
        if lhsDate != rhsDate { return lhsDate > rhsDate }
        return lhs.orderId > rhs.orderId
    }

    private static func zeroFilledMonths<S: Sequence>(from months: S) -> [String] where S.Element == String {
        let dates = months.compactMap(monthDate)
        guard let first = dates.min(), let last = dates.max() else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var cursor = first
        var result: [String] = []
        while cursor <= last {
            result.append(monthKey(from: cursor))
            guard let next = calendar.date(byAdding: .month, value: 1, to: cursor) else { break }
            cursor = next
        }
        return result
    }

    private static func monthDate(_ value: String) -> Date? {
        guard isValidMonth(value) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM"
        return formatter.date(from: value)
    }

    private static func monthKey(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM"
        return formatter.string(from: date)
    }

    private static func isValidMonth(_ value: String) -> Bool {
        guard value.range(of: #"^\d{4}-(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil,
              let date = monthDateWithoutValidation(value) else {
            return false
        }
        return monthKey(from: date) == value
    }

    private static func monthDateWithoutValidation(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM"
        return formatter.date(from: value)
    }

    private static func logDatabaseError(
        _ error: Error,
        operation: String,
        context: String,
        file: String = #fileID,
        line: Int = #line,
        function: String = #function
    ) {
        let nsError = error as NSError
        let message = error.localizedDescription
            .replacingOccurrences(of: "\n", with: " ")
            .prefix(240)
        AppLog.error(
            "Coral order \(operation) failed: \(context), errorType=\(String(reflecting: type(of: error))), domain=\(nsError.domain), code=\(nsError.code), message=\(message), at \(file):\(line) \(function)",
            category: .db
        )
    }
}
