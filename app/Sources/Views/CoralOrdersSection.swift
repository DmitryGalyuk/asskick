import AppKit
import Charts
import SwiftUI
import GRDB

struct CoralOrdersSection: View {
    let contactId: Int64
    let ccClubId: String
    let repository: CoralOrderRepository

    @State private var loadState: LoadState = .loading
    @State private var observation: AnyDatabaseCancellable?
    @State private var displayMode: DisplayMode = .whatTheyBuy
    @State private var selectedDate: Date?
    @State private var selectedMonth: String?

    private enum LoadState {
        case loading
        case loaded(CoralPurchaseSnapshot)
        case failed
    }

    private enum DisplayMode: String, CaseIterable {
        case whatTheyBuy
        case byOrders

        var title: String {
            switch self {
            case .whatTheyBuy: return "Что берёт"
            case .byOrders: return "По заказам"
            }
        }
    }

    private var hasCoralClubID: Bool {
        !ccClubId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Group {
            if !hasCoralClubID {
                statusCard("Не указан Coral ID", symbol: "person.crop.circle.badge.questionmark")
            } else {
                switch loadState {
                case .loading:
                    statusCard("Загрузка закупок…", symbol: "hourglass")
                case .failed:
                    statusCard("Не удалось загрузить закупки", symbol: "exclamationmark.triangle")
                case .loaded(let snapshot) where snapshot.summary.orderCount == 0:
                    statusCard("Закупок пока нет", symbol: "shippingbox")
                case .loaded(let snapshot):
                    ordersCard(snapshot)
                }
            }
        }
        .onAppear(perform: reload)
        .onChange(of: contactId) { _, _ in reload() }
        .onChange(of: hasCoralClubID) { _, _ in reload() }
        .onDisappear {
            observation?.cancel()
            observation = nil
        }
    }

