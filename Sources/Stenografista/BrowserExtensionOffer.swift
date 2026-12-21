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

    public struct CallHint: Equatable, Sendable {
        public let browser: Browser
        public let bundleID: String
        public var since: Date

        public func isDue(at now: Date) -> Bool {
            now.timeIntervalSince(since) >= BrowserExtensionOffer.reconnectGrace
        }
    }

    public static let pageURL = URL(string: "https://stenografista.com/extension/")!
    public static let reconnectGrace: TimeInterval = 75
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
              let browser = family(TapScope.family(of: sourceBundleID)), !wasSeen(browser, defaults: defaults) else { return nil }
        return browser
    }

    public static func callHint(
        families: [String], since: Date, family: (String) -> Browser? = browser(bundleID:)
    ) -> CallHint? {
        guard families.count == 1, let bundleID = families.first, let browser = family(bundleID) else { return nil }
        return CallHint(browser: browser, bundleID: bundleID, since: since)
    }

    public static func liveHint(
        _ call: CallHint?, connected: some Collection<String>, bridgeListening: Bool, defaults: UserDefaults = .standard
    ) -> CallHint? {
        guard let call, bridgeListening, !connected.contains(call.browser.rawValue),
              !defaults.bool(forKey: hintDismissedKey) else { return nil }
        return call
    }

    public static func callHintText(_ browser: Browser) -> String {
        "With the Stenografista extension for \(browser.name), the next call names each participant instead of Voice 1."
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
