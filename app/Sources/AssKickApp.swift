import SwiftUI

@main
struct AssKickApp: App {
    @State private var store: CRMStore
    @State private var coralSyncService: CoralOrdersSyncService
    @State private var backupService: DatabaseBackupService
    private let taskManager: BackgroundTaskManager

    init() {
        UncaughtExceptionLogger.install()
        let store = CRMStore()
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
    }

    var body: some Scene {
        WindowGroup {
            MainSplitView(
                store: store,
                coralSyncService: coralSyncService,
                backupService: backupService,
                taskManager: taskManager
            )
            .frame(minWidth: 1020, minHeight: 660)
        }
        .commands {
            CommandMenu("Database") {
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
                .disabled(backupService.isBackingUp)

                Button("Choose Backup Folder…") {
                    backupService.chooseBackupFolder()
                }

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
