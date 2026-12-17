import SwiftUI

@main
struct AssKickApp: App {
    @State private var store = CRMStore()

    init() {
        UncaughtExceptionLogger.install()
    }

    var body: some Scene {
        WindowGroup {
            MainSplitView(store: store)
                .frame(minWidth: 1020, minHeight: 660)
        }
        .commands {
            CommandMenu("База данных") {
                Button("Перестроить поисковый индекс") {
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
