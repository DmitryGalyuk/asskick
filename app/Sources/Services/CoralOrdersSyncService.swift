import AppKit
import Foundation
import Observation

struct CoralOrdersSyncSummary: Codable, Equatable {
    let months: [String]
    let contactsChecked: Int
    let invalidClubIdCount: Int
    let apiCalls: Int
    let savedOrders: Int
    let savedItems: Int
    let skippedOrders: Int
    let duration: TimeInterval
}

@MainActor
@Observable
final class CoralOrdersSyncService {
    private enum DefaultsKey {
        static let lastSuccessfulSyncAt = "coral.orders.lastSuccessfulSyncAt"
        static let lastAttemptAt = "coral.orders.lastAttemptAt"
        static let lastSummary = "coral.orders.lastSummary"
        static let lastErrorMessage = "coral.orders.lastErrorMessage"
        static let authFailedRequiresManualRetry = "coral.orders.authFailedRequiresManualRetry"
    }

    private let repository: CoralOrderRepository
    private let clientFactory: () throws -> any CoralOrdersFetching
    private let errorNotifier: any ErrorNotifier
    private let defaults: UserDefaults
    private let now: () -> Date
    private let calendar: Calendar
    private let sleep: CoralSession.Sleeper
    private let requestInterval: Duration
    private let automaticRetryInterval: TimeInterval

    private(set) var isSyncing = false
    private(set) var lastSuccessfulSyncAt: Date?
    private(set) var lastAttemptAt: Date?
    private(set) var lastSummary: CoralOrdersSyncSummary?
    private(set) var lastErrorMessage: String?
    @ObservationIgnored private var schedulerTask: Task<Void, Never>?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?

    init(
        databaseManager: DatabaseManager,
        errorNotifier: any ErrorNotifier = NoopErrorNotifier(),
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = CoralOrdersClient.warsawCalendar(),
        requestInterval: Duration = .milliseconds(250),
        automaticRetryInterval: TimeInterval = 60 * 60,
        sleep: @escaping CoralSession.Sleeper = { try await Task.sleep(for: $0) },
        clientFactory: @escaping () throws -> any CoralOrdersFetching = {
            let credentialsStore = try KeychainCoralCredentialsStore()
            let session = CoralSession(credentialsStore: credentialsStore)
            return CoralOrdersClient(session: session)
        }
    ) {
        repository = CoralOrderRepository(databaseManager: databaseManager)
        self.errorNotifier = errorNotifier
        self.defaults = defaults
        self.now = now
        self.calendar = calendar
        self.requestInterval = requestInterval
        self.automaticRetryInterval = automaticRetryInterval
        self.sleep = sleep
        self.clientFactory = clientFactory
        lastSuccessfulSyncAt = defaults.object(forKey: DefaultsKey.lastSuccessfulSyncAt) as? Date
        lastAttemptAt = defaults.object(forKey: DefaultsKey.lastAttemptAt) as? Date
        lastSummary = defaults.data(forKey: DefaultsKey.lastSummary)
            .flatMap { try? JSONDecoder().decode(CoralOrdersSyncSummary.self, from: $0) }
        lastErrorMessage = defaults.string(forKey: DefaultsKey.lastErrorMessage)
        defaults.set(false, forKey: DefaultsKey.authFailedRequiresManualRetry)
    }

