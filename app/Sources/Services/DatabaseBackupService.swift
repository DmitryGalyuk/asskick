import AppKit
import Darwin
import Foundation
import GRDB
import Observation

enum DatabaseBackupKind: Sendable {
    case automatic
    case manual
}

enum DatabaseBackupError: LocalizedError, Equatable {
    case selectedFolderUnavailable(folderName: String)
    case folderCreationFailed(folderName: String, code: String)
    case targetNotWritable(folderName: String)
    case snapshotCreationFailed(code: String)
    case quickCheckFailed(result: String)
    case atomicMoveFailed(code: String)
    case backupAlreadyInProgress

    var failureCode: String {
        switch self {
        case .selectedFolderUnavailable: return "FOLDER_UNAVAILABLE"
        case .folderCreationFailed(_, let code): return "FOLDER_CREATE_\(code)"
        case .targetNotWritable: return "FOLDER_NOT_WRITABLE"
        case .snapshotCreationFailed(let code): return "SNAPSHOT_\(code)"
        case .quickCheckFailed: return "QUICK_CHECK_FAILED"
        case .atomicMoveFailed(let code): return "ATOMIC_MOVE_\(code)"
        case .backupAlreadyInProgress: return "BACKUP_IN_PROGRESS"
        }
    }

    var errorDescription: String? {
        switch self {
        case .selectedFolderUnavailable(let folderName):
            return "Выбранная папка резервных копий «\(folderName)» недоступна."
        case .folderCreationFailed(let folderName, _):
            return "Не удалось создать папку резервных копий «\(folderName)»."
        case .targetNotWritable(let folderName):
            return "Нет доступа для записи в папку резервных копий «\(folderName)»."
        case .snapshotCreationFailed:
            return "Не удалось создать снимок базы данных."
        case .quickCheckFailed:
            return "Проверка целостности резервной копии не пройдена."
        case .atomicMoveFailed:
            return "Не удалось сохранить резервную копию в целевую папку."
        case .backupAlreadyInProgress:
            return "Резервное копирование уже выполняется."
        }
    }

    var shortEnglishStatus: String {
        switch self {
        case .selectedFolderUnavailable:
            return "Selected backup folder unavailable"
        case .folderCreationFailed:
            return "Failed to create backup folder"
        case .targetNotWritable:
            return "Backup folder is not writable"
        case .snapshotCreationFailed:
            return "Failed to create SQLite snapshot"
        case .quickCheckFailed:
            return "Integrity check (quick_check) failed"
        case .atomicMoveFailed:
            return "Failed to save backup file atomically"
        case .backupAlreadyInProgress:
            return "Backup already in progress"
        }
    }
}

/// Pure, deterministic GFS rotation planner for automatic SQLite backups.
enum DatabaseBackupRotation {
    static let dailyRetentionCount = 7
    static let weeklyRetentionCount = 5
    static let monthlyRetentionCount = 5

    struct Plan: Equatable {
        let keep: Set<URL>
        let delete: [URL]
    }

    private struct ParsedBackup {
        let url: URL
        let fileName: String
        let date: Date
        let dayKey: DayKey
        let weekKey: WeekKey
        let monthKey: MonthKey
        let isSunday: Bool
        let isFirstOfMonth: Bool
    }

    private struct DayKey: Hashable, Comparable {
        let year: Int
        let month: Int
        let day: Int

        static func < (lhs: DayKey, rhs: DayKey) -> Bool {
            (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
        }
    }

    private struct WeekKey: Hashable, Comparable {
        let yearForWeekOfYear: Int
        let weekOfYear: Int

        static func < (lhs: WeekKey, rhs: WeekKey) -> Bool {
            (lhs.yearForWeekOfYear, lhs.weekOfYear) < (rhs.yearForWeekOfYear, rhs.weekOfYear)
        }
    }

    private struct MonthKey: Hashable, Comparable {
        let year: Int
        let month: Int

        static func < (lhs: MonthKey, rhs: MonthKey) -> Bool {
            (lhs.year, lhs.month) < (rhs.year, rhs.month)
        }
    }