    private func statusCard(_ message: String, symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
        }
    }

    private func ordersCard(_ snapshot: CoralPurchaseSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Text("Закупки")
                    .font(.headline)
                Spacer(minLength: 2)
                Picker("Режим закупок", selection: $displayMode) {
                    ForEach(DisplayMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 190)
                .controlSize(.small)
            }

            summaryGrid(snapshot.summary)
            chart(snapshot)
            monthlyList(snapshot)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
        }
    }

    private func summaryGrid(_ summary: CoralPurchaseSummary) -> some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
            alignment: .leading,
            spacing: 5
        ) {
            metric("Последняя", value: summary.lastPurchaseDay.map(Self.displayDate) ?? "—")
            metric("Заказов", value: "\(summary.orderCount)")
            metric("Баллы", value: "\(Self.number(summary.totalPoints)) б")
            metric(
                "Сумма",
                value: Self.currencyTotals(summary.totalsByCurrency).isEmpty
                    ? "—"
                    : Self.currencyTotals(summary.totalsByCurrency)
            )
        }
    }

    private func metric(_ title: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .foregroundStyle(.secondary)
            Text(value)
                .fontWeight(.medium)
                .fixedSize(horizontal: false, vertical: true)
                .lineLimit(2)
        }
        .font(.caption)
    }

    private func chart(_ snapshot: CoralPurchaseSnapshot) -> some View {
        let visibleMonths = Array(snapshot.monthlyBuckets.suffix(12))
        let points = visibleMonths.map {
            CoralMonthlyPoint(
                month: $0.month,
                points: $0.totalPoints,
                orderCount: $0.orderCount,
                totalsByCurrency: $0.totalsByCurrency
            )
        }
        let selectedBucket = selectedMonth.flatMap { month in
            snapshot.monthlyBuckets.first { $0.month == month }
        }

        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let selectedBucket {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text("\(Self.displayMonth(selectedBucket.month)) · \(Self.number(selectedBucket.totalPoints)) б · \(selectedBucket.orderCount) зак.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Button("Все мес.") {
                                selectedMonth = nil
                                selectedDate = nil
                            }
                            .font(.caption2)
                            .buttonStyle(.plain)
                            .foregroundStyle(.tint)
                        }
                        let totals = Self.currencyTotals(selectedBucket.totalsByCurrency)
                        if !totals.isEmpty {
                            Text("Сумма: \(totals)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                } else {
                    Text("Баллы по месяцам")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            }

            Chart(points) { point in
                if let date = Self.monthDate(point.month) {
                    BarMark(
                        x: .value("Месяц", date, unit: .month),
                        y: .value("Баллы", point.points),
                        width: .ratio(0.55)
                    )
                    .foregroundStyle(
                        selectedMonth == point.month
                            ? Color.accentColor
                            : Color.accentColor.opacity(0.65)
                    )
                }
            }
            .chartXSelection(value: $selectedDate)
            .chartXAxis {
                AxisMarks(values: .stride(by: .month)) { _ in
                    AxisValueLabel(
                        format: .dateTime.month(.abbreviated).locale(Locale(identifier: "ru_RU"))
                    )
                }
            }
            .chartYAxis(.hidden)
            .frame(height: 92)
            .onChange(of: selectedDate) { _, date in
                selectedMonth = date.map(Self.monthKey)
            }
        }
    }

    private func monthlyList(_ snapshot: CoralPurchaseSnapshot) -> some View {
        let buckets = snapshot.monthlyBuckets
            .filter { selectedMonth == nil || $0.month == selectedMonth }
            .sorted { $0.month > $1.month }

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 7) {
                ForEach(buckets) { bucket in
                    monthSection(bucket)
                }
            }
            .padding(.vertical, 1)
        }
        .frame(maxHeight: 320)
        .overlay {
            if buckets.isEmpty {
                Text("Нет данных за выбранный месяц")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func monthSection(_ bucket: CoralMonthlyBucket) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text(Self.displayMonth(bucket.month))
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                Text("\(bucket.orderCount) зак.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("\(Self.number(bucket.totalPoints)) б")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.tint)
            }

            let totals = Self.currencyTotals(bucket.totalsByCurrency)
            if !totals.isEmpty {
                Text(totals)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            switch displayMode {
            case .whatTheyBuy:
                whatTheyBuyList(bucket)
            case .byOrders:
                ordersList(bucket)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.52), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private func whatTheyBuyList(_ bucket: CoralMonthlyBucket) -> some View {
        if !bucket.orderDates.isEmpty {
            Text("Даты: \(bucket.orderDates.map(Self.shortDate).joined(separator: " · "))")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        if bucket.products.isEmpty {
            Text("Нет позиций")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            VStack(spacing: 0) {
                ForEach(bucket.products.indices, id: \.self) { index in
                    let product = bucket.products[index]
                    productRow(product)
                    if index < bucket.products.count - 1 {
                        Divider().padding(.leading, 2)
                    }
                }
            }
        }
    }

    private func productRow(_ product: CoralMonthlyProductRow) -> some View {
        HStack(alignment: .top, spacing: 5) {
            VStack(alignment: .leading, spacing: 1) {
                Text(product.productName)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(3)
                if let code = product.productCode {
                    Text(code)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 3)
            VStack(alignment: .trailing, spacing: 2) {
                if let quantity = product.totalQuantity {
                    Text("×\(Self.quantity(quantity))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if product.monthsBoughtTotal >= 2 {
                    Text("\(product.monthsBoughtTotal) мес.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func ordersList(_ bucket: CoralMonthlyBucket) -> some View {
        if bucket.orders.isEmpty {
            Text("Нет заказов")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(bucket.orders) { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Text(entry.order.operatingDay.map(Self.displayDate) ?? Self.displayMonth(entry.order.periodMonth))
                                .font(.caption.weight(.medium))
                            Text("№ \(entry.order.orderId)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 2)
                            Text("\(Self.number(entry.order.points)) б")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.tint)
                            Text(Self.orderAmount(entry.order))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if entry.items.isEmpty {
                            Text("Нет позиций")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(entry.items.indices, id: \.self) { index in
                                    let item = entry.items[index]
                                    HStack(alignment: .top, spacing: 4) {
                                        Text(item.productName)
                                            .font(.caption)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .lineLimit(3)
                                        Spacer(minLength: 3)
                                        if let quantity = item.quantity {
                                            Text("×\(Self.quantity(quantity))")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.vertical, 3)
                                    if index < entry.items.count - 1 {
                                        Divider()
                                    }
                                }
                            }
                            .padding(.leading, 6)
                        }
                    }
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.secondary.opacity(0.12), lineWidth: 1)
                    }
                }
            }
        }
    }

    private func reload() {
        observation?.cancel()
        observation = nil
        selectedDate = nil
        selectedMonth = nil
        guard hasCoralClubID else {
            loadState = .loading
            return
        }
        loadState = .loading
        observation = repository.observe(
            contactId: contactId,
            onError: { _ in loadState = .failed },
            onChange: { snapshot in loadState = .loaded(snapshot) }
        )
    }

    private static func monthDate(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM"
        return formatter.date(from: value)
    }

    private static func monthKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM"
        return formatter.string(from: date)
    }

    private static func displayMonth(_ value: String) -> String {
        guard let date = monthDate(value) else { return value }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "LLLL yyyy"
        return formatter.string(from: date).localizedCapitalized
    }

    private static func displayDate(_ value: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: value) else { return value }
        formatter.dateFormat = "dd.MM.yyyy"
        return formatter.string(from: date)
    }

    private static func shortDate(_ value: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: value) else { return value }
        formatter.dateFormat = "dd.MM"
        return formatter.string(from: date)
    }

    private static func number(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = value.rounded() == value ? 0 : 1
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private static func quantity(_ value: Double) -> String {
        number(value)
    }

    private static func currencyTotals(_ totals: [String: Double]) -> String {
        totals.keys.sorted().map { currency in
            "\(number(totals[currency] ?? 0)) \(currency)"
        }
        .joined(separator: " · ")
    }

    private static func orderAmount(_ order: CoralOrder) -> String {
        let amount = number(order.amount)
        let currency = order.currency.trimmingCharacters(in: .whitespacesAndNewlines)
        return currency.isEmpty ? amount : "\(amount) \(currency)"
    }
}
