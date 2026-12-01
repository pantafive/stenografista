import Foundation

public final class AppBlacklist {
    private static let defaultsKey = "excludedAppBundleIDs"

    private let lock = NSLock()

    private var entries: [String: String]

    public init() {
        let saved = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: String] ?? [:]
        entries = saved
    }

    public func add(bundleID: String, name: String) {
        lock.lock()
        entries[bundleID] = name
        UserDefaults.standard.set(entries, forKey: Self.defaultsKey)
        lock.unlock()
        Log.info("Blacklisted app: \(name) (\(bundleID))", tag: "Blacklist")
    }

    public func remove(bundleID: String) {
        lock.lock()
        let name = entries.removeValue(forKey: bundleID)
        UserDefaults.standard.set(entries, forKey: Self.defaultsKey)
        lock.unlock()
        Log.info("Removed from blacklist: \(name ?? bundleID) (\(bundleID))", tag: "Blacklist")
    }

    /// Check if a bundle ID is blacklisted. Lock-protected for thread safety.
    public func isBlacklisted(bundleID: String) -> Bool {
        lock.lock()
        let result = entries[bundleID] != nil
        lock.unlock()
        return result
    }

    public func allEntries() -> [(bundleID: String, name: String)] {
        lock.lock()
        let snapshot = entries
        lock.unlock()
        return snapshot.map { (bundleID: $0.key, name: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public var blacklistedBundleIDs: Set<String> {
        lock.lock()
        let keys = Set(entries.keys)
        lock.unlock()
        return keys
    }

    public var isEmpty: Bool {
        lock.lock()
        let empty = entries.isEmpty
        lock.unlock()
        return empty
    }
}
