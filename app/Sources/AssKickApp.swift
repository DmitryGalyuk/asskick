import AppKit
import SwiftUI

@main
struct AssKickApp: App {
    @State private var store: CRMStore
    @State private var coralSyncService: CoralOrdersSyncService
    @State private var backupService: DatabaseBackupService
    private let taskManager: BackgroundTaskManager
    private let isDevMode: Bool
    private let disableBackgroundTasks: Bool

    init() {
        UncaughtExceptionLogger.install()
        let isUnitTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

        let databaseManager: DatabaseManager
        if isUnitTest {
            do {
                databaseManager = try DatabaseManager.inMemory()
            } catch {
                AppLog.error("Failed to initialize in-memory database for unit test host: errorType=\(String(reflecting: type(of: error))), at \(#fileID):\(#line) \(#function)", category: .db)
                fatalError("Failed to initialize in-memory test database: \(error)")
            }
        } else {
            do {
                let dbURL = try DatabaseManager.resolveDatabaseURL()
                databaseManager = try DatabaseManager(url: dbURL)
                if databaseManager.isCustomDatabase {
                    AppLog.info("Launching in custom/dev database mode: file=\(dbURL.lastPathComponent)", category: .db)
                }
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .critical
                if case DatabaseError.schemaVersionMismatch = error {
                    alert.messageText = "База данных требует обновления"
                } else {
                    alert.messageText = "Не удалось открыть базу данных"
                }
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "Выйти")
                alert.runModal()
                exit(1)
            }
        }

        let store = CRMStore(databaseManager: databaseManager)
        let notifier = ErrorNotifierFactory.make()
        let coralSyncService = CoralOrdersSyncService(
            databaseManager: store.databaseManager,
            errorNotifier: notifier
        )
        let backupService = DatabaseBackupService(
            databaseManager: store.databaseManager,
            notifier: notifier
        )
        _store = State(initialValue: store)
        _coralSyncService = State(initialValue: coralSyncService)
        _backupService = State(initialValue: backupService)
        self.taskManager = BackgroundTaskManager()
        self.isDevMode = databaseManager.isCustomDatabase
        self.disableBackgroundTasks = databaseManager.isCustomDatabase || isUnitTest
    }

    var body: some Scene {
        WindowGroup {
            MainSplitView(
                store: store,
                coralSyncService: coralSyncService,
                backupService: backupService,
                taskManager: taskManager,
                isDevMode: isDevMode,
                disableBackgroundTasks: disableBackgroundTasks
            )
            .frame(minWidth: 1020, minHeight: 660)
        }
        .commands {
            CommandMenu("Navigate") {
                Button("Find Contact…") {
                    store.isGlobalSearchPresented = true
                }

                Button("Back") {
                    store.goBack()
                }
                .disabled(!store.canGoBack)

                Button("Forward") {
                    store.goForward()
                }
                .disabled(!store.canGoForward)
            }
            CommandMenu("Database") {
                if isDevMode {
                    Button("Mode: DEV (background tasks disabled)") {}
                        .disabled(true)
                }
                Button(backupService.menuFolderStatusText) {}
                    .disabled(true)
                Button(backupService.menuLastBackupStatusText) {}
                    .disabled(true)
                if let errorText = backupService.menuLastErrorStatusText {
                    Button(errorText) {}
                        .disabled(true)
                }

                Divider()

                Button("Back Up Now") {
                    Task {
                        _ = await backupService.performManualBackup(showErrorAlert: true)
                    }
                }
                .disabled(isDevMode || backupService.isBackingUp)

                Button("Choose Backup Folder…") {
                    backupService.chooseBackupFolder()
                }
                .disabled(isDevMode)

                Button("Reveal Backups in Finder") {
                    backupService.revealBackupsInFinder()
                }

                Divider()

                Button("Rebuild Search Index") {
                    store.rebuildFullSearchIndex()
                }
            }
            CommandGroup(after: .newItem) {
                Button("Загрузить демо-данные") {
                    store.loadDemoData()
                }
            }
        }
    }
}
