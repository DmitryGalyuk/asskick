import Foundation
import GRDB
import XCTest
@testable import AssKick

final class DatabaseBackupRotationTests: XCTestCase {
    private var isoCalendar: Calendar {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: "Europe/Warsaw")!
        return calendar
    }

    private var warsawTZ: TimeZone {
        TimeZone(identifier: "Europe/Warsaw")!
    }

    func testStrictFilenameParsingRejectsManualHiddenCollisionAndInvalidDates() {
        let validNames = [
            "asskick-2026-12-22_143005.sqlite",
            "asskick-2026-12-27_162300-v10.sqlite",
            "asskick-2026-12-27_162300-v9.sqlite"
        ]
        for name in validNames {
            XCTAssertNotNil(
                DatabaseBackupRotation.parseAutoBackupDate(
                    from: name,
                    calendar: isoCalendar,
                    timeZone: warsawTZ
                ),
                "Expected valid auto backup filename: \(name)"
            )
        }

        let invalidNames = [
            "asskick-2026-12-22_143005-manual.sqlite",
            "asskick-2026-12-27_162300-v10-manual.sqlite",
            "asskick-2026-12-27_162300-pre-release.sqlite",
            "asskick-2026-12-22_143005-2.sqlite",
            "asskick-2026-12-27_162300-v10-2.sqlite",
            "asskick-2026-12-27_162300-v10-manual-2.sqlite",
            ".asskick-2026-12-22_143005.sqlite",
            ".asskick-2026-12-27_162300-v10.sqlite",
            "asskick-2026-12-27_162300-v.sqlite",
            "asskick-2026-12-27_162300-v10_extra.sqlite",
            "asskick-2026-12-27_162300-10.sqlite",
            "asskick-2026-02-31_120000.sqlite",
            "asskick-2026-02-31_120000-v10.sqlite",
            "asskick-2026-12-22_250000.sqlite",
            "asskick-2026-12-22_250000-v10.sqlite",
            "random.sqlite"
        ]
        for name in invalidNames {
            XCTAssertNil(
                DatabaseBackupRotation.parseAutoBackupDate(
                    from: name,
                    calendar: isoCalendar,
                    timeZone: warsawTZ
                ),
                "Expected invalid auto backup filename to be rejected: \(name)"
            )
        }
    }

    func testGFSKeepsSevenDaysFiveWeeksPreferringSundayAndFiveMonthsPreferringFirst() {
        let dir = URL(fileURLWithPath: "/tmp/gfs-test", isDirectory: true)
        func url(_ name: String) -> URL { dir.appendingPathComponent(name) }

        // Build deterministic timestamps across 2026 (including Dec 2026).
        // Sunday dates in Nov/Dec 2026: 2026-11-29, 2026-12-06, 2026-12-13, 2026-12-20, 2026-12-27.
        // Daily window (7 latest days): Dec 28, 27, 26, 25, 24, 23, 22.
        let names = [
            // Multiple backups on Dec 28 (only newest kept for daily)
            "asskick-2026-12-28_090000.sqlite",
            "asskick-2026-12-28_180000.sqlite",
            // Daily days 2..7
            "asskick-2026-12-27_100000.sqlite", // Sunday of W52 (older)
            "asskick-2026-12-27_190000.sqlite", // Sunday of W52 (newer)
            "asskick-2026-12-26_120000.sqlite",
            "asskick-2026-12-25_120000.sqlite",
            "asskick-2026-12-24_120000.sqlite",
            "asskick-2026-12-23_120000.sqlite",
            "asskick-2026-12-22_120000.sqlite",
            // Day 8 (outside daily window, same week W52 -> dropped)
            "asskick-2026-12-21_120000.sqlite",
            // Week W51 (has Sunday Dec 20 - two snapshots, plus Saturday Dec 19)
            "asskick-2026-12-20_080000.sqlite", // older Sunday -> dropped
            "asskick-2026-12-20_200000.sqlite", // newest Sunday -> KEPT
            "asskick-2026-12-19_120000.sqlite", // non-Sunday -> dropped
            // Week W50 (has Sunday Dec 13 -> KEPT, Friday Dec 11 -> dropped)
            "asskick-2026-12-13_150000.sqlite",
            "asskick-2026-12-11_150000.sqlite",
            // Week W49 (NO Sunday, newest is Saturday Dec 5 -> KEPT, Wednesday Dec 2 -> dropped)
            "asskick-2026-12-05_120000.sqlite",
            "asskick-2026-12-02_120000.sqlite",
            // Month 2026-12 has 1st-of-month snapshots (keep newest: 16:00)
            "asskick-2026-12-01_070000.sqlite",
            "asskick-2026-12-01_160000.sqlite",
            // Week W48 (has Sunday Nov 29 -> NOT in top 5 weeks because W53/W52/W51/W50/W49? Wait: Dec 28 is 2026-W53!)
            "asskick-2026-11-29_140000.sqlite",
            // Month 2026-11 (has 1st-of-month -> KEPT, Nov 15 -> dropped)
            "asskick-2026-11-15_120000.sqlite",
            "asskick-2026-11-01_120000.sqlite",
            // Month 2026-10 (NO 1st-of-month -> keep newest Oct 20, drop Oct 10)
            "asskick-2026-10-20_120000.sqlite",
            "asskick-2026-10-10_120000.sqlite",
            // Month 2026-09 (1st-of-month -> KEPT)
            "asskick-2026-09-01_120000.sqlite",
            // Month 2026-08 (1st-of-month -> KEPT)
            "asskick-2026-08-01_120000.sqlite",
            // Month 2026-07 (6th month -> DROPPED)
            "asskick-2026-07-01_120000.sqlite",
            // Protected manual, hidden, collision, foreign files (must NEVER be deleted)
            "asskick-2026-07-01_120000-manual.sqlite",
            "asskick-2026-07-01_120000-2.sqlite",
            ".asskick-tmp-1234.sqlite",
            "notes.txt",
            "asskick-2026-02-31_120000.sqlite"
        ]

        let plan = DatabaseBackupRotation.planRotation(
            urls: names.map(url),
            calendar: isoCalendar,
            timeZone: warsawTZ,
            protectedURL: url("asskick-2026-12-28_180000.sqlite")
        )

        let keptNames = Set(plan.keep.map(\.lastPathComponent))
        let deletedNames = Set(plan.delete.map(\.lastPathComponent))

        // Daily 7 latest: Dec 28 (18:00), 27 (19:00), 26, 25, 24, 23, 22
        let expectedKept: Set<String> = [
            "asskick-2026-12-28_180000.sqlite",
            "asskick-2026-12-27_190000.sqlite",
            "asskick-2026-12-26_120000.sqlite",
            "asskick-2026-12-25_120000.sqlite",
            "asskick-2026-12-24_120000.sqlite",
            "asskick-2026-12-23_120000.sqlite",
            "asskick-2026-12-22_120000.sqlite",
            // Weekly (ISO weeks present: W53=Dec 28, W52=Dec 27, W51=Dec 20, W50=Dec 13, W49=Dec 5)
            "asskick-2026-12-20_200000.sqlite",
            "asskick-2026-12-13_150000.sqlite",
            "asskick-2026-12-05_120000.sqlite",
            // Monthly (5 latest: Dec, Nov, Oct, Sep, Aug)
            "asskick-2026-12-01_160000.sqlite",
            "asskick-2026-11-01_120000.sqlite",
            "asskick-2026-10-20_120000.sqlite",
            "asskick-2026-09-01_120000.sqlite",
            "asskick-2026-08-01_120000.sqlite"
        ]

        XCTAssertEqual(keptNames, expectedKept)

        let expectedDeleted: Set<String> = [
            "asskick-2026-12-28_090000.sqlite",
            "asskick-2026-12-27_100000.sqlite",
            "asskick-2026-12-21_120000.sqlite",
            "asskick-2026-12-20_080000.sqlite",
            "asskick-2026-12-19_120000.sqlite",
            "asskick-2026-12-11_150000.sqlite",
            "asskick-2026-12-02_120000.sqlite",
            "asskick-2026-12-01_070000.sqlite",
            "asskick-2026-11-29_140000.sqlite",
            "asskick-2026-11-15_120000.sqlite",
            "asskick-2026-10-10_120000.sqlite",
            "asskick-2026-07-01_120000.sqlite"
        ]

        XCTAssertEqual(deletedNames, expectedDeleted)

        // Manual, hidden, collision, foreign, and invalid files must never appear in delete list.
        XCTAssertFalse(deletedNames.contains("asskick-2026-07-01_120000-manual.sqlite"))
        XCTAssertFalse(deletedNames.contains("asskick-2026-07-01_120000-2.sqlite"))
        XCTAssertFalse(deletedNames.contains(".asskick-tmp-1234.sqlite"))
        XCTAssertFalse(deletedNames.contains("notes.txt"))
        XCTAssertFalse(deletedNames.contains("asskick-2026-02-31_120000.sqlite"))
    }

    func testGFSYearBoundaryDecemberToJanuary() {
        let dir = URL(fileURLWithPath: "/tmp/gfs-year", isDirectory: true)
        func url(_ name: String) -> URL { dir.appendingPathComponent(name) }

        let names = [
            "asskick-2027-01-03_120000.sqlite", // Sunday, 2026-W53
            "asskick-2027-01-02_120000.sqlite",
            "asskick-2027-01-01_120000.sqlite", // 1st of Jan 2027, 2026-W53
            "asskick-2026-12-31_120000.sqlite", // 2026-W53
            "asskick-2026-12-27_120000.sqlite", // Sunday, 2026-W52
            "asskick-2026-12-20_120000.sqlite", // Sunday, 2026-W51
            "asskick-2026-12-13_120000.sqlite", // Sunday, 2026-W50
            "asskick-2026-12-06_120000.sqlite", // Sunday, 2026-W49
            "asskick-2026-12-01_120000.sqlite", // 1st of Dec 2026
            "asskick-2026-11-29_120000.sqlite", // Sunday, 2026-W48 (6th week -> dropped)
            "asskick-2026-11-01_120000.sqlite", // month 3
            "asskick-2026-10-01_120000.sqlite", // month 4
            "asskick-2026-09-01_120000.sqlite", // month 5
            "asskick-2026-08-01_120000.sqlite"  // month 6 -> dropped
        ]

        let plan = DatabaseBackupRotation.planRotation(
            urls: names.map(url),
            calendar: isoCalendar,
            timeZone: warsawTZ,
            protectedURL: url("asskick-2027-01-03_120000.sqlite")
        )

        let deletedNames = Set(plan.delete.map(\.lastPathComponent))
        XCTAssertEqual(deletedNames, ["asskick-2026-11-29_120000.sqlite", "asskick-2026-08-01_120000.sqlite"])
        XCTAssertTrue(plan.keep.contains(url("asskick-2027-01-01_120000.sqlite")))
        XCTAssertTrue(plan.keep.contains(url("asskick-2026-12-31_120000.sqlite")))
        XCTAssertTrue(plan.keep.contains(url("asskick-2026-12-01_120000.sqlite")))
        XCTAssertTrue(plan.keep.contains(url("asskick-2026-09-01_120000.sqlite")))
    }

    func testGFSProtectedURLIsNeverDeletedEvenWithZeroRetention() {
        let dir = URL(fileURLWithPath: "/tmp/gfs-protect", isDirectory: true)
        let current = dir.appendingPathComponent("asskick-2026-12-22_120000.sqlite")
        let older = dir.appendingPathComponent("asskick-2026-12-21_120000.sqlite")

        let plan = DatabaseBackupRotation.planRotation(
            urls: [current, older],
            calendar: isoCalendar,
            timeZone: warsawTZ,
            protectedURL: current,
            dailyCount: 0,
            weeklyCount: 0,
            monthlyCount: 0
        )

        XCTAssertTrue(plan.keep.contains(current))
        XCTAssertEqual(plan.delete, [older])
    }

    func testGFSRotationMixesLegacyAndVersionedBackupsAndPreservesPreRelease() {
        let dir = URL(fileURLWithPath: "/tmp/gfs-mixed", isDirectory: true)
        func url(_ name: String) -> URL { dir.appendingPathComponent(name) }

        let day1Legacy = url("asskick-2026-12-20_100000.sqlite")
        let day2V9 = url("asskick-2026-12-21_100000-v9.sqlite")
        let day2V10Newer = url("asskick-2026-12-21_180000-v10.sqlite")
        let day3V10 = url("asskick-2026-12-22_120000-v10.sqlite")
        let preRelease = url("asskick-2026-12-20_090000-pre-release.sqlite")
        let manual = url("asskick-2026-12-20_091500-v9-manual.sqlite")

        let plan = DatabaseBackupRotation.planRotation(
            urls: [day1Legacy, day2V9, day2V10Newer, day3V10, preRelease, manual],
            calendar: isoCalendar,
            timeZone: warsawTZ,
            protectedURL: day3V10,
            dailyCount: 2,
            weeklyCount: 0,
            monthlyCount: 0
        )

        XCTAssertEqual(plan.keep, Set([day2V10Newer, day3V10]))
        XCTAssertEqual(plan.delete, [day1Legacy, day2V9])
        XCTAssertFalse(plan.delete.contains(preRelease))
        XCTAssertFalse(plan.delete.contains(manual))
    }
}

