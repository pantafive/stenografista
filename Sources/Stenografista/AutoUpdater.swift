import AppKit
import Sparkle
import UserNotifications

public final class AutoUpdater: NSObject, SPUUpdaterDelegate, UNUserNotificationCenterDelegate {
    private var _updaterController: SPUStandardUpdaterController?
    private var updaterController: SPUStandardUpdaterController {
        if let existing = _updaterController { return existing }
        let controller = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: self,
            userDriverDelegate: nil
        )
        _updaterController = controller
        return controller
    }

    private static let notifiedVersionKey = "SULastNotifiedVersion"
    private static let notificationCategory = "UPDATE_AVAILABLE"

    public var isIdle: () -> Bool = { true }

    public var onUpdateFound: ((String) -> Void)?

    private var knownWindowClasses: Set<String> = []
    private var appDeactivationObserver: Any?

    override public init() {
        super.init()
        setupNotifications()
        setupSparkleWindowHandler()
    }

    deinit {
        if let observer = appDeactivationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func startUpdater() {
        do {
            try updaterController.updater.start()
            Log.info("Sparkle updater started (feed: \(updaterController.updater.feedURL?.absoluteString ?? "nil"))", tag: "AutoUpdater")
        } catch {
            Log.info("Sparkle updater failed to start: \(error.localizedDescription)", tag: "AutoUpdater")
        }
    }

    public var checkForUpdatesTarget: AnyObject { updaterController }

    public var checkForUpdatesAction: Selector { #selector(SPUStandardUpdaterController.checkForUpdates(_:)) }

    public var canCheck: Bool { updaterController.updater.canCheckForUpdates }

    public var isUpdating: Bool { updaterController.updater.sessionInProgress }

    public var automaticallyChecksForUpdates: Bool {
        get { updaterController.updater.automaticallyChecksForUpdates }
        set { updaterController.updater.automaticallyChecksForUpdates = newValue }
    }

    public func triggerUpdateCheck() {
        updaterController.checkForUpdates(nil)
    }

    // MARK: - Sparkle Window Management

    private func setupSparkleWindowHandler() {
        appDeactivationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.dismissSparkleWindows()
        }
    }

    private func dismissSparkleWindows() {
        for window in NSApplication.shared.windows {
            let className = String(describing: type(of: window))
            let isSparkleWindow = className.hasPrefix("SPU")
                || className.contains("Sparkle")
                || (window.title.contains("Updating") && !className.contains("Settings"))
            if isSparkleWindow, window.isVisible {
                Log.info("Dismissing Sparkle window on app deactivation: \(className)", tag: "AutoUpdater")
                window.close()
            }
        }
    }

    // MARK: - System Notifications

    private func setupNotifications() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let installAction = UNNotificationAction(
            identifier: "INSTALL",
            title: "Install Update"
        )
        let category = UNNotificationCategory(
            identifier: Self.notificationCategory,
            actions: [installAction],
            intentIdentifiers: []
        )
        center.setNotificationCategories([category])

        center.requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error {
                Log.info("Notification permission error: \(error.localizedDescription)", tag: "AutoUpdater")
            } else if !granted {
                Log.info("Notification permission denied — updates will only appear in menu", tag: "AutoUpdater")
            }
        }
    }

    private func notifyNewVersion(_ version: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let lastNotified = UserDefaults.standard.string(forKey: Self.notifiedVersionKey)
        guard version != lastNotified else { return }

        let content = UNMutableNotificationContent()
        content.title = "Stenografista Update Available"
        content.body = "Version \(version) is ready to install."
        content.sound = .default
        content.categoryIdentifier = Self.notificationCategory

        let request = UNNotificationRequest(
            identifier: "update-\(version)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                Log.info("Failed to send update notification: \(error.localizedDescription)", tag: "AutoUpdater")
            } else {
                UserDefaults.standard.set(version, forKey: Self.notifiedVersionKey)
                Log.info("Sent system notification for v\(version)", tag: "AutoUpdater")
            }
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    public func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let request = response.notification.request
        let isUpdateNotification = request.content.categoryIdentifier == Self.notificationCategory
            || request.identifier.hasPrefix("update-")
        if isUpdateNotification,
           response.actionIdentifier == "INSTALL"
           || response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            DispatchQueue.main.async { [weak self] in
                self?.triggerUpdateCheck()
            }
        }
        completionHandler()
    }

    public func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    // MARK: - SPUUpdaterDelegate

    public func updater(_: SPUUpdater, shouldCheckForUpdateBasedOnSystemProfile _: Bool) -> Bool {
        let idle = isIdle()
        if !idle {
            Log.info("Skipping automatic update check — app is busy", tag: "AutoUpdater")
        }
        return idle
    }

    public func updater(_: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        Log.info("Update available: v\(version)", tag: "AutoUpdater")
        onUpdateFound?(version)
        notifyNewVersion(version)
    }
}