    func startScheduler() {
        guard schedulerTask == nil else { return }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.synchronizeIfDue()
            }
        }
        schedulerTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(7))
            } catch {
                return
            }
            await self?.synchronizeIfDue()
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(60 * 60))
                } catch {
                    return
                }
                await self?.synchronizeIfDue()
            }
        }
    }

    @discardableResult
    func synchronize(force: Bool) async -> CoralOrdersSyncSummary? {
        guard !isSyncing else {
            AppLog.info("Coral sync request ignored: singleFlight=true", category: .sync)
            return nil
        }
        if force {
            defaults.set(false, forKey: DefaultsKey.authFailedRequiresManualRetry)
        }
        isSyncing = true
        let startedAt = now()
        lastAttemptAt = startedAt
        defaults.set(startedAt, forKey: DefaultsKey.lastAttemptAt)
        lastErrorMessage = nil
        defaults.removeObject(forKey: DefaultsKey.lastErrorMessage)
        defer { isSyncing = false }

        AppLog.info("Coral sync started: force=\(force)", category: .sync)
        do {
            let targets = try repository.syncTargets()
            let months = requestedMonths(force: force, at: startedAt)
            guard !targets.memberIDs.isEmpty else {
                let summary = makeSummary(
                    months: months,
                    targets: targets,
                    apiCalls: 0,
                    savedOrders: 0,
                    savedItems: 0,
                    skippedOrders: 0,
                    startedAt: startedAt
                )
                completeSuccessfully(summary, at: now())
                AppLog.info(
                    "Coral sync completed: contactsChecked=\(targets.contactsChecked), invalidClubIdCount=\(targets.invalidClubIdCount), apiCalls=0, savedOrders=0, savedItems=0, skippedOrders=0, duration=\(summary.duration)",
                    category: .sync
                )
                return summary
            }

            let client = try clientFactory()
            var apiCalls = 0
            var savedOrders = 0
            var savedItems = 0
            var skippedOrders = 0
            for memberID in targets.memberIDs {
                for month in months {
                    try Task.checkCancellation()
                    if apiCalls > 0 {
                        try await sleep(requestInterval)
                    }
                    try Task.checkCancellation()
                    apiCalls += 1
                    let orders = try await client.fetchOrders(memberID: memberID, month: month)
                    for fetched in orders {
                        try Task.checkCancellation()
                        switch try repository.upsertOrder(
                            fetched.order,
                            items: fetched.items,
                            notifyMissingContact: false
                        ) {
                        case .saved:
                            savedOrders += 1
                            savedItems += fetched.items.count
                        case .skippedContactNotFound(let skippedMemberID):
                            skippedOrders += 1
                            AppLog.warning(
                                "Coral order skipped after contact changed: memberId=\(skippedMemberID), month=\(month)",
                                category: .sync
                            )
                        }
                    }
                }
            }
            try Task.checkCancellation()
            let summary = makeSummary(
                months: months,
                targets: targets,
                apiCalls: apiCalls,
                savedOrders: savedOrders,
                savedItems: savedItems,
                skippedOrders: skippedOrders,
                startedAt: startedAt
            )
            completeSuccessfully(summary, at: now())
            AppLog.info(
                "Coral sync completed: months=\(months.joined(separator: ",")), contactsChecked=\(targets.contactsChecked), invalidClubIdCount=\(targets.invalidClubIdCount), apiCalls=\(apiCalls), savedOrders=\(savedOrders), savedItems=\(savedItems), skippedOrders=\(skippedOrders), duration=\(summary.duration)",
                category: .sync
            )
            return summary
        } catch is CancellationError {
            AppLog.info("Coral sync cancelled", category: .sync)
            return nil
        } catch {
            handleFailure(error, force: force)
            return nil
        }
    }

    var toolbarHelp: String {
        if isSyncing { return "Синхронизация закупок…" }
        if let lastErrorMessage { return "Обновить закупки из Coral Club · \(lastErrorMessage)" }
        guard let lastSuccessfulSyncAt else {
            return "Обновить закупки из Coral Club (синхронизация ещё не выполнялась)"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "dd.MM HH:mm"
        return "Обновить закупки из Coral Club (последняя: \(formatter.string(from: lastSuccessfulSyncAt)))"
    }

    private func synchronizeIfDue() async {
        if defaults.bool(forKey: DefaultsKey.authFailedRequiresManualRetry) {
            return
        }
        let currentDate = now()
        if let lastSuccessfulSyncAt,
           calendar.isDate(lastSuccessfulSyncAt, inSameDayAs: currentDate) {
            return
        }
        if let lastAttemptAt,
           currentDate.timeIntervalSince(lastAttemptAt) < automaticRetryInterval {
            return
        }
        await synchronize(force: false)
    }

    private func requestedMonths(force: Bool, at date: Date) -> [String] {
        guard let currentMonth = calendar.dateInterval(of: .month, for: date)?.start else {
            return []
        }
        let maximumMonths = 6
        var monthsToFetch = 1

        if force {
            monthsToFetch = 2
        } else if let lastSuccessfulSyncAt,
                  let previousSuccessfulMonth = calendar.dateInterval(of: .month, for: lastSuccessfulSyncAt)?.start {
            let elapsedMonths = calendar.dateComponents(
                [.month],
                from: previousSuccessfulMonth,
                to: currentMonth
            ).month ?? 0
            monthsToFetch = max(monthsToFetch, min(elapsedMonths, maximumMonths))
            if calendar.component(.day, from: date) <= 10 {
                monthsToFetch = max(monthsToFetch, 2)
            }
        } else {
            monthsToFetch = 2
        }

        let months: [String] = (0..<min(monthsToFetch, maximumMonths)).compactMap { offset -> String? in
            guard let month = calendar.date(byAdding: .month, value: -offset, to: currentMonth) else {
                return nil
            }
            return monthKey(month)
        }
        return months.isEmpty ? [monthKey(currentMonth)] : months
    }

    private func monthKey(_ date: Date) -> String {
        let components = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", components.year ?? 0, components.month ?? 0)
    }

    private func makeSummary(
        months: [String],
        targets: CoralOrderRepository.SyncTargets,
        apiCalls: Int,
        savedOrders: Int,
        savedItems: Int,
        skippedOrders: Int,
        startedAt: Date
    ) -> CoralOrdersSyncSummary {
        CoralOrdersSyncSummary(
            months: months,
            contactsChecked: targets.contactsChecked,
            invalidClubIdCount: targets.invalidClubIdCount,
            apiCalls: apiCalls,
            savedOrders: savedOrders,
            savedItems: savedItems,
            skippedOrders: skippedOrders,
            duration: max(0, now().timeIntervalSince(startedAt))
        )
    }

    private func completeSuccessfully(_ summary: CoralOrdersSyncSummary, at date: Date) {
        lastSuccessfulSyncAt = date
        lastSummary = summary
        lastErrorMessage = nil
        defaults.set(date, forKey: DefaultsKey.lastSuccessfulSyncAt)
        defaults.set(try? JSONEncoder().encode(summary), forKey: DefaultsKey.lastSummary)
        defaults.removeObject(forKey: DefaultsKey.lastErrorMessage)
        defaults.set(false, forKey: DefaultsKey.authFailedRequiresManualRetry)
    }

    private func handleFailure(_ error: Error, force: Bool) {
        if let coralError = error as? CoralError, coralError == .missingCredentials, !force {
            AppLog.info("Automatic Coral sync skipped: credentialsUnavailable=true", category: .sync)
            return
        }
        let nsError = error as NSError
        let errorType = String(reflecting: type(of: error))
        let failureCode = safeFailureCode(error)
        let file = #fileID
        let line = #line
        let function = #function
        AppLog.error(
            "Coral sync failed: operation=synchronize, errorType=\(errorType), domain=\(nsError.domain), code=\(nsError.code), failureCode=\(failureCode), at \(file):\(line) \(function)",
            category: .sync
        )
        if let coralError = error as? CoralError,
           coralError == .invalidCredentials || coralError == .invalidApplicationToken {
            defaults.set(true, forKey: DefaultsKey.authFailedRequiresManualRetry)
        }
        let message = userFacingFailure(for: error)
        lastErrorMessage = message
        defaults.set(message, forKey: DefaultsKey.lastErrorMessage)
        errorNotifier.notify(
            title: "AssKick — Синхронизация закупок не выполнена",
            body: "\(message). Check logs (category: sync).",
            deduplicationKey: "coral-sync-\(failureCode)"
        )
    }

    private func safeFailureCode(_ error: Error) -> String {
        if let coralError = error as? CoralError {
            switch coralError {
            case .missingCredentials: return "MISSING_CREDENTIALS"
            case .invalidCredentials: return "INVALID_CREDENTIALS"
            case .invalidApplicationToken: return "APPLICATION_TOKEN_REJECTED"
            case .authFailed: return "AUTH_FAILED"
            case .unauthorized: return "UNAUTHORIZED"
            case .httpError(let statusCode): return "HTTP_\(statusCode)"
            case .invalidResponse: return "INVALID_RESPONSE"
            case .decodingFailed: return "DECODING_FAILED"
            case .credentialsStoreFailure: return "CREDENTIAL_STORE_FAILURE"
            }
        }
        if let clientError = error as? CoralOrdersClientError {
            switch clientError {
            case .invalidMonth: return "INVALID_MONTH"
            case .monthOutsideRetentionWindow: return "MONTH_OUTSIDE_RETENTION"
            case .invalidPayload: return "INVALID_PAYLOAD"
            }
        }
        return "SYNC_FAILURE"
    }

    private func userFacingFailure(for error: Error) -> String {
        if let coralError = error as? CoralError {
            switch coralError {
            case .missingCredentials:
                return "Учётные данные Coral Club не найдены в Связке ключей"
            case .invalidCredentials:
                return "Coral Club отклонил учётные данные"
            case .invalidApplicationToken:
                return "Coral Club отклонил идентификатор приложения"
            case .httpError(let statusCode):
                return "Ошибка Coral Club: HTTP \(statusCode)"
            default:
                return "Синхронизация Coral Club завершилась ошибкой (\(safeFailureCode(error)))"
            }
        }
        return "Синхронизация Coral Club завершилась ошибкой (\(safeFailureCode(error)))"
    }
}