@MainActor
final class DatabaseBackupServiceTests: XCTestCase {
    private var rootTempDir: URL!
    private var backupDir: URL!
    private var localTempDir: URL!
    private var dbURL: URL!
    private var dbManager: DatabaseManager!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        // Include a single quote in a subdirectory name to verify SQLite path escaping.
        rootTempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("asskick-backup-tests-\(UUID().uuidString)", isDirectory: true)
        backupDir = rootTempDir.appendingPathComponent("backups", isDirectory: true)
        localTempDir = rootTempDir.appendingPathComponent("tmp'dir", isDirectory: true)
        dbURL = rootTempDir.appendingPathComponent("asskick.db")
        try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localTempDir, withIntermediateDirectories: true)
        dbManager = try DatabaseManager(url: dbURL)

        suiteName = "DatabaseBackupServiceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDownWithError() throws {
        dbManager = nil
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: rootTempDir)
        try super.tearDownWithError()
    }

    func testVacuumIntoCreatesSelfContainedVerifiedSnapshotFromWALDatabase() async throws {
        // Write fresh data into the WAL-mode database without manual checkpointing.
        try dbManager.saveContact(Contact(fullName: "Backup Test Contact"))
        let notifier = RecordingBackupNotifier()
        let fixedDate = date("2026-12-22T12:00:00Z")
        let service = makeService(notifier: notifier, now: fixedDate)

        let result = await service.performBackup(kind: .automatic, at: fixedDate)
        let snapshotURL = try result.get()

        let expectedTag = try XCTUnwrap(DatabaseManager.shortVersionTag(for: DatabaseManager.expectedSchemaVersion))
        XCTAssertTrue(snapshotURL.lastPathComponent.hasPrefix("asskick-2026-12-22_"))
        XCTAssertTrue(snapshotURL.lastPathComponent.hasSuffix("-\(expectedTag).sqlite"))
        XCTAssertFalse(snapshotURL.lastPathComponent.contains("-manual"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: snapshotURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotURL.path + "-wal"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshotURL.path + "-shm"))

        // Verify no leftover temp files in local or target directories.
        let tempContents = try FileManager.default.contentsOfDirectory(atPath: localTempDir.path)
        XCTAssertTrue(tempContents.isEmpty)
        let backupContents = try FileManager.default.contentsOfDirectory(atPath: backupDir.path)
        XCTAssertEqual(backupContents, [snapshotURL.lastPathComponent])

        // Open the standalone snapshot read-only and confirm data + quick_check.
        var config = Configuration()
        config.readonly = true
        let snapshotQueue = try DatabaseQueue(path: snapshotURL.path, configuration: config)
        let (checkRows, contactCount) = try await snapshotQueue.read { db in
            (
                try String.fetchAll(db, sql: "PRAGMA quick_check"),
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM contacts WHERE full_name = 'Backup Test Contact'") ?? 0
            )
        }
        XCTAssertEqual(checkRows, ["ok"])
        XCTAssertEqual(contactCount, 1)
        XCTAssertEqual(service.lastAutoBackupAt, fixedDate)
        XCTAssertEqual(notifier.successCount, 1)
        XCTAssertEqual(notifier.errorCount, 0)
    }

    func testManualBackupDoesNotRotateOrUpdateLastAutoBackupDate() async throws {
        let oldAuto = backupDir.appendingPathComponent("asskick-2020-01-01_100000.sqlite")
        try Data("existing".utf8).write(to: oldAuto)
        let notifier = RecordingBackupNotifier()
        let fixedDate = date("2026-12-22T12:00:00Z")
        let service = makeService(notifier: notifier, now: fixedDate)

        let result1 = await service.performManualBackup()
        let url1 = try result1.get()
        // Trigger same-second collision; second manual backup must not overwrite the first.
        let result2 = await service.performManualBackup()
        let url2 = try result2.get()

        let expectedTag = try XCTUnwrap(DatabaseManager.shortVersionTag(for: DatabaseManager.expectedSchemaVersion))
        XCTAssertTrue(url1.lastPathComponent.hasSuffix("-\(expectedTag)-manual.sqlite"))
        XCTAssertTrue(url2.lastPathComponent.hasSuffix("-\(expectedTag)-manual-2.sqlite"))
        XCTAssertNotEqual(url1, url2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: oldAuto.path))
        XCTAssertNil(service.lastAutoBackupAt)
        XCTAssertEqual(notifier.successCount, 2)
    }

    func testQuickCheckFailureLeavesNoTempFilesAndPreservesExistingBackups() async throws {
        let existing = backupDir.appendingPathComponent("asskick-2026-12-20_100000.sqlite")
        try Data("keep-me".utf8).write(to: existing)
        let notifier = RecordingBackupNotifier()
        let fixedDate = date("2026-12-22T12:00:00Z")
        let service = makeService(
            notifier: notifier,
            now: fixedDate,
            integrityChecker: { _ in "row 1 missing from index" }
        )

        let result = await service.performBackup(kind: .automatic, at: fixedDate)
        if case .failure(let error) = result {
            XCTAssertEqual(error.failureCode, "QUICK_CHECK_FAILED")
        } else {
            return XCTFail("Expected quick_check failure")
        }

        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: localTempDir.path).isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backupDir.path), [existing.lastPathComponent])
        XCTAssertNil(service.lastAutoBackupAt)
        XCTAssertEqual(notifier.errorCount, 1)
        XCTAssertEqual(notifier.successCount, 0)
    }

    func testUnavailableCustomFolderDoesNotFallBackToDefault() async throws {
        let missingCustom = rootTempDir.appendingPathComponent("does-not-exist", isDirectory: true)
        defaults.set(missingCustom.path, forKey: DatabaseBackupService.DefaultsKey.folderPath)
        let notifier = RecordingBackupNotifier()
        let service = makeService(notifier: notifier, now: date("2026-12-22T12:00:00Z"))

        let result = await service.performBackup(kind: .automatic)
        if case .failure(let error) = result {
            XCTAssertEqual(error.failureCode, "FOLDER_UNAVAILABLE")
        } else {
            return XCTFail("Expected unavailable folder failure")
        }

        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: backupDir.path).isEmpty)
        XCTAssertFalse(service.currentFolderIsAvailable)
        XCTAssertEqual(notifier.errorCount, 1)
    }

    func testAutoBackupIsNoOpWhenAlreadySucceededSameLocalDay() async throws {
        let fixedDate = date("2026-12-22T09:00:00Z")
        let service = makeService(notifier: RecordingBackupNotifier(), now: fixedDate)

        let first = await service.performAutoBackupIfDue()
        XCTAssertEqual(first, .succeeded)
        let countAfterFirst = try FileManager.default.contentsOfDirectory(atPath: backupDir.path).count
        XCTAssertEqual(countAfterFirst, 1)

        let second = await service.performAutoBackupIfDue()
        XCTAssertEqual(second, .succeeded)
        let countAfterSecond = try FileManager.default.contentsOfDirectory(atPath: backupDir.path).count
        XCTAssertEqual(countAfterSecond, 1)
    }

    func testSnapshotWriterFailureLeavesNoTempFilesAndPreservesExistingBackups() async throws {
        let existing = backupDir.appendingPathComponent("asskick-2026-12-20_100000.sqlite")
        try Data("keep-me".utf8).write(to: existing)
        let notifier = RecordingBackupNotifier()
        let fixedDate = date("2026-12-22T12:00:00Z")
        let service = DatabaseBackupService(
            databaseManager: dbManager,
            notifier: notifier,
            defaults: defaults,
            now: { fixedDate },
            calendar: Calendar(identifier: .iso8601),
            timeZone: TimeZone(identifier: "Europe/Warsaw")!,
            defaultBackupFolderURL: backupDir,
            temporaryDirectoryURL: localTempDir,
            snapshotWriter: { _, tempURL in
                try Data("partial".utf8).write(to: tempURL)
                throw NSError(domain: "TestSnapshotError", code: 42)
            }
        )

        let result = await service.performBackup(kind: .automatic, at: fixedDate)
        if case .failure(let error) = result {
            XCTAssertTrue(error.failureCode.hasPrefix("SNAPSHOT_"))
        } else {
            return XCTFail("Expected snapshot writer failure")
        }

        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: localTempDir.path).isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backupDir.path), [existing.lastPathComponent])
        XCTAssertNil(service.lastAutoBackupAt)
        XCTAssertEqual(notifier.errorCount, 1)
    }

    func testBookmarkPersistsAndResolvesCustomFolder() throws {
        let customDir = rootTempDir.appendingPathComponent("custom-backups", isDirectory: true)
        try FileManager.default.createDirectory(at: customDir, withIntermediateDirectories: true)
        let service = makeService(notifier: RecordingBackupNotifier(), now: date("2026-12-22T12:00:00Z"))

        service.setCustomBackupFolder(customDir)

        XCTAssertNotNil(defaults.data(forKey: DatabaseBackupService.DefaultsKey.folderBookmark))
        XCTAssertEqual(defaults.string(forKey: DatabaseBackupService.DefaultsKey.folderPath), customDir.path)

        let resolved = try service.resolveTargetFolder(createDefaultIfNeeded: false).get()
        XCTAssertTrue(resolved.isCustom)
        XCTAssertEqual(resolved.url.standardizedFileURL.path, customDir.standardizedFileURL.path)
    }

    private func makeService(
        notifier: any BackupNotifier,
        now: Date,
        integrityChecker: @escaping DatabaseBackupService.IntegrityChecker = DatabaseBackupService.defaultIntegrityChecker
    ) -> DatabaseBackupService {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: "Europe/Warsaw")!
        return DatabaseBackupService(
            databaseManager: dbManager,
            notifier: notifier,
            defaults: defaults,
            now: { now },
            calendar: calendar,
            timeZone: TimeZone(identifier: "Europe/Warsaw")!,
            defaultBackupFolderURL: backupDir,
            temporaryDirectoryURL: localTempDir,
            integrityChecker: integrityChecker
        )
    }

    private func date(_ isoString: String) -> Date {
        ISO8601DateFormatter().date(from: isoString)!
    }
}

