import AppKit
import BrowserBridgeKit

public enum BrowserExtensionOffer {
    public enum Browser: String, CaseIterable, Sendable {
        case firefox, chrome

        public var name: String {
            switch self {
            case .firefox: "Firefox"
            case .chrome: "Chrome"
            }
        }
    }

    public static let pageURL = URL(string: "https://stenografista.com/extension/")!
    static let hintDismissedKey = "browserExtensionHintDismissed"
    public static let changed = Notification.Name("BrowserExtensionOfferChanged")

    static func seenKey(_ browser: Browser) -> String {
        browser == .firefox ? "browserExtensionSeen" : "browserExtensionSeen.\(browser.rawValue)"
    }

    public static func wasSeen(_ browser: Browser, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: seenKey(browser))
    }

    public static func markSeen(_ browser: Browser, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: seenKey(browser))
    }

    public static func dismissHint(_ defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: hintDismissedKey)
    }

    public static func hintBrowser(
        sourceBundleID: String?, speakersFromCall: Bool, defaults: UserDefaults = .standard,
        family: (String) -> Browser? = browser(bundleID:)
    ) -> Browser? {
        guard let sourceBundleID, !speakersFromCall, !defaults.bool(forKey: hintDismissedKey),
              let browser = family(sourceBundleID), !wasSeen(browser, defaults: defaults) else { return nil }
        return browser
    }

    public static func browser(bundleID: String) -> Browser? {
        if BrowserBridge.isChromium(bundleID: bundleID) { return .chrome }
        guard let probe = URL(string: "https://example.com") else { return nil }
        let gecko = NSWorkspace.shared.urlsForApplications(toOpen: probe).contains { app in
            Bundle(url: app)?.bundleIdentifier?.caseInsensitiveCompare(bundleID) == .orderedSame
                && FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/MacOS/XUL").path)
        }
        return gecko ? .firefox : nil
    }

    public static func openPage(inBrowser bundleID: String? = nil) {
        if let bundleID, let browser = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.open([pageURL], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(pageURL)
        }
    }
}
