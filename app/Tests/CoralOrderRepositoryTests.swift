import XCTest
import GRDB
@testable import AssKick

final class CoralOrderRepositoryTests: XCTestCase {
    private var dbManager: DatabaseManager!

    override func setUpWithError() throws {
        try super.setUpWithError()
        dbManager = try DatabaseManager.inMemory()
    }

    override func tearDownWithError() throws {
        dbManager = nil
        try super.tearDownWithError()
    }

    func testCoralOrdersMigrationAndUpgradePreserveContacts() throws {
        let contactId = try insertContact(ccClubId: "12345")
        try dbManager.dbWriter.read { db in
            let columns = try db.columns(in: "coral_orders").map(\.name)
            XCTAssertEqual(
                columns,
                [
                    "order_id", "contact_id", "member_id", "period_month", "operating_day",
                    "amount", "currency", "points", "synced_at"
                ]
            )
            XCTAssertEqual(try String.fetchOne(db, sql: """
                SELECT type FROM pragma_table_info('contacts') WHERE name = 'cc_club_id'
                """), "TEXT")
            XCTAssertEqual(try Int.fetchOne(db, sql: """
                SELECT "notnull" FROM pragma_table_info('contacts') WHERE name = 'cc_club_id'
                """), 0)
            XCTAssertEqual(try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM sqlite_master
                WHERE type = 'index' AND name IN (
                    'idx_coral_orders_contact_period',
                    'idx_coral_orders_member_period',
                    'idx_coral_orders_period',
                    'idx_coral_order_items_order_id'
                )
                """), 4)
            XCTAssertEqual(try Contact.fetchOne(db, key: contactId)?.ccClubId, "12345")
        }
    }

    func testUnknownMemberIsSkippedAndReportedWithoutPersonalData() throws {
        let notifier = RecordingErrorNotifier()
        let repository = CoralOrderRepository(databaseManager: dbManager, errorNotifier: notifier)

        let result = try repository.upsertOrder(
            order("unknown-order", memberId: 987654, month: "2026-06"),
            items: [item("unknown-order", name: "Sensitive product name")]
        )

        XCTAssertEqual(result, .skippedContactNotFound(memberId: 987654))
        XCTAssertEqual(try countRows("coral_orders"), 0)
        XCTAssertEqual(try countRows("coral_order_items"), 0)
        XCTAssertEqual(notifier.notifications.count, 1)
        XCTAssertEqual(notifier.notifications[0].title, "AssKick — Клиент не найден")
        XCTAssertTrue(notifier.notifications[0].body.contains("987654"))
        XCTAssertFalse(notifier.notifications[0].body.contains("Sensitive product name"))
        XCTAssertEqual(notifier.notifications[0].deduplicationKey, "coral-order-contact-not-found-987654")
    }

    func testSyncUpsertDoesNotNotifyWhenContactDisappears() throws {
        let notifier = RecordingErrorNotifier()
        let repository = CoralOrderRepository(databaseManager: dbManager, errorNotifier: notifier)

        let result = try repository.upsertOrder(
            order("removed-contact", memberId: 987654, month: "2026-06"),
            items: [],
            notifyMissingContact: false
        )

        XCTAssertEqual(result, .skippedContactNotFound(memberId: 987654))
        XCTAssertTrue(notifier.notifications.isEmpty)
    }

    func testTrimmedTextClubIDAndIdempotentUpsertRetainDuplicateItems() throws {
        _ = try insertContact(ccClubId: " 12345 ")
        let repository = CoralOrderRepository(databaseManager: dbManager)
        let order = CoralOrder(
            orderId: "00042",
            memberId: 12345,
            periodMonth: "2026-06",
            operatingDay: "2026-06-12",
            amount: 25,
            currency: "PLN",
            points: 8,
            syncedAt: "2026-06-13T00:00:00Z"
        )
        let duplicateItems = [
            item("00042", code: "A1", name: "Product", quantity: 1),
            item("00042", code: "A1", name: "Product", quantity: 2)
        ]

        XCTAssertEqual(try repository.upsertOrder(order, items: duplicateItems), .saved(orderId: "00042"))
        XCTAssertEqual(try repository.upsertOrder(order, items: duplicateItems), .saved(orderId: "00042"))
        XCTAssertEqual(try countRows("coral_orders"), 1)
        XCTAssertEqual(try countRows("coral_order_items"), 2)

        let snapshot = try fetchSnapshot(repository, contactId: 1)
        XCTAssertEqual(snapshot.summary.orderCount, 1)
        XCTAssertEqual(snapshot.monthlyBuckets.first?.products.first?.orderCount, 1)
        XCTAssertEqual(snapshot.monthlyBuckets.first?.products.first?.totalQuantity, 3)
    }

    func testSyncTargetsTrimValidateAndDeduplicateClubIDs() throws {
        try insertContact(ccClubId: " 12345 ")
        try insertContact(ccClubId: "12345")
        try insertContact(ccClubId: nil)
        try insertContact(ccClubId: "")
        try insertContact(ccClubId: "   ")
        try insertContact(ccClubId: "12x")
        try insertContact(ccClubId: "0")
        try insertContact(ccClubId: "9223372036854775808")
        try insertContact(ccClubId: "00042")

        let targets = try CoralOrderRepository(databaseManager: dbManager).syncTargets()

        XCTAssertEqual(targets.memberIDs, [12345, 42])
        XCTAssertEqual(targets.invalidClubIdCount, 3)
        XCTAssertEqual(targets.contactsChecked, 6)
    }

    func testBothForeignKeysCascadeDeletes() throws {
        let contactId = try insertContact(ccClubId: "111")
        let repository = CoralOrderRepository(databaseManager: dbManager)
        _ = try repository.upsertOrder(
            order("by-contact", memberId: 111, month: "2026-01"),
            items: [item("by-contact", name: "Product")]
        )

        try dbManager.dbWriter.write { db in
            try db.execute(sql: "DELETE FROM contacts WHERE id = ?", arguments: [contactId])
        }
        XCTAssertEqual(try countRows("coral_orders"), 0)
        XCTAssertEqual(try countRows("coral_order_items"), 0)

        let secondContactId = try insertContact(ccClubId: "222")
        _ = try repository.upsertOrder(
            order("by-order", memberId: 222, month: "2026-02"),
            items: [item("by-order", name: "Product")]
        )
        try dbManager.dbWriter.write { db in
            try db.execute(sql: "DELETE FROM coral_orders WHERE order_id = 'by-order'")
            XCTAssertEqual(try Contact.fetchOne(db, key: secondContactId)?.ccClubId, "222")
        }
        XCTAssertEqual(try countRows("coral_order_items"), 0)
    }

    func testReactiveSnapshotAggregatesCurrenciesProductsAndMissingMonths() throws {
        _ = try insertContact(ccClubId: "333")
        let repository = CoralOrderRepository(databaseManager: dbManager)
        let populatedSnapshot = expectation(description: "Receives updated purchase snapshot")
        var observedSnapshot: CoralPurchaseSnapshot?

        let observation = repository.observe(
            contactId: 1,
            onError: { error in XCTFail("Observation failed: \(error)") },
            onChange: { snapshot in
                guard snapshot.summary.orderCount == 3 else { return }
                observedSnapshot = snapshot
                populatedSnapshot.fulfill()
            }
        )
        defer { observation.cancel() }

        _ = try repository.upsertOrder(
            order("jan-1", memberId: 333, month: "2026-01", day: "2026-01-02", amount: 20, currency: "EUR", points: 5),
            items: [
                item("jan-1", code: "A1", name: "Product", quantity: 1),
                item("jan-1", name: "Unknown quantity")
            ]
        )
        _ = try repository.upsertOrder(
            order("jan-2", memberId: 333, month: "2026-01", day: "2026-01-20", amount: 40, currency: "PLN", points: 10),
            items: [item("jan-2", code: "A1", name: "Product")]
        )
        _ = try repository.upsertOrder(
            order("mar-1", memberId: 333, month: "2026-03", day: "2026-03-08", amount: 10, currency: "EUR", points: 7),
            items: [
                item("mar-1", code: "A1", name: "Product", quantity: 2),
                item("mar-1", code: "N", name: "Uncounted", quantity: nil)
            ]
        )

        wait(for: [populatedSnapshot], timeout: 3)
        let snapshot = try XCTUnwrap(observedSnapshot)
        XCTAssertEqual(snapshot.summary.orderCount, 3)
        XCTAssertEqual(snapshot.summary.lastPurchaseDay, "2026-03-08")
        XCTAssertEqual(snapshot.summary.totalPoints, 22)
        XCTAssertEqual(snapshot.summary.totalsByCurrency, ["EUR": 30, "PLN": 40])
        XCTAssertEqual(snapshot.monthlyBuckets.map(\.month), ["2026-01", "2026-02", "2026-03"])

        let january = try XCTUnwrap(snapshot.monthlyBuckets.first { $0.month == "2026-01" })
        XCTAssertEqual(january.orderCount, 2)
        XCTAssertEqual(january.totalPoints, 15)
        XCTAssertEqual(january.totalsByCurrency, ["EUR": 20, "PLN": 40])
        XCTAssertEqual(january.orderDates, ["2026-01-02", "2026-01-20"])
        let recurring = try XCTUnwrap(january.products.first { $0.productKey == "A1" })
        XCTAssertEqual(recurring.orderCount, 2)
        XCTAssertEqual(recurring.totalQuantity, 1)
        XCTAssertEqual(recurring.monthsBoughtTotal, 2)
        XCTAssertEqual(snapshot.monthlyBuckets[1].orderCount, 0)

        let march = try XCTUnwrap(snapshot.monthlyBuckets.first { $0.month == "2026-03" })
        let unknownQuantity = try XCTUnwrap(march.products.first { $0.productKey == "N" })
        XCTAssertNil(unknownQuantity.totalQuantity)
        XCTAssertEqual(unknownQuantity.monthsBoughtTotal, 1)
        XCTAssertEqual(march.orders.first?.items.count, 2)
    }

    func testLastPurchaseDaysUsesOneBatchQuery() throws {
        let firstContactId = try insertContact(ccClubId: "401")
        let secondContactId = try insertContact(ccClubId: "402")
        let repository = CoralOrderRepository(databaseManager: dbManager)
        _ = try repository.upsertOrder(
            order("first", memberId: 401, month: "2026-01", day: "2026-01-02"),
            items: []
        )
        _ = try repository.upsertOrder(
            order("second", memberId: 402, month: "2026-02", day: "2026-02-14"),
            items: []
        )

        XCTAssertEqual(
            try repository.lastPurchaseDays(contactIds: [firstContactId, secondContactId]),
            [firstContactId: "2026-01-02", secondContactId: "2026-02-14"]
        )
        XCTAssertTrue(try repository.lastPurchaseDays(contactIds: []).isEmpty)
    }

    @discardableResult
    private func insertContact(ccClubId: String) throws -> Int64 {
        try insertContact(ccClubId: Optional(ccClubId))
    }

    @discardableResult
    private func insertContact(ccClubId: String?) throws -> Int64 {
        try dbManager.dbWriter.write { db in
            try db.execute(
                sql: "INSERT INTO contacts (full_name, cc_club_id, created_at, updated_at) VALUES (?, ?, 1, 1)",
                arguments: ["Test contact", ccClubId]
            )
            return db.lastInsertedRowID
        }
    }

    private func countRows(_ table: String) throws -> Int {
        try dbManager.dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0
        }
    }

    private func fetchSnapshot(_ repository: CoralOrderRepository, contactId: Int64) throws -> CoralPurchaseSnapshot {
        let receivedSnapshot = expectation(description: "Receives purchase snapshot")
        var snapshot: CoralPurchaseSnapshot?
        let observation = repository.observe(
            contactId: contactId,
            onError: { error in XCTFail("Observation failed: \(error)") },
            onChange: {
                snapshot = $0
                receivedSnapshot.fulfill()
            }
        )
        defer { observation.cancel() }
        wait(for: [receivedSnapshot], timeout: 3)
        return try XCTUnwrap(snapshot)
    }

    private func order(
        _ id: String,
        memberId: Int,
        month: String,
        day: String? = nil,
        amount: Double = 0,
        currency: String = "",
        points: Double = 0
    ) -> CoralOrder {
        CoralOrder(
            orderId: id,
            memberId: memberId,
            periodMonth: month,
            operatingDay: day,
            amount: amount,
            currency: currency,
            points: points,
            syncedAt: "2026-12-01T00:00:00Z"
        )
    }

    private func item(
        _ orderId: String,
        code: String? = nil,
        name: String,
        quantity: Double? = nil
    ) -> CoralOrderItem {
        CoralOrderItem(orderId: orderId, productCode: code, productName: name, quantity: quantity)
    }
}

private final class RecordingErrorNotifier: ErrorNotifier {
    struct Notification {
        var title: String
        var body: String
        var deduplicationKey: String
    }

    private(set) var notifications: [Notification] = []

    func notify(title: String, body: String, deduplicationKey: String) {
        notifications.append(Notification(title: title, body: body, deduplicationKey: deduplicationKey))
    }
}
