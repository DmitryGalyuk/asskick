import AppKit
import Foundation

enum BackgroundTaskPriority: Int, Comparable {
    case low = 10
    case normal = 50
    case high = 100
    case critical = 200

    static func < (lhs: BackgroundTaskPriority, rhs: BackgroundTaskPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum BackgroundTaskOutcome: Equatable {
    case succeeded
    case skipped
    case failed(String)
}

struct BackgroundTaskRequest {
    let id: String
    let priority: BackgroundTaskPriority
    let requiresSuccessOf: String?
    let operation: @MainActor () async -> BackgroundTaskOutcome

    init(
        id: String,
        priority: BackgroundTaskPriority,
        requiresSuccessOf: String? = nil,
        operation: @escaping @MainActor () async -> BackgroundTaskOutcome
    ) {
        self.id = id
        self.priority = priority
        self.requiresSuccessOf = requiresSuccessOf
        self.operation = operation
    }
}

/// Serializes background maintenance tasks strictly in descending priority order without overlap.
@MainActor
final class BackgroundTaskManager {
    enum TaskID {
        static let databaseAutoBackup = "database.autoBackup"
        static let coralOrdersSync = "coral.ordersSync"
    }

    private struct QueuedTask {
        let request: BackgroundTaskRequest
        let sequence: UInt64
    }

    private var queue: [QueuedTask] = []
    private var nextSequence: UInt64 = 0
    private var isDraining = false
    private var schedulerTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?

    private let startupDelay: Duration
    private let repeatInterval: Duration
    private var scheduledCycleProvider: (() -> [BackgroundTaskRequest])?

    init(
        startupDelay: Duration = .seconds(7),
        repeatInterval: Duration = .seconds(60 * 60)
    ) {
        self.startupDelay = startupDelay
        self.repeatInterval = repeatInterval
    }

    var pendingTaskIDs: [String] {
        queue.map(\.request.id)
    }

    /// Enqueues a task and keeps the pending queue sorted by descending priority, then FIFO.
    func enqueue(_ request: BackgroundTaskRequest) {
        if let existingIndex = queue.firstIndex(where: { $0.request.id == request.id }) {
            let existing = queue[existingIndex]
            if request.priority > existing.request.priority {
                queue[existingIndex] = QueuedTask(request: request, sequence: existing.sequence)
                sortQueue()
            }
            return
        }
        nextSequence &+= 1
        queue.append(QueuedTask(request: request, sequence: nextSequence))
        sortQueue()
    }

    /// Executes all queued tasks strictly sequentially in priority order.
    @discardableResult
    func runPending() async -> [String: BackgroundTaskOutcome] {
        guard !isDraining else {
            AppLog.info("Background task drain skipped: already running", category: .tasks)
            return [:]
        }
        isDraining = true
        defer { isDraining = false }

        var outcomes: [String: BackgroundTaskOutcome] = [:]
        while let next = queue.first {
            queue.removeFirst()
            let request = next.request

            if let dependencyId = request.requiresSuccessOf,
               let dependencyOutcome = outcomes[dependencyId],
               dependencyOutcome != .succeeded {
                AppLog.warning(
                    "Background task skipped due to dependency: task=\(request.id), dependency=\(dependencyId), dependencyOutcome=\(outcomeLabel(dependencyOutcome))",
                    category: .tasks
                )
                outcomes[request.id] = .skipped
                continue
            }

            let startedAt = Date()
            AppLog.info(
                "Background task started: task=\(request.id), priority=\(request.priority.rawValue)",
                category: .tasks
            )
            let outcome = await request.operation()
            let duration = max(0, Date().timeIntervalSince(startedAt))
            outcomes[request.id] = outcome

            switch outcome {
            case .succeeded:
                AppLog.info(
                    "Background task completed: task=\(request.id), outcome=succeeded, duration=\(String(format: "%.3f", duration))s",
                    category: .tasks
                )
            case .skipped:
                AppLog.info(
                    "Background task completed: task=\(request.id), outcome=skipped, duration=\(String(format: "%.3f", duration))s",
                    category: .tasks
                )
            case .failed(let code):
                AppLog.error(
                    "Background task failed: task=\(request.id), code=\(code), duration=\(String(format: "%.3f", duration))s",
                    category: .tasks
                )
            }
        }
        return outcomes
    }

    /// Starts the single periodic/wake scheduler for prioritized maintenance tasks.
    func startScheduler(cycleProvider: @escaping () -> [BackgroundTaskRequest]) {
        guard schedulerTask == nil else { return }
        scheduledCycleProvider = cycleProvider

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.triggerScheduledCycle()
            }
        }

        schedulerTask = Task { [weak self, startupDelay, repeatInterval] in
            do {
                try await Task.sleep(for: startupDelay)
            } catch {
                return
            }
            await self?.triggerScheduledCycle()
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: repeatInterval)
                } catch {
                    return
                }
                await self?.triggerScheduledCycle()
            }
        }
    }

    func stopScheduler() {
        schedulerTask?.cancel()
        schedulerTask = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    @discardableResult
    func triggerScheduledCycle() async -> [String: BackgroundTaskOutcome] {
        guard let cycleProvider = scheduledCycleProvider else { return [:] }
        for request in cycleProvider() {
            enqueue(request)
        }
        return await runPending()
    }

    /// Standard scheduled maintenance cycle: daily database auto-backup (priority .high)
    /// runs strictly before Coral orders sync (priority .normal). If auto-backup fails,
    /// automatic orders sync is skipped for that cycle.
    static func makeMaintenanceCycle(
        backupService: DatabaseBackupService,
        coralSyncService: CoralOrdersSyncService
    ) -> [BackgroundTaskRequest] {
        [
            BackgroundTaskRequest(
                id: TaskID.coralOrdersSync,
                priority: .normal,
                requiresSuccessOf: TaskID.databaseAutoBackup
            ) {
                await coralSyncService.synchronizeIfDue()
            },
            BackgroundTaskRequest(
                id: TaskID.databaseAutoBackup,
                priority: .high
            ) {
                await backupService.performAutoBackupIfDue()
            }
        ]
    }

    private func sortQueue() {
        queue.sort { lhs, rhs in
            if lhs.request.priority != rhs.request.priority {
                return lhs.request.priority > rhs.request.priority
            }
            return lhs.sequence < rhs.sequence
        }
    }

    private func outcomeLabel(_ outcome: BackgroundTaskOutcome) -> String {
        switch outcome {
        case .succeeded: return "succeeded"
        case .skipped: return "skipped"
        case .failed(let code): return "failed(\(code))"
        }
    }
}
