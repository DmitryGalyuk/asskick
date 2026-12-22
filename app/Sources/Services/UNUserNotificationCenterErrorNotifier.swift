import Foundation
import UserNotifications

final class UNUserNotificationCenterErrorNotifier: NSObject, BackupNotifier, UNUserNotificationCenterDelegate {
    private static let authorizationRequestedKey = "coral.notifications.authorizationRequested"
    private let center: UNUserNotificationCenter
    private let lock = NSLock()
    private var lastNotificationAtByKey: [String: Date] = [:]
    private var authorizationRequestInProgress = false
    private let now: () -> Date
    private let cooldown: TimeInterval
    private let successAutoDismissDelay: TimeInterval

    init(
        center: UNUserNotificationCenter = .current(),
        now: @escaping () -> Date = Date.init,
        cooldown: TimeInterval = 20 * 60,
        successAutoDismissDelay: TimeInterval = 6
    ) {
        self.center = center
        self.now = now
        self.cooldown = cooldown
        self.successAutoDismissDelay = successAutoDismissDelay
        super.init()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.center.delegate = self
            self.requestAuthorizationIfNeeded()
        }
    }

    func notify(title: String, body: String, deduplicationKey: String) {
        postNotification(
            identifier: "coral-sync-\(deduplicationKey)",
            title: title,
            body: body,
            deduplicationKey: deduplicationKey,
            bypassCooldown: false,
            sound: .default,
            interruptionLevel: .active,
            autoDismissAfter: nil,
            category: .sync
        )
    }

    func notifyBackupSuccess(title: String, body: String, identifier: String) {
        postNotification(
            identifier: "backup-success-\(identifier)",
            title: title,
            body: body,
            deduplicationKey: "backup-success-\(identifier)",
            bypassCooldown: true,
            sound: nil,
            interruptionLevel: .active,
            autoDismissAfter: successAutoDismissDelay,
            category: .backup
        )
    }

    func notifyBackupError(title: String, body: String, deduplicationKey: String, bypassCooldown: Bool) {
        // Error notifications are not auto-removed and use .timeSensitive so they persist until dismissed.
        postNotification(
            identifier: "backup-error-\(deduplicationKey)",
            title: title,
            body: body,
            deduplicationKey: "backup-error-\(deduplicationKey)",
            bypassCooldown: bypassCooldown,
            sound: .default,
            interruptionLevel: .timeSensitive,
            autoDismissAfter: nil,
            category: .backup
        )
    }

    private func postNotification(
        identifier: String,
        title: String,
        body: String,
        deduplicationKey: String,
        bypassCooldown: Bool,
        sound: UNNotificationSound?,
        interruptionLevel: UNNotificationInterruptionLevel,
        autoDismissAfter: TimeInterval?,
        category: AppLog.Category
    ) {
        if !bypassCooldown {
            lock.lock()
            let currentDate = now()
            let shouldPost = lastNotificationAtByKey[deduplicationKey]
                .map { currentDate.timeIntervalSince($0) >= cooldown } ?? true
            if shouldPost {
                lastNotificationAtByKey[deduplicationKey] = currentDate
            }
            lock.unlock()
            guard shouldPost else { return }
        }

        center.getNotificationSettings { [weak self] settings in
            guard let self else { return }
            guard settings.authorizationStatus == .authorized
                    || settings.authorizationStatus == .provisional else {
                AppLog.info(
                    "Notification unavailable: authorizationStatus=\(settings.authorizationStatus.rawValue)",
                    category: category
                )
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = sound
            content.interruptionLevel = interruptionLevel
            let request = UNNotificationRequest(
                identifier: identifier,
                content: content,
                trigger: nil
            )
            self.center.add(request) { [weak self] error in
                if let error {
                    let nsError = error as NSError
                    AppLog.error(
                        "Notification failed: errorType=\(String(reflecting: type(of: error))), domain=\(nsError.domain), code=\(nsError.code), at \(#fileID):\(#line) \(#function)",
                        category: category
                    )
                    return
                }
                if let autoDismissAfter, let self {
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + autoDismissAfter) { [weak self] in
                        self?.center.removeDeliveredNotifications(withIdentifiers: [identifier])
                    }
                }
            }
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    private func requestAuthorizationIfNeeded() {
        center.getNotificationSettings { [weak self] settings in
            guard let self else { return }
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                return
            case .denied:
                AppLog.info("Coral sync notifications are disabled by the user", category: .sync)
            case .notDetermined:
                self.lock.lock()
                let alreadyRequested = UserDefaults.standard.bool(forKey: Self.authorizationRequestedKey)
                guard !alreadyRequested, !self.authorizationRequestInProgress else {
                    self.lock.unlock()
                    return
                }
                self.authorizationRequestInProgress = true
                UserDefaults.standard.set(true, forKey: Self.authorizationRequestedKey)
                self.lock.unlock()
                self.center.requestAuthorization(options: [.alert, .sound]) { granted, error in
                    self.lock.lock()
                    self.authorizationRequestInProgress = false
                    self.lock.unlock()
                    if let error {
                        let nsError = error as NSError
                        AppLog.error(
                            "Coral notification authorization failed: errorType=\(String(reflecting: type(of: error))), domain=\(nsError.domain), code=\(nsError.code), at \(#fileID):\( #line) \(#function)",
                            category: .sync
                        )
                    } else if !granted {
                        AppLog.info("Coral sync notification authorization was not granted", category: .sync)
                    }
                }
            @unknown default:
                AppLog.warning("Coral sync notification authorization has an unknown status", category: .sync)
            }
        }
    }
}

enum ErrorNotifierFactory {
    static func make() -> any BackupNotifier {
        let bundle = Bundle.main
        let isUnitTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        guard !isUnitTest,
              bundle.bundleURL.pathExtension == "app",
              bundle.bundleIdentifier == "com.galyuk.asskick.app" else {
            return NoopErrorNotifier()
        }
        return UNUserNotificationCenterErrorNotifier()
    }
}
