import Foundation

public enum PersonList {
    public static func matches(name: String?, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return true }
        return name?.localizedStandardContains(trimmed) ?? false
    }

    public static func mergeCandidates(checked: Set<UUID>, in entries: [SpeakerEntry]) -> [SpeakerEntry] {
        entries
            .filter { checked.contains($0.id) && !$0.isHost }
            .sorted {
                if $0.recordingCount != $1.recordingCount { return $0.recordingCount > $1.recordingCount }
                return ($0.label ?? "") < ($1.label ?? "")
            }
    }
}