    private static let autoBackupRegex = try! NSRegularExpression(
        pattern: #"^asskick-(\d{4})-(\d{2})-(\d{2})_(\d{2})(\d{2})(\d{2})(?:-v\d+)?\.sqlite$"#
    )

    /// Strictly parses `asskick-YYYY-MM-DD_HHMMSS[-v<N>].sqlite` into a valid calendar `Date`.
    static func parseAutoBackupDate(
        from fileName: String,
        calendar baseCalendar: Calendar,
        timeZone: TimeZone
    ) -> Date? {
        guard !fileName.hasPrefix(".") else { return nil }
        let fullRange = NSRange(location: 0, length: fileName.utf16.count)
        guard let match = autoBackupRegex.firstMatch(in: fileName, range: fullRange),
              match.numberOfRanges == 7 else {
            return nil
        }

        func captureInt(_ index: Int) -> Int? {
            guard let range = Range(match.range(at: index), in: fileName) else { return nil }
            return Int(fileName[range])
        }

        guard let year = captureInt(1),
              let month = captureInt(2),
              let day = captureInt(3),
              let hour = captureInt(4),
              let minute = captureInt(5),
              let second = captureInt(6) else {
            return nil
        }

        var calendar = baseCalendar
        calendar.timeZone = timeZone

        let input = DateComponents(
            calendar: calendar,
            timeZone: timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second
        )
        guard let date = calendar.date(from: input) else { return nil }

        // Reject overflowed calendar values such as 2026-02-31 or 25:00:00.
        let roundTrip = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard roundTrip.year == year,
              roundTrip.month == month,
              roundTrip.day == day,
              roundTrip.hour == hour,
              roundTrip.minute == minute,
              roundTrip.second == second else {
            return nil
        }
        return date
    }

    /// Computes which automatic backups to keep and which to delete under GFS `7d / 5w / 5m`.
    /// Manual backups, hidden files, foreign files, and `protectedURL` are never deleted.
    static func planRotation(
        urls: [URL],
        calendar baseCalendar: Calendar,
        timeZone: TimeZone,
        protectedURL: URL,
        dailyCount: Int = dailyRetentionCount,
        weeklyCount: Int = weeklyRetentionCount,
        monthlyCount: Int = monthlyRetentionCount
    ) -> Plan {
        var calendar = baseCalendar
        calendar.timeZone = timeZone

        let protectedPath = protectedURL.standardizedFileURL.path
        var parsed: [ParsedBackup] = []
        var keep: Set<URL> = []

        for url in urls {
            let standardizedPath = url.standardizedFileURL.path
            let fileName = url.lastPathComponent
            if standardizedPath == protectedPath {
                keep.insert(url)
            }
            guard let date = parseAutoBackupDate(from: fileName, calendar: calendar, timeZone: timeZone) else {
                continue
            }
            let dayComps = calendar.dateComponents([.year, .month, .day, .weekday], from: date)
            let weekComps = calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
            guard let year = dayComps.year,
                  let month = dayComps.month,
                  let day = dayComps.day,
                  let weekday = dayComps.weekday,
                  let yearForWeek = weekComps.yearForWeekOfYear,
                  let weekOfYear = weekComps.weekOfYear else {
                continue
            }
            parsed.append(
                ParsedBackup(
                    url: url,
                    fileName: fileName,
                    date: date,
                    dayKey: DayKey(year: year, month: month, day: day),
                    weekKey: WeekKey(yearForWeekOfYear: yearForWeek, weekOfYear: weekOfYear),
                    monthKey: MonthKey(year: year, month: month),
                    isSunday: weekday == 1,
                    isFirstOfMonth: day == 1
                )
            )
        }

        // 1. Last N calendar days with an auto backup (newest snapshot per day).
        let byDay = Dictionary(grouping: parsed, by: \.dayKey)
        for dayKey in byDay.keys.sorted(by: >).prefix(max(0, dailyCount)) {
            if let winner = byDay[dayKey].flatMap(newest) {
                keep.insert(winner.url)
            }
        }

        // 2. Last N calendar weeks with an auto backup (prefer newest Sunday, else newest in week).
        let byWeek = Dictionary(grouping: parsed, by: \.weekKey)
        for weekKey in byWeek.keys.sorted(by: >).prefix(max(0, weeklyCount)) {
            guard let entries = byWeek[weekKey] else { continue }
            let sundays = entries.filter(\.isSunday)
            if let winner = newest(in: sundays.isEmpty ? entries : sundays) {
                keep.insert(winner.url)
            }
        }

        // 3. Last N calendar months with an auto backup (prefer newest 1st-of-month, else newest in month).
        let byMonth = Dictionary(grouping: parsed, by: \.monthKey)
        for monthKey in byMonth.keys.sorted(by: >).prefix(max(0, monthlyCount)) {
            guard let entries = byMonth[monthKey] else { continue }
            let firstDays = entries.filter(\.isFirstOfMonth)
            if let winner = newest(in: firstDays.isEmpty ? entries : firstDays) {
                keep.insert(winner.url)
            }
        }

        let keepPaths = Set(keep.map { $0.standardizedFileURL.path })
        let toDelete = parsed
            .filter { entry in
                let path = entry.url.standardizedFileURL.path
                return path != protectedPath && !keepPaths.contains(path)
            }
            .sorted { $0.fileName < $1.fileName }
            .map(\.url)

        return Plan(keep: keep, delete: toDelete)
    }

