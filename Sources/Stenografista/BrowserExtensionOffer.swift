import AppKit

public enum BrowserExtensionOffer {
    public static let pageURL = URL(string: "https://addons.mozilla.org/firefox/addon/stenografista/")!
    static let seenKey = "browserExtensionSeen"
    static let hintDismissedKey = "browserExtensionHintDismissed"
    public static let changed = Notification.Name("BrowserExtensionOfferChanged")

    public static func wasSeen(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: seenKey)
    }

    public static func markSeen(_ defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: seenKey)
    }

    public static func dismissHint(_ defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: hintDismissedKey)
    }

    public static func shouldOfferHint(
        sourceBundleID: String?, speakersFromCall: Bool, defaults: UserDefaults = .standard,
        isBrowser: (String) -> Bool = isBrowser(bundleID:)
    ) -> Bool {
        guard let sourceBundleID, !speakersFromCall, !wasSeen(defaults),
              !defaults.bool(forKey: hintDismissedKey) else { return false }
        return isBrowser(sourceBundleID)
    }

    public static func isBrowser(bundleID: String) -> Bool {
        guard let probe = URL(string: "https://example.com") else { return false }
        return NSWorkspace.shared.urlsForApplications(toOpen: probe).contains { app in
            Bundle(url: app)?.bundleIdentifier?.caseInsensitiveCompare(bundleID) == .orderedSame
                && FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/MacOS/XUL").path)
        }
    }

    public static func openPage(inBrowser bundleID: String? = nil) {
        if let bundleID, let browser = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.open([pageURL], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(pageURL)
        }
    }
}
