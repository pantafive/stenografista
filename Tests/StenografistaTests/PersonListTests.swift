import Foundation
@testable import Stenografista
import Testing

private func person(_ label: String?, recordings: Int, isHost: Bool = false) -> SpeakerEntry {
    SpeakerEntry(
        id: UUID(), label: label, fingerprints: [], updateCount: 0, lastUpdated: Date(),
        recordingCount: recordings, isHost: isHost, modelId: nil, color: nil
    )
}

@Test func personFilterIgnoresCaseAndSurroundingSpaces() {
    #expect(PersonList.matches(name: "Анна (Работа)", query: " работа "))
    #expect(PersonList.matches(name: "Анна (Работа)", query: "анн"))
    #expect(!PersonList.matches(name: "Анна (Работа)", query: "Олег"))
}

@Test func emptyPersonFilterMatchesUnnamed() {
    #expect(PersonList.matches(name: nil, query: "  "))
    #expect(!PersonList.matches(name: nil, query: "a"))
}

@Test func mergeCandidatesSkipHostAndUnchecked() {
    let host = person("Me", recordings: 50, isHost: true)
    let fewer = person("Анна (Работа)", recordings: 1)
    let more = person("Анна (Работа)", recordings: 2)
    let other = person("Олег", recordings: 3)
    let checked: Set = [host.id, fewer.id, more.id, UUID()]
    let result = PersonList.mergeCandidates(checked: checked, in: [host, fewer, more, other])
    #expect(result.map(\.id) == [more.id, fewer.id])
}

@Test func mergeRewritesEveryCheckedPersonInMetadata() throws {
    let dir = NSTemporaryDirectory() + "person_merge_\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let registry = SpeakerRegistry(storagePath: dir + "/registry.json", hostVoiceprintPath: "/nonexistent")
    let embedding = [Float](repeating: 1 / 16, count: 256)
    let target = registry.addSpeaker(embedding: embedding, label: "Анна", isHost: false)
    let sourceA = registry.addSpeaker(embedding: embedding, label: "Анна", isHost: false)
    let sourceB = registry.addSpeaker(embedding: embedding, label: "Анечка", isHost: false)

    var meta = RecordingMetadata(createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    meta.speakers = [
        "Speaker 1": .init(registryId: sourceA),
        "Speaker 2": .init(registryId: sourceB),
        "Speaker 3": .init(registryId: target)
    ]
    let metaPath = dir + "/2026-01-01_meta.yaml"
    try RecordingMetadataStore.save(meta, to: metaPath)

    for source in [sourceA, sourceB] {
        registry.mergeSpeakers(from: source, into: target)
        SpeakerRegistry.rewriteMetaFiles(replacing: source, with: target, in: dir)
    }

    #expect(registry.allSpeakers().map(\.id) == [target])
    let ids = RecordingMetadataStore.load(from: metaPath)?.speakers?.values.compactMap(\.registryId)
    #expect(ids == [target, target, target])
}
