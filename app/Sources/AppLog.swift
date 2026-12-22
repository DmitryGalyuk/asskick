import Foundation
import OSLog

/// Logs public messages only; never pass passwords, tokens, cookies, or raw personal data.
public enum AppLog {
    public enum Category: String, CaseIterable {
        case app = "AppLog"
        case db = "db"
        case backup = "backup"
        case tasks = "tasks"
        case sync = "sync"
    }

    private static let subsystem = "com.galyuk.asskick.app"
    private static let loggers = Dictionary(
        uniqueKeysWithValues: Category.allCases.map {
            ($0, Logger(subsystem: subsystem, category: $0.rawValue))
        }
    )

    private static func logger(for category: Category) -> Logger {
        loggers[category]!
    }

    public static func debug(_ message: String, category: Category = .app) {
        logger(for: category).debug("\(message, privacy: .public)")
    }

    public static func info(_ message: String, category: Category = .app) {
        // Notice-level events are persisted and visible to `log show` by default.
        logger(for: category).notice("\(message, privacy: .public)")
    }

    public static func warning(_ message: String, category: Category = .app) {
        logger(for: category).warning("\(message, privacy: .public)")
    }

    public static func error(_ message: String, category: Category = .app) {
        logger(for: category).error("\(message, privacy: .public)")
    }
}

enum UncaughtExceptionLogger {
    private static var previousHandler: (@convention(c) (NSException) -> Void)?

    static func install() {
        previousHandler = NSGetUncaughtExceptionHandler()
        NSSetUncaughtExceptionHandler(uncaughtExceptionHandler)
    }

    static func handle(_ exception: NSException) {
        AppLog.error(
            "Uncaught Objective-C exception: \(exception.name.rawValue); reason: \(exception.reason ?? "No reason provided")"
        )
        for frame in exception.callStackSymbols.prefix(8) {
            AppLog.error("Uncaught exception stack: \(frame)")
        }
        previousHandler?(exception)
    }
}

// This handles Objective-C exceptions only; never call AppLog from a POSIX signal handler.
private func uncaughtExceptionHandler(_ exception: NSException) {
    UncaughtExceptionLogger.handle(exception)
}
