import Foundation
import GRDB
import XCTest
@testable import AssKick

final class CoralOrdersClientTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockOrdersURLProtocol.reset()
    }

    override func tearDown() {
        MockOrdersURLProtocol.reset()
        super.tearDown()
    }

    func testClientParsesScriptPrefixedOrdersAndPreservesZeroValues() async throws {
        let body = Data("""
        <script>window.zone = "Europe/Warsaw";</script>
        {"data":[{"orderId":12345,"amount":12.5,"currency":"PLN","points":7,
          "operatingDay":"","items":[{"code":987,"name":"Leaflet","quantity":1,"amount":0,"points":0}]}]}
        """.utf8)
        MockOrdersURLProtocol.configure { request in
            switch request.url?.path {
            case "/":
                return (200, Data())
            case "/ajax/modalAuth.php":
                return (200, Data(#"{"ACTION":"reload"}"#.utf8))
            case "/restApi/proxyCC4/auth/session":
                return (200, Data(#"{"success":true,"data":{"expires_in":1800,"access_token":"test-token"}}"#.utf8))
            case "/restApi/proxyCC4/personal-new/structure/up/profile/order/cid/321":
                return (200, body)
            default:
                XCTFail("Unexpected request path")
                return (500, Data())
            }
        }

        let client = makeClient()
        let orders = try await client.fetchOrders(memberID: 321, month: "2026-12")

        let fetched = try XCTUnwrap(orders.first)
        XCTAssertEqual(fetched.order.orderId, "12345")
        XCTAssertEqual(fetched.order.memberId, 321)
        XCTAssertEqual(fetched.order.periodMonth, "2026-12")
        XCTAssertNil(fetched.order.operatingDay)
        XCTAssertEqual(fetched.order.amount, 12.5)
        XCTAssertEqual(fetched.items.first?.productCode, "987")
        XCTAssertEqual(fetched.items.first?.amount, 0)
        XCTAssertEqual(fetched.items.first?.points, 0)
        XCTAssertFalse(MockOrdersURLProtocol.requests.contains {
            $0.url?.path == "/restApi/proxyCC4/personal-new/structure/reports"
        })
        let orderRequest = try XCTUnwrap(MockOrdersURLProtocol.requests.first {
            $0.url?.path.hasSuffix("/cid/321") == true
        })
        let query = URLComponents(url: try XCTUnwrap(orderRequest.url), resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(query?.first { $0.name == "language" }?.value, "pl")
        XCTAssertEqual(query?.first { $0.name == "memberId" }?.value, "321")
        XCTAssertEqual(query?.first { $0.name == "month" }?.value, "2026-12")
    }

    func testClientTreats404AsNoOrders() async throws {
        MockOrdersURLProtocol.configure { request in
            switch request.url?.path {
            case "/":
                return (200, Data())
            case "/ajax/modalAuth.php":
                return (200, Data(#"{"ACTION":"reload"}"#.utf8))
            case "/restApi/proxyCC4/auth/session":
                return (200, Data(#"{"success":true,"data":{"expires_in":1800,"access_token":"test-token"}}"#.utf8))
            default:
                return (404, Data())
            }
        }
        let client = makeClient()

        let orders = try await client.fetchOrders(memberID: 321, month: "2026-12")
        XCTAssertTrue(orders.isEmpty)
    }

    func testClientRejectsMonthOutsideSixMonthRetentionWindowBeforeRequest() async {
        let client = makeClient()
        do {
            _ = try await client.fetchOrders(memberID: 321, month: "2026-06")
            XCTFail("Expected retention-window rejection")
        } catch {
            XCTAssertEqual(error as? CoralOrdersClientError, .monthOutsideRetentionWindow)
        }
        XCTAssertTrue(MockOrdersURLProtocol.requests.isEmpty)
    }

    private func makeSession() -> CoralSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockOrdersURLProtocol.self]
        return CoralSession(
            configuration: configuration,
            credentialsStore: TestCoralCredentialsStore(),
            now: { Date(timeIntervalSince1970: 1_797_000_000) },
            sleep: { _ in }
        )
    }

    private func makeClient() -> CoralOrdersClient {
        let fixedNow = ISO8601DateFormatter().date(from: "2026-12-18T12:00:00Z")!
        return CoralOrdersClient(
            session: makeSession(),
            now: { fixedNow },
            calendar: CoralOrdersClient.warsawCalendar()
        )
    }
}

@MainActor
final class CoralOrdersSyncServiceTests: XCTestCase {
    func testForcedSyncUsesOnlyLocalIDsAndFetchesTwoRecentMonths() async throws {
        let dbManager = try DatabaseManager.inMemory()
        try insertContact(ccClubId: " 321 ", in: dbManager)
        let client = RecordingOrdersClient()
        let defaults = makeDefaults()
        let fixedNow = date("2026-12-18T12:00:00Z")
        let service = CoralOrdersSyncService(
            databaseManager: dbManager,
            defaults: defaults,
            now: { fixedNow },
            calendar: CoralOrdersClient.warsawCalendar(),
            requestInterval: .zero,
            sleep: { _ in },
            clientFactory: { client }
        )

        let result = await service.synchronize(force: true)
        let summary = try XCTUnwrap(result)

        XCTAssertEqual(client.requests.map(\.month), ["2026-12", "2026-11"])
        XCTAssertEqual(client.requests.map(\.memberID), [321, 321])
        XCTAssertEqual(summary.months, ["2026-12", "2026-11"])
        XCTAssertEqual(summary.apiCalls, 2)
        XCTAssertEqual(summary.savedOrders, 1)
        XCTAssertEqual(try countRows("coral_orders", in: dbManager), 1)
    }

    func testAutomaticCatchUpIsCappedAtSixMonths() async throws {
        let dbManager = try DatabaseManager.inMemory()
        try insertContact(ccClubId: "654", in: dbManager)
        let defaults = makeDefaults()
        defaults.set(date("2025-01-15T12:00:00Z"), forKey: "coral.orders.lastSuccessfulSyncAt")
        let client = RecordingOrdersClient()
        let fixedNow = date("2026-12-18T12:00:00Z")
        let service = CoralOrdersSyncService(
            databaseManager: dbManager,
            defaults: defaults,
            now: { fixedNow },
            calendar: CoralOrdersClient.warsawCalendar(),
            requestInterval: .zero,
            sleep: { _ in },
            clientFactory: { client }
        )

        let result = await service.synchronize(force: false)
        let summary = try XCTUnwrap(result)

        XCTAssertEqual(summary.months, ["2026-12", "2026-11", "2026-10", "2026-09", "2026-08", "2026-07"])
        XCTAssertEqual(summary.apiCalls, 6)
    }

    func testEmptyLocalTargetSetDoesNotCreateClient() async throws {
        let dbManager = try DatabaseManager.inMemory()
        let fixedNow = date("2026-12-18T12:00:00Z")
        let service = CoralOrdersSyncService(
            databaseManager: dbManager,
            defaults: makeDefaults(),
            now: { fixedNow },
            clientFactory: {
                XCTFail("Client must not be created without valid local Coral IDs")
                return RecordingOrdersClient()
            }
        )

        let result = await service.synchronize(force: true)
        let summary = try XCTUnwrap(result)

        XCTAssertEqual(summary.apiCalls, 0)
        XCTAssertEqual(summary.savedOrders, 0)
        XCTAssertNotNil(service.lastSuccessfulSyncAt)
    }

    private func insertContact(ccClubId: String, in manager: DatabaseManager) throws {
        try manager.dbWriter.write { db in
            try db.execute(
                sql: "INSERT INTO contacts (full_name, cc_club_id, created_at, updated_at) VALUES ('Test', ?, 1, 1)",
                arguments: [ccClubId]
            )
        }
    }

    private func countRows(_ table: String, in manager: DatabaseManager) throws -> Int {
        try manager.dbWriter.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0
        }
    }

    private func makeDefaults() -> UserDefaults {
        let suiteName = "CoralOrdersSyncTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private func date(_ value: String) -> Date {
        ISO8601DateFormatter().date(from: value)!
    }
}

private final class RecordingOrdersClient: CoralOrdersFetching {
    struct Request {
        let memberID: Int
        let month: String
    }

    private(set) var requests: [Request] = []

    func fetchOrders(memberID: Int, month: String) async throws -> [CoralFetchedOrder] {
        requests.append(Request(memberID: memberID, month: month))
        guard month == "2026-12" else { return [] }
        let order = CoralOrder(
            orderId: "local-\(memberID)",
            memberId: memberID,
            periodMonth: month,
            amount: 10,
            currency: "PLN",
            points: 2
        )
        return [CoralFetchedOrder(order: order, items: [
            CoralOrderItem(orderId: order.orderId, productName: "Test", amount: 0, points: 0)
        ])]
    }
}

private final class TestCoralCredentialsStore: CoralCredentialsStore {
    func save(login: String, password: String) throws {}
    func load() throws -> CoralCredentials? {
        CoralCredentials(login: "test-login", password: "test-password")
    }
    func delete() throws {}
}

private final class MockOrdersURLProtocol: URLProtocol {
    typealias Handler = (URLRequest) -> (Int, Data)
    private static let lock = NSLock()
    private static var handler: Handler?
    private static var recordedRequests: [URLRequest] = []

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    static func configure(handler: @escaping Handler) {
        lock.lock()
        self.handler = handler
        recordedRequests = []
        lock.unlock()
    }

    static func reset() {
        lock.lock()
        handler = nil
        recordedRequests = []
        lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.recordedRequests.append(request)
        let response = Self.handler?(request) ?? (500, Data())
        Self.lock.unlock()
        guard let url = request.url,
              let httpResponse = HTTPURLResponse(
                url: url,
                statusCode: response.0,
                httpVersion: "HTTP/1.1",
                headerFields: nil
              ) else {
            client?.urlProtocol(self, didFailWithError: CoralError.invalidResponse)
            return
        }
        client?.urlProtocol(self, didReceive: httpResponse, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: response.1)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