@MainActor
final class BackgroundTaskManagerTests: XCTestCase {
    func testBackupExecutesStrictlyBeforeOrdersSyncWithoutOverlap() async {
        let manager = BackgroundTaskManager()
        var events: [String] = []
        var activeCount = 0
        var maxConcurrent = 0

        manager.enqueue(
            BackgroundTaskRequest(
                id: BackgroundTaskManager.TaskID.coralOrdersSync,
                priority: .normal,
                requiresSuccessOf: BackgroundTaskManager.TaskID.databaseAutoBackup
            ) {
                activeCount += 1
                maxConcurrent = max(maxConcurrent, activeCount)
                events.append("sync-start")
                try? await Task.sleep(for: .milliseconds(20))
                events.append("sync-end")
                activeCount -= 1
                return .succeeded
            }
        )
        manager.enqueue(
            BackgroundTaskRequest(
                id: BackgroundTaskManager.TaskID.databaseAutoBackup,
                priority: .high
            ) {
                activeCount += 1
                maxConcurrent = max(maxConcurrent, activeCount)
                events.append("backup-start")
                try? await Task.sleep(for: .milliseconds(20))
                events.append("backup-end")
                activeCount -= 1
                return .succeeded
            }
        )

        let outcomes = await manager.runPending()
        XCTAssertEqual(events, ["backup-start", "backup-end", "sync-start", "sync-end"])
        XCTAssertEqual(maxConcurrent, 1)
        XCTAssertEqual(outcomes[BackgroundTaskManager.TaskID.databaseAutoBackup], .succeeded)
        XCTAssertEqual(outcomes[BackgroundTaskManager.TaskID.coralOrdersSync], .succeeded)
    }

