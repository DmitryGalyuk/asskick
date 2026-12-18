import Foundation

protocol CoralOrdersFetching {
    func fetchOrders(memberID: Int, month: String) async throws -> [CoralFetchedOrder]
}

protocol CoralSessionDataRequesting {
    func requestData(
        path: String,
        method: String,
        queryItems: [URLQueryItem],
        body: Data?,
        headers: [String: String],
        acceptedStatusCodes: Set<Int>
    ) async throws -> (Data, HTTPURLResponse)
}

extension CoralSession: CoralSessionDataRequesting {}

struct CoralFetchedOrder: Equatable {
    let order: CoralOrder
    let items: [CoralOrderItem]
}

enum CoralOrdersClientError: Error, Equatable {
    case invalidMonth
    case monthOutsideRetentionWindow
    case invalidPayload
}

struct CoralOrdersClient: CoralOrdersFetching {
    private let session: any CoralSessionDataRequesting
    private let now: () -> Date
    private let calendar: Calendar

    init(
        session: any CoralSessionDataRequesting,
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = CoralOrdersClient.warsawCalendar()
    ) {
        self.session = session
        self.now = now
        self.calendar = calendar
    }

    func fetchOrders(memberID: Int, month: String) async throws -> [CoralFetchedOrder] {
        guard Self.isMonthKey(month) else {
            throw CoralOrdersClientError.invalidMonth
        }
        guard Self.isWithinRetentionWindow(month, now: now(), calendar: calendar) else {
            throw CoralOrdersClientError.monthOutsideRetentionWindow
        }

        let (data, response) = try await session.requestData(
            path: "/restApi/proxyCC4/personal-new/structure/up/profile/order/cid/\(memberID)",
            method: "GET",
            queryItems: [
                URLQueryItem(name: "language", value: CoralConfig.language),
                URLQueryItem(name: "memberId", value: String(memberID)),
                URLQueryItem(name: "month", value: month)
            ],
            body: nil,
            headers: [:],
            acceptedStatusCodes: [404]
        )
        guard response.statusCode != 404 else { return [] }

        let normalized: Data
        do {
            normalized = try CoralJSON.normalize(data)
        } catch {
            throw CoralOrdersClientError.invalidPayload
        }
        let payload: OrdersResponse
        do {
            payload = try JSONDecoder().decode(OrdersResponse.self, from: normalized)
        } catch {
            throw CoralOrdersClientError.invalidPayload
        }

        return try (payload.data ?? []).map { row in
            guard let orderID = row.orderID?.nonEmptyValue else {
                throw CoralOrdersClientError.invalidPayload
            }
            let operatingDay = row.operatingDay?.trimmingCharacters(in: .whitespacesAndNewlines)
            let responseMonth = row.month?.trimmingCharacters(in: .whitespacesAndNewlines)
            let order = CoralOrder(
                orderId: orderID,
                memberId: memberID,
                periodMonth: responseMonth.flatMap { $0.isEmpty ? nil : $0 } ?? month,
                operatingDay: operatingDay?.isEmpty == false ? operatingDay : nil,
                amount: row.amount ?? 0,
                currency: row.currency ?? "",
                points: row.points ?? 0
            )
            let items = (row.items ?? []).map { item in
                CoralOrderItem(
                    orderId: orderID,
                    productCode: item.code?.nonEmptyValue,
                    productName: item.name ?? "",
                    quantity: item.quantity,
                    amount: item.amount,
                    points: item.points
                )
            }
            return CoralFetchedOrder(order: order, items: items)
        }
    }

    static func isWithinRetentionWindow(_ month: String, now: Date, calendar: Calendar) -> Bool {
        guard isMonthKey(month),
              let currentMonth = calendar.dateInterval(of: .month, for: now)?.start,
              let lowerBound = calendar.date(byAdding: .month, value: -5, to: currentMonth),
              let requestedMonth = monthDate(month, calendar: calendar) else {
            return false
        }
        return requestedMonth >= lowerBound && requestedMonth <= currentMonth
    }

    static func warsawCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Warsaw")!
        return calendar
    }

    private static func isMonthKey(_ value: String) -> Bool {
        value.range(of: #"^\d{4}-(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil
    }

    private static func monthDate(_ value: String, calendar: Calendar) -> Date? {
        let components = value.split(separator: "-")
        guard components.count == 2,
              let year = Int(components[0]),
              let month = Int(components[1]) else {
            return nil
        }
        return calendar.date(from: DateComponents(year: year, month: month, day: 1))
    }
}

private struct OrdersResponse: Decodable {
    let data: [OrderResponse]?
}

private struct OrderResponse: Decodable {
    let orderID: FlexibleString?
    let month: String?
    let operatingDay: String?
    let amount: Double?
    let currency: String?
    let points: Double?
    let items: [OrderItemResponse]?

    enum CodingKeys: String, CodingKey {
        case orderID = "orderId"
        case month
        case operatingDay
        case amount
        case currency
        case points
        case items
    }
}

private struct OrderItemResponse: Decodable {
    let code: FlexibleString?
    let name: String?
    let quantity: Double?
    let amount: Double?
    let points: Double?
}

private struct FlexibleString: Decodable {
    let value: String

    var nonEmptyValue: String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let string = try? container.decode(String.self) {
            value = string
        } else if let integer = try? container.decode(Int64.self) {
            value = String(integer)
        } else if let number = try? container.decode(Double.self), number.isFinite {
            value = String(number)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected string or number")
        }
    }
}
