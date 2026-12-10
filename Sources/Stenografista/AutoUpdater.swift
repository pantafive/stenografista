import AppKit
import Sparkle
import UserNotifications

public final class AutoUpdater: NSObject, SPUUpdaterDelegate, UNUserNotificationCenterDelegate {
    private lazy var userDriver = OneClickUserDriver(hostBundle: .main)
    private lazy var updater = SPUUpdater(
        hostBundle: .main,
        applicationBundle: .main,
        userDriver: userDriver,
        delegate: self
    )

    private static let notifiedVersionKey = "SULastNotifiedVersion"
    private static let notificationCategory = "UPDATE_AVAILABLE"

    public var isIdle: () -> Bool = { true }

    public var isRecording: () -> Bool {
        get { userDriver.isRecording }
        set { userDriver.isRecording = newValue }
    }

    public var stopRecording: (() -> Void)? {
        get { userDriver.stopRecording }
        set { userDriver.stopRecording = newValue }
    }

    public private(set) var isRelaunchingToInstall = false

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
            try updater.start()
            Log.info("Sparkle updater started (feed: \(updater.feedURL?.absoluteString ?? "nil"))", tag: "AutoUpdater")
        } catch {
            Log.info("Sparkle updater failed to start: \(error.localizedDescription)", tag: "AutoUpdater")
        }
    }

    public var canCheck: Bool { updater.canCheckForUpdates }

    public var isUpdating: Bool { updater.sessionInProgress }

    public var automaticallyChecksForUpdates: Bool {
        get { updater.automaticallyChecksForUpdates }
        set { updater.automaticallyChecksForUpdates = newValue }
    }

    public func triggerUpdateCheck() {
        updater.checkForUpdates()
    }

    private func installUpdate() {
        guard updater.canCheckForUpdates else {
            triggerUpdateCheck()
            return
        }
        userDriver.acceptsNextUpdate = true
        updater.checkForUpdates()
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
        if isUpdateNotification {
            switch response.actionIdentifier {
            case "INSTALL":
                DispatchQueue.main.async { [weak self] in self?.installUpdate() }
            case UNNotificationDefaultActionIdentifier:
                DispatchQueue.main.async { [weak self] in self?.triggerUpdateCheck() }
            default:
                break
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

    public func updaterWillRelaunchApplication(_: SPUUpdater) {
        isRelaunchingToInstall = true
    }

    public func updater(_: SPUUpdater, didAbortWithError _: Error) {
        isRelaunchingToInstall = false
    }
}