    func testOrdersSyncIsSkippedWhenAutoBackupFails() async {
        let manager = BackgroundTaskManager()
        var syncRan = false

        manager.enqueue(
            BackgroundTaskRequest(
                id: BackgroundTaskManager.TaskID.coralOrdersSync,
                priority: .normal,
                requiresSuccessOf: BackgroundTaskManager.TaskID.databaseAutoBackup
            ) {
                syncRan = true
                return .succeeded
            }
        )
        manager.enqueue(
            BackgroundTaskRequest(
                id: BackgroundTaskManager.TaskID.databaseAutoBackup,
                priority: .high
            ) {
                return .failed("FOLDER_UNAVAILABLE")
            }
        )

        let outcomes = await manager.runPending()
        XCTAssertFalse(syncRan)
        XCTAssertEqual(outcomes[BackgroundTaskManager.TaskID.databaseAutoBackup], .failed("FOLDER_UNAVAILABLE"))
        XCTAssertEqual(outcomes[BackgroundTaskManager.TaskID.coralOrdersSync], .skipped)
    }
}

private final class RecordingBackupNotifier: BackupNotifier {
    private(set) var successCount = 0
    private(set) var errorCount = 0

    func notify(title: String, body: String, deduplicationKey: String) {}
    func notifyBackupSuccess(title: String, body: String, identifier: String) {
        successCount += 1
    }
    func notifyBackupError(title: String, body: String, deduplicationKey: String, bypassCooldown: Bool) {
        errorCount += 1
    }
}