    private static func newest(in entries: [ParsedBackup]) -> ParsedBackup? {
        entries.max { lhs, rhs in
            if lhs.date != rhs.date {
                return lhs.date < rhs.date
            }
            return lhs.fileName < rhs.fileName
        }
    }
}

/// Manages consistent SQLite snapshots (`VACUUM INTO`), integrity verification, atomic saves,
/// bookmark-based folder persistence (without App Sandbox), and GFS rotation.
@MainActor
@Observable
final class DatabaseBackupService {
    enum DefaultsKey {
        static let folderBookmark = "backups.folderBookmark"
        static let folderPath = "backups.folderPath"
        static let lastAutoBackupAt = "backups.lastAutoBackupAt"
    }

    typealias SnapshotWriter = @Sendable (DatabaseManager, URL) throws -> Void
    typealias IntegrityChecker = @Sendable (URL) throws -> String
    typealias SchemaVersionReader = @Sendable (URL) throws -> String

    struct ResolvedFolder: Equatable {
        let url: URL
        let isCustom: Bool
    }

    private let databaseManager: DatabaseManager
    private let notifier: any BackupNotifier
    private let defaults: UserDefaults
    private let fileManager: FileManager
    private let now: () -> Date
    private let calendar: Calendar
    private let timeZone: TimeZone
    private let defaultBackupFolderURL: URL
    private let temporaryDirectoryURL: URL
    private let snapshotWriter: SnapshotWriter
    private let integrityChecker: IntegrityChecker
    private let schemaVersionReader: SchemaVersionReader

    private(set) var isBackingUp = false
    private(set) var currentFolderName = "Backups"
    private(set) var currentFolderIsAvailable = true
    private(set) var lastAutoBackupAt: Date?
    private(set) var lastErrorMessage: String?

    init(
        databaseManager: DatabaseManager,
        notifier: any BackupNotifier = NoopErrorNotifier(),
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = .current,
        timeZone: TimeZone = .current,
        defaultBackupFolderURL: URL = DatabaseBackupService.defaultFolderURL(),
        temporaryDirectoryURL: URL = FileManager.default.temporaryDirectory,
        snapshotWriter: @escaping SnapshotWriter = DatabaseBackupService.defaultSnapshotWriter,
        integrityChecker: @escaping IntegrityChecker = DatabaseBackupService.defaultIntegrityChecker,
        schemaVersionReader: @escaping SchemaVersionReader = DatabaseBackupService.defaultSchemaVersionReader
    ) {
        self.databaseManager = databaseManager
        self.notifier = notifier
        self.defaults = defaults
        self.fileManager = fileManager
        self.now = now
        self.calendar = calendar
        self.timeZone = timeZone
        self.defaultBackupFolderURL = defaultBackupFolderURL
        self.temporaryDirectoryURL = temporaryDirectoryURL
        self.snapshotWriter = snapshotWriter
        self.integrityChecker = integrityChecker
        self.schemaVersionReader = schemaVersionReader
        self.lastAutoBackupAt = defaults.object(forKey: DefaultsKey.lastAutoBackupAt) as? Date
        refreshFolderStatus()
    }

