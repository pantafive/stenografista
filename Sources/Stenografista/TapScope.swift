import CoreAudio
import Foundation

struct AudioProcessEntry: Equatable, Sendable {
    let object: AudioObjectID
    let bundleID: String
    let playing: Bool
}

enum TapScope: Equatable {
    case global
    case apps([AudioObjectID])

    static let proofWindow: TimeInterval = 30

    static func family(of bundleID: String) -> String {
        guard let range = bundleID.range(of: ".helper", options: .caseInsensitive) else { return bundleID }
        return String(bundleID[..<range.lowerBound])
    }

    static func matches(_ bundleID: String, family: String) -> Bool {
        !family.isEmpty && (bundleID == family || bundleID.hasPrefix(family + "."))
    }

    static func families(of bundleIDs: some Sequence<String>, excluding excluded: Set<String>) -> [String] {
        let excludedFamilies = Set(excluded.map(family(of:)))
        return Array(Set(bundleIDs.filter { !excluded.contains($0) }.map(family(of:)))
            .subtracting(excludedFamilies)).sorted()
    }

    static func objects(for families: [String], in processes: [AudioProcessEntry]) -> [AudioObjectID] {
        Array(Set(processes.filter { entry in families.contains { matches(entry.bundleID, family: $0) } }
            .map(\.object))).sorted()
    }

    static func initial(families: [String], processes: [AudioProcessEntry]) -> Self {
        let objects = objects(for: families, in: processes)
        return objects.isEmpty ? .global : .apps(objects)
    }

    static func next(
        current: Self, families: [String], processes: [AudioProcessEntry], fellBack: Bool
    ) -> Self? {
        guard !fellBack, !families.isEmpty else { return nil }
        let wanted = objects(for: families, in: processes)
        guard !wanted.isEmpty else { return nil }
        if case .apps(let objects) = current, Set(objects) == Set(wanted) { return nil }
        return .apps(wanted)
    }

    static func shouldFallBack(current: Self, appliedAt: Date, lastSound: Date?, now: Date) -> Bool {
        guard case .apps = current else { return false }
        if let lastSound, lastSound >= appliedAt { return false }
        return now.timeIntervalSince(appliedAt) >= proofWindow
    }

    static func expectsAudio(families: [String], scoped: Bool, processes: [AudioProcessEntry]) -> Bool {
        guard scoped else { return processes.contains(where: \.playing) }
        return processes.contains { entry in
            entry.playing && families.contains { matches(entry.bundleID, family: $0) }
        }
    }
}
