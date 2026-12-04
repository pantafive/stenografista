import Foundation

public enum CallVoiceEnrollment {
    public static let minVoiceSeconds = 20.0
    public static let minAgreement: Float = 0.55

    public struct LinkResult: Equatable, Sendable {
        public var addedNames: [String] = []
        public var otherRecordings = 0

        public var isEmpty: Bool { addedNames.isEmpty && otherRecordings == 0 }
    }

    public static func isGeneric(_ callName: String, in registry: SpeakerRegistering) -> Bool {
        let key = SpeakerRegistry.callNameKey(callName)
        guard !key.isEmpty else { return true }
        if key.range(of: #"^(guest|гость)( ?\d+)?$"#, options: .regularExpression) != nil { return true }
        let host = registry.allSpeakers().filter(\.isHost)
        return host.contains { entry in
            entry.label.map(SpeakerRegistry.callNameKey) == key
                || entry.callNames.contains { SpeakerRegistry.callNameKey($0) == key }
        }
    }

    public static func person(forCallName callName: String, in registry: SpeakerRegistering) -> SpeakerEntry? {
        guard !isGeneric(callName, in: registry) else { return nil }
        let key = SpeakerRegistry.callNameKey(callName)
        let people = registry.allSpeakers().filter { !$0.isHost }
        let linked = people.filter { $0.callNames.contains { SpeakerRegistry.callNameKey($0) == key } }
        if !linked.isEmpty { return linked.count == 1 ? linked.first : nil }
        let named = people.filter { $0.label.map(SpeakerRegistry.callNameKey) == key }
        return named.count == 1 ? named.first : nil
    }

    @discardableResult
    public static func enroll(mergedPath: String, registry: SpeakerRegistering) -> Int {
        let metaPath = PathUtils.metaPath(for: mergedPath)
        guard let meta = RecordingMetadataStore.load(from: metaPath), meta.speakersFromCall,
              let speakers = meta.speakers else { return 0 }
        var assigned: [String: SpeakerEntry] = [:]
        for (label, speaker) in speakers.sorted(by: { $0.key < $1.key }) where speaker.registryId == nil && !speaker.noAuto {
            guard let callName = speaker.callName, let person = person(forCallName: callName, in: registry) else { continue }
            if let embedding = speaker.embedding, !embedding.isEmpty,
               let agreement = person.bestSimilarity(to: embedding), agreement < minAgreement {
                Log.info("Call voice of \(label) differs from the linked person (\(String(format: "%.2f", agreement))) — " +
                    "left as a suggestion", tag: "CallIdentity")
                continue
            }
            assigned[label] = person
        }
        guard !assigned.isEmpty else { return 0 }
        RecordingMetadataStore.mutateSpeakers(at: metaPath) { current in
            for (label, person) in assigned where current[label]?.registryId == nil {
                current[label]?.registryId = person.id
            }
        }
        var voices = 0
        for (label, person) in assigned {
            guard let embedding = speakers[label]?.embedding, !embedding.isEmpty,
                  (speakers[label]?.voiceSeconds ?? 0) >= minVoiceSeconds else { continue }
            registry.addFingerprint(id: person.id, embedding: embedding)
            voices += 1
        }
        Log.info("Call names linked \(assigned.count) labels to people, \(voices) voices added", tag: "CallIdentity")
        return assigned.count
    }

    public static func suggestion(
        forCallName callName: String, embedding: [Float]?, taken: Set<UUID>, registry: SpeakerRegistering
    ) -> SpeakerEntry? {
        if let person = person(forCallName: callName, in: registry), !taken.contains(person.id) { return person }
        guard let embedding, !embedding.isEmpty, let match = registry.matchSpeaker(embedding: embedding),
              match.entry.label != nil, !match.entry.isHost, !taken.contains(match.entry.id) else { return nil }
        return match.entry
    }

    @discardableResult
    public static func link(callName: String, to personId: UUID, registry: SpeakerRegistering, recordingsDirectory: String) -> Int {
        registry.addCallName(id: personId, callName: callName)
        let key = SpeakerRegistry.callNameKey(callName)
        var recordings = 0
        for path in callRecordings(withCallName: key, in: recordingsDirectory)
        where enroll(mergedPath: path, registry: registry) > 0 {
            recordings += 1
            DispatchQueue.main.async { RecordingContentCache.invalidate(for: path) }
        }
        registry.flushPendingSaves()
        return recordings
    }

    @discardableResult
    public static func linkAssignedLabels(
        _ labels: [String], mergedPath: String, personId: UUID, registry: SpeakerRegistering, recordingsDirectory: String
    ) -> LinkResult {
        let speakers = RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))?.speakers ?? [:]
        let names = Set(labels.compactMap { speakers[$0]?.callName }).filter { !isGeneric($0, in: registry) }
        var result = LinkResult()
        for name in names.sorted() {
            let known = registry.speaker(byId: personId)?.callNames
                .contains { SpeakerRegistry.callNameKey($0) == SpeakerRegistry.callNameKey(name) } ?? false
            if !known { result.addedNames.append(name) }
            result.otherRecordings += link(callName: name, to: personId, registry: registry, recordingsDirectory: recordingsDirectory)
            Log.info("Linked a call name to a person; \(result.otherRecordings) other recordings updated", tag: "CallIdentity")
        }
        return result
    }

    @discardableResult
    public static func forget(callName: String, of personId: UUID, registry: SpeakerRegistering, recordingsDirectory: String) -> Int {
        registry.removeCallName(id: personId, callName: callName)
        let key = SpeakerRegistry.callNameKey(callName)
        var recordings = 0
        for path in callRecordings(withCallName: key, in: recordingsDirectory) {
            var changed = false
            RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: path)) { speakers in
                for (label, speaker) in speakers
                where speaker.registryId == personId && speaker.callName.map(SpeakerRegistry.callNameKey) == key {
                    speakers[label]?.registryId = nil
                    changed = true
                }
            }
            guard changed else { continue }
            recordings += 1
            DispatchQueue.main.async { RecordingContentCache.invalidate(for: path) }
        }
        registry.flushPendingSaves()
        Log.info("Stopped using a call name for a person; \(recordings) recordings updated", tag: "CallIdentity")
        return recordings
    }

    public static func recordingCount(withCallName callName: String, linkedTo personId: UUID, in directory: String) -> Int {
        let key = SpeakerRegistry.callNameKey(callName)
        return callRecordings(withCallName: key, in: directory).filter { path in
            RecordingMetadataStore.load(from: PathUtils.metaPath(for: path))?.speakers?.values.contains {
                $0.registryId == personId && $0.callName.map(SpeakerRegistry.callNameKey) == key
            } == true
        }.count
    }

    private static func callRecordings(withCallName key: String, in directory: String) -> [String] {
        RecordingItem.scanDirectoryFast(directory).map(\.mergedPath).filter { path in
            guard let meta = RecordingMetadataStore.load(from: PathUtils.metaPath(for: path)), meta.speakersFromCall else { return false }
            return meta.speakers?.values.contains { $0.callName.map(SpeakerRegistry.callNameKey) == key } == true
        }
    }
}