    nonisolated static func defaultFolderURL() -> URL {
        DatabaseManager.defaultDatabaseURL
            .deletingLastPathComponent()
            .appendingPathComponent("Backups", isDirectory: true)
    }

    nonisolated static let defaultSnapshotWriter: SnapshotWriter = { databaseManager, destinationURL in
        let escapedPath = destinationURL.path.replacingOccurrences(of: "'", with: "''")
        try databaseManager.dbWriter.writeWithoutTransaction { db in
            try db.execute(sql: "VACUUM INTO '\(escapedPath)'")
        }
    }

    nonisolated static let defaultIntegrityChecker: IntegrityChecker = { fileURL in
        var config = Configuration()
        config.readonly = true
        let queue = try DatabaseQueue(path: fileURL.path, configuration: config)
        let results = try queue.read { db in
            try String.fetchAll(db, sql: "PRAGMA quick_check")
        }
        return results.joined(separator: "; ")
    }

    nonisolated static let defaultSchemaVersionReader: SchemaVersionReader = { fileURL in
        let identifier = try DatabaseManager.readSchemaVersion(from: fileURL)
        guard let shortTag = DatabaseManager.shortVersionTag(for: identifier) else {
            throw DatabaseError.schemaVersionMismatch(actual: identifier, expected: DatabaseManager.expectedSchemaVersion)
        }
        return shortTag
    }

    // MARK: - Menu Status Strings

    var menuFolderStatusText: String {
        currentFolderIsAvailable
            ? "Folder: \(currentFolderName)"
            : "Folder: \(currentFolderName) (unavailable)"
    }

    var menuLastBackupStatusText: String {
        guard let lastAutoBackupAt else {
            return "Last auto backup: never"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return "Last auto backup: \(formatter.string(from: lastAutoBackupAt))"
    }

    var menuLastErrorStatusText: String? {
        guard let lastErrorMessage else { return nil }
        return "Last error: \(lastErrorMessage)"
    }

    // MARK: - Folder Persistence & Resolution

    func refreshFolderStatus() {
        switch resolveTargetFolder(createDefaultIfNeeded: false) {
        case .success(let resolved):
            currentFolderName = resolved.url.lastPathComponent
            currentFolderIsAvailable = true
        case .failure(let error):
            if case .selectedFolderUnavailable(let folderName) = error {
                currentFolderName = folderName
            } else {
                currentFolderName = configuredFolderDisplayName()
            }
            currentFolderIsAvailable = false
        }
    }

    func resolveTargetFolder(createDefaultIfNeeded: Bool) -> Result<ResolvedFolder, DatabaseBackupError> {
        let bookmarkData = defaults.data(forKey: DefaultsKey.folderBookmark)
        let savedPath = defaults.string(forKey: DefaultsKey.folderPath)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }

        if let bookmarkData {
            var isStale = false
            do {
                let resolvedURL = try URL(
                    resolvingBookmarkData: bookmarkData,
                    options: [],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                )
                if isDirectory(at: resolvedURL) {
                    if isStale {
                        persistBookmark(for: resolvedURL)
                        AppLog.info("Refreshed stale backup folder bookmark", category: .backup)
                    }
                    return .success(ResolvedFolder(url: resolvedURL, isCustom: true))
                }
                AppLog.warning("Resolved custom backup folder bookmark is unavailable", category: .backup)
                return .failure(.selectedFolderUnavailable(folderName: resolvedURL.lastPathComponent))
            } catch {
                AppLog.warning(
                    "Failed to resolve backup folder bookmark: errorType=\(String(reflecting: type(of: error))), at \(#fileID):\(#line) \(#function)",
                    category: .backup
                )
                if let savedPath {
                    let fallbackURL = URL(fileURLWithPath: savedPath, isDirectory: true)
                    if isDirectory(at: fallbackURL) {
                        persistBookmark(for: fallbackURL)
                        return .success(ResolvedFolder(url: fallbackURL, isCustom: true))
                    }
                    return .failure(.selectedFolderUnavailable(folderName: fallbackURL.lastPathComponent))
                }
                return .failure(.selectedFolderUnavailable(folderName: configuredFolderDisplayName()))
            }
        }

        if let savedPath {
            let pathURL = URL(fileURLWithPath: savedPath, isDirectory: true)
            if isDirectory(at: pathURL) {
                return .success(ResolvedFolder(url: pathURL, isCustom: true))
            }
            return .failure(.selectedFolderUnavailable(folderName: pathURL.lastPathComponent))
        }

        if createDefaultIfNeeded {
            do {
                try fileManager.createDirectory(at: defaultBackupFolderURL, withIntermediateDirectories: true)
            } catch {
                let nsError = error as NSError
                return .failure(
                    .folderCreationFailed(
                        folderName: defaultBackupFolderURL.lastPathComponent,
                        code: "\(nsError.domain)_\(nsError.code)"
                    )
                )
            }
        }
        return .success(ResolvedFolder(url: defaultBackupFolderURL, isCustom: false))
    }

