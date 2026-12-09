import Foundation

enum CallApps {
    static func families(triggering: TriggeringApp?, holders: [TriggeringApp], excluding excluded: Set<String>) -> [String] {
        TapScope.families(of: (holders + [triggering].compactMap(\.self)).map(\.bundleID), excluding: excluded)
    }

    static func holding(_ apps: [TriggeringApp], families: [String]) -> [TriggeringApp] {
        guard !families.isEmpty else { return apps }
        return apps.filter { app in families.contains { TapScope.matches(app.bundleID, family: $0) } }
    }
}