    func setCustomBackupFolder(_ url: URL) {
        persistBookmark(for: url)
        currentFolderName = url.lastPathComponent
        currentFolderIsAvailable = isDirectory(at: url)
        lastErrorMessage = nil
        AppLog.info("Backup folder updated", category: .backup)
    }

    private func persistBookmark(for url: URL) {
        defaults.set(url.path, forKey: DefaultsKey.folderPath)
        do {
            let bookmark = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            defaults.set(bookmark, forKey: DefaultsKey.folderBookmark)
        } catch {
            let nsError = error as NSError
            AppLog.warning(
                "Could not create backup folder bookmark: domain=\(nsError.domain), code=\(nsError.code), at \(#fileID):\(#line) \(#function)",
                category: .backup
            )
        }
    }

    private func configuredFolderDisplayName() -> String {
        if let savedPath = defaults.string(forKey: DefaultsKey.folderPath),
           !savedPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: savedPath).lastPathComponent
        }
        return defaultBackupFolderURL.lastPathComponent
    }

    private func isDirectory(at url: URL) -> Bool {
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    // MARK: - User Actions

    func chooseBackupFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Выбрать"
        panel.message = "Выберите папку для хранения резервных копий базы AssKick"

        if case .success(let resolved) = resolveTargetFolder(createDefaultIfNeeded: false) {
            panel.directoryURL = resolved.url
        }

        if panel.runModal() == .OK, let selectedURL = panel.url {
            setCustomBackupFolder(selectedURL)
        }
    }

    func revealBackupsInFinder() {
        switch resolveTargetFolder(createDefaultIfNeeded: true) {
        case .success(let resolved):
            currentFolderName = resolved.url.lastPathComponent
            currentFolderIsAvailable = true
            NSWorkspace.shared.open(resolved.url)
        case .failure(let error):
            currentFolderIsAvailable = false
            lastErrorMessage = error.shortEnglishStatus
            AppLog.error(
                "Reveal backups failed: failureCode=\(error.failureCode), at \(#fileID):\(#line) \(#function)",
                category: .backup
            )
            presentErrorAlert(error)
        }
    }

    func presentErrorAlert(_ error: DatabaseBackupError) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Ошибка резервного копирования"
        alert.informativeText = "\(error.errorDescription ?? error.shortEnglishStatus)\n\nПодробности записаны в журнал (category: backup)."
        alert.addButton(withTitle: "ОК")
        alert.runModal()
    }

    // MARK: - Backup Execution

    func isAutoBackupDue(at date: Date) -> Bool {
        guard let lastAutoBackupAt else { return true }
        var localCalendar = calendar
        localCalendar.timeZone = timeZone
        return !localCalendar.isDate(lastAutoBackupAt, inSameDayAs: date)
    }

    /// Runs the daily automatic backup if one has not yet succeeded during the current local day.
    func performAutoBackupIfDue() async -> BackgroundTaskOutcome {
        let currentDate = now()
        guard isAutoBackupDue(at: currentDate) else {
            AppLog.info("Automatic database backup skipped: already completed today", category: .backup)
            return .succeeded
        }
        let result = await performBackup(kind: .automatic, at: currentDate)
        switch result {
        case .success:
            return .succeeded
        case .failure(let error):
            return .failed(error.failureCode)
        }
    }

    /// Runs an on-demand manual backup (`-manual`), without GFS rotation and without affecting `lastAutoBackupAt`.
    @discardableResult
    func performManualBackup(showErrorAlert: Bool = false) async -> Result<URL, DatabaseBackupError> {
        let result = await performBackup(kind: .manual, at: now())
        if case .failure(let error) = result, showErrorAlert {
            presentErrorAlert(error)
        }
        return result
    }

    func performBackup(kind: DatabaseBackupKind, at timestamp: Date? = nil) async -> Result<URL, DatabaseBackupError> {
        guard !isBackingUp else {
            AppLog.info("Database backup skipped: singleFlight=true", category: .backup)
            return .failure(.backupAlreadyInProgress)
        }

        let backupDate = timestamp ?? now()
        let folderResult = resolveTargetFolder(createDefaultIfNeeded: true)
        guard case .success(let resolvedFolder) = folderResult else {
            if case .failure(let error) = folderResult {
                handleBackupFailure(error, kind: kind)
                return .failure(error)
            }
            let fallback = DatabaseBackupError.selectedFolderUnavailable(folderName: configuredFolderDisplayName())
            handleBackupFailure(fallback, kind: kind)
            return .failure(fallback)
        }

        currentFolderName = resolvedFolder.url.lastPathComponent
        currentFolderIsAvailable = true
        isBackingUp = true
        let startedAt = now()
        let kindLabel = kind == .automatic ? "auto" : "manual"
        AppLog.info("Database backup started: kind=\(kindLabel)", category: .backup)

        defer {
            isBackingUp = false
        }

        let databaseManager = self.databaseManager
        let targetFolder = resolvedFolder.url
        let tempDir = self.temporaryDirectoryURL
        let calendar = self.calendar
        let timeZone = self.timeZone
        let snapshotWriter = self.snapshotWriter
        let integrityChecker = self.integrityChecker
        let schemaVersionReader = self.schemaVersionReader

        let workerOutcome = await Task.detached(priority: .utility) { () -> Result<(finalURL: URL, deletedCount: Int, deletionErrors: Int), DatabaseBackupError> in
            let fm = FileManager.default
            var localTempURL: URL?
            var targetTempURL: URL?

            defer {
                if let localTempURL, fm.fileExists(atPath: localTempURL.path) {
                    try? fm.removeItem(at: localTempURL)
                }
                if let targetTempURL, fm.fileExists(atPath: targetTempURL.path) {
                    try? fm.removeItem(at: targetTempURL)
                }
            }

            // 1. Check directory existence and writability.
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: targetFolder.path, isDirectory: &isDir), isDir.boolValue else {
                return .failure(.selectedFolderUnavailable(folderName: targetFolder.lastPathComponent))
            }

            // 2. Create consistent snapshot in local temporary directory via VACUUM INTO.
            let localFile = tempDir.appendingPathComponent("asskick-backup-\(UUID().uuidString).sqlite")
            localTempURL = localFile
            do {
                try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                try snapshotWriter(databaseManager, localFile)
            } catch {
                let nsError = error as NSError
                AppLog.error(
                    "Database snapshot creation failed: kind=\(kindLabel), errorType=\(String(reflecting: type(of: error))), domain=\(nsError.domain), code=\(nsError.code), at \(#fileID):\(#line) \(#function)",
                    category: .backup
                )
                return .failure(.snapshotCreationFailed(code: "\(nsError.domain)_\(nsError.code)"))
            }

            // 3. Verify snapshot read-only with PRAGMA quick_check.
            do {
                let checkResult = try integrityChecker(localFile)
                guard checkResult == "ok" else {
                    AppLog.error(
                        "Database snapshot integrity check failed: kind=\(kindLabel), result=\(checkResult), at \(#fileID):\(#line) \(#function)",
                        category: .backup
                    )
                    return .failure(.quickCheckFailed(result: checkResult))
                }
            } catch {
                let nsError = error as NSError
                AppLog.error(
                    "Database snapshot integrity check threw: kind=\(kindLabel), errorType=\(String(reflecting: type(of: error))), domain=\(nsError.domain), code=\(nsError.code), at \(#fileID):\(#line) \(#function)",
                    category: .backup
                )
                return .failure(.quickCheckFailed(result: "\(nsError.domain)_\(nsError.code)"))
            }

            // 3b. Read schema version tag directly from the verified snapshot.
            let schemaVersionTag: String
            do {
                let tag = try schemaVersionReader(localFile)
                guard DatabaseManager.shortVersionTag(for: tag) == tag else {
                    AppLog.error(
                        "Database snapshot schema version tag invalid: kind=\(kindLabel), tag=\(tag), at \(#fileID):\(#line) \(#function)",
                        category: .backup
                    )
                    return .failure(.snapshotCreationFailed(code: "SCHEMA_VERSION_UNREADABLE"))
                }
                schemaVersionTag = tag
            } catch {
                let nsError = error as NSError
                AppLog.error(
                    "Database snapshot schema version read failed: kind=\(kindLabel), errorType=\(String(reflecting: type(of: error))), domain=\(nsError.domain), code=\(nsError.code), at \(#fileID):\(#line) \(#function)",
                    category: .backup
                )
                return .failure(.snapshotCreationFailed(code: "SCHEMA_VERSION_UNREADABLE"))
            }

            // 4. Copy verified snapshot to a hidden temp file in the target folder, fsync, and atomically rename.
            let stagedURL = targetFolder.appendingPathComponent(".asskick-tmp-\(UUID().uuidString).sqlite")
            targetTempURL = stagedURL
            do {
                try fm.copyItem(at: localFile, to: stagedURL)
                if let handle = try? FileHandle(forWritingTo: stagedURL) {
                    try? handle.synchronize()
                    try? handle.close()
                }
            } catch {
                let nsError = error as NSError
                let isPermission = nsError.domain == NSCocoaErrorDomain
                    && (nsError.code == NSFileWriteNoPermissionError || nsError.code == NSFileWriteVolumeReadOnlyError)
                AppLog.error(
                    "Database backup staging failed: kind=\(kindLabel), errorType=\(String(reflecting: type(of: error))), domain=\(nsError.domain), code=\(nsError.code), at \(#fileID):\(#line) \(#function)",
                    category: .backup
                )
                if isPermission {
                    return .failure(.targetNotWritable(folderName: targetFolder.lastPathComponent))
                }
                return .failure(.atomicMoveFailed(code: "\(nsError.domain)_\(nsError.code)"))
            }

            let baseStem = Self.backupFileStem(
                for: backupDate,
                schemaVersionTag: schemaVersionTag,
                calendar: calendar,
                timeZone: timeZone
            )
            let finalURL: URL
            switch Self.atomicCommit(from: stagedURL, into: targetFolder, baseStem: baseStem, kind: kind, fileManager: fm) {
            case .success(let committedURL):
                finalURL = committedURL
                targetTempURL = nil
            case .failure(let error):
                return .failure(error)
            }

            // 5. Run GFS rotation only after a new automatic backup succeeded.
            var deletedCount = 0
            var deletionErrors = 0
            if kind == .automatic {
                do {
                    let contents = try fm.contentsOfDirectory(
                        at: targetFolder,
                        includingPropertiesForKeys: [.isRegularFileKey],
                        options: []
                    )
                    let regularFiles = contents.filter { url in
                        let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
                        return values?.isRegularFile ?? false
                    }
                    let plan = DatabaseBackupRotation.planRotation(
                        urls: regularFiles,
                        calendar: calendar,
                        timeZone: timeZone,
                        protectedURL: finalURL
                    )
                    for staleURL in plan.delete {
                        do {
                            try fm.removeItem(at: staleURL)
                            deletedCount += 1
                        } catch {
                            deletionErrors += 1
                            let nsError = error as NSError
                            AppLog.warning(
                                "Failed to remove rotated backup: file=\(staleURL.lastPathComponent), domain=\(nsError.domain), code=\(nsError.code)",
                                category: .backup
                            )
                        }
                    }
                } catch {
                    deletionErrors += 1
                    let nsError = error as NSError
                    AppLog.warning(
                        "Failed to list backup folder for GFS rotation: domain=\(nsError.domain), code=\(nsError.code)",
                        category: .backup
                    )
                }
            }

            return .success((finalURL: finalURL, deletedCount: deletedCount, deletionErrors: deletionErrors))
        }.value

        let duration = max(0, now().timeIntervalSince(startedAt))
        switch workerOutcome {
        case .success(let info):
            if kind == .automatic {
                lastAutoBackupAt = backupDate
                defaults.set(backupDate, forKey: DefaultsKey.lastAutoBackupAt)
            }
            lastErrorMessage = nil
            AppLog.info(
                "Database backup completed: kind=\(kindLabel), file=\(info.finalURL.lastPathComponent), rotatedDeleted=\(info.deletedCount), rotationErrors=\(info.deletionErrors), duration=\(String(format: "%.3f", duration))s",
                category: .backup
            )
            notifier.notifyBackupSuccess(
                title: "AssKick — Резервная копия создана",
                body: kind == .automatic
                    ? "Ежедневная копия базы успешно сохранена."
                    : "Ручная копия базы успешно сохранена.",
                identifier: UUID().uuidString
            )
            return .success(info.finalURL)
        case .failure(let error):
            handleBackupFailure(error, kind: kind)
            return .failure(error)
        }
    }

    private func handleBackupFailure(_ error: DatabaseBackupError, kind: DatabaseBackupKind) {
        let kindLabel = kind == .automatic ? "auto" : "manual"
        lastErrorMessage = error.shortEnglishStatus
        refreshFolderStatus()
        AppLog.error(
            "Database backup failed: kind=\(kindLabel), failureCode=\(error.failureCode), at \(#fileID):\(#line) \(#function)",
            category: .backup
        )
        notifier.notifyBackupError(
            title: "AssKick — Резервное копирование не выполнено",
            body: "\(error.shortEnglishStatus) (\(error.failureCode)). Check logs (category: backup).",
            deduplicationKey: "db-backup-\(error.failureCode)",
            bypassCooldown: kind == .manual
        )
    }

    nonisolated static func backupFileStem(
        for date: Date,
        schemaVersionTag: String,
        calendar baseCalendar: Calendar,
        timeZone: TimeZone
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = baseCalendar
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        return "asskick-\(formatter.string(from: date))-\(schemaVersionTag)"
    }

    nonisolated private static func atomicCommit(
        from stagedURL: URL,
        into targetFolder: URL,
        baseStem: String,
        kind: DatabaseBackupKind,
        fileManager: FileManager
    ) -> Result<URL, DatabaseBackupError> {
        let suffixTag = kind == .manual ? "-manual" : ""
        for attempt in 0..<50 {
            let collisionTag = attempt == 0 ? "" : "-\(attempt + 1)"
            let fileName = "\(baseStem)\(suffixTag)\(collisionTag).sqlite"
            let destinationURL = targetFolder.appendingPathComponent(fileName)

            let renameResult = stagedURL.path.withCString { src in
                destinationURL.path.withCString { dst in
                    renamex_np(src, dst, UInt32(RENAME_EXCL))
                }
            }
            if renameResult == 0 {
                return .success(destinationURL)
            }

            let err = errno
            if err == EEXIST {
                continue
            }
            if err == ENOTSUP || err == EINVAL {
                if !fileManager.fileExists(atPath: destinationURL.path) {
                    do {
                        try fileManager.moveItem(at: stagedURL, to: destinationURL)
                        return .success(destinationURL)
                    } catch {
                        let nsError = error as NSError
                        return .failure(.atomicMoveFailed(code: "\(nsError.domain)_\(nsError.code)"))
                    }
                }
                continue
            }
            if err == EACCES || err == EPERM || err == EROFS {
                return .failure(.targetNotWritable(folderName: targetFolder.lastPathComponent))
            }
            AppLog.error(
                "Atomic rename failed: errno=\(err), at \(#fileID):\(#line) \(#function)",
                category: .backup
            )
            return .failure(.atomicMoveFailed(code: "ERRNO_\(err)"))
        }
        return .failure(.atomicMoveFailed(code: "COLLISION_LIMIT"))
    }
}
