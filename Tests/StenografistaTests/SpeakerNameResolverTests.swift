import Foundation
@testable import Stenografista
import Testing

// swiftlint:disable force_unwrapping

private func makeEntry(label: String?, isHost: Bool = false) -> SpeakerEntry {
    SpeakerEntry(
        id: UUID(),
        label: label,
        fingerprints: [[Float](repeating: 0.1, count: 256)],
        updateCount: 1,
        lastUpdated: Date(),
        recordingCount: 1,
        isHost: isHost,
        modelId: nil,
        color: "#8FBDD3"
    )
}

private func makeMeta(speakers: [String: RecordingMetadata.SpeakerMeta]) -> RecordingMetadata {
    var meta = RecordingMetadata(createdAt: Date())
    meta.speakers = speakers
    return meta
}

@Test func testResolverManualAssignmentHasNoConfidence() {
    let registry = MockSpeakerRegistry()
    let entry = makeEntry(label: "Аня")
    registry.entries = [entry]

    let meta = makeMeta(speakers: [
        "S1": RecordingMetadata.SpeakerMeta(registryId: entry.id)
    ])
    let info = SpeakerNameResolver.resolveWithColors(metadata: meta, registry: registry)

    #expect(info?["Speaker 1"]?.displayName == "Аня")
    #expect(info?["Speaker 1"]?.confidence == nil)
}

@Test func testResolverAutoMatchCarriesConfidence() {
    let registry = MockSpeakerRegistry()
    let entry = makeEntry(label: "Аня")
    registry.entries = [entry]
    registry.matchResult = (entry, 0.87)

    let meta = makeMeta(speakers: [
        "S1": RecordingMetadata.SpeakerMeta(embedding: [Float](repeating: 0.1, count: 256))
    ])
    let info = SpeakerNameResolver.resolveWithColors(metadata: meta, registry: registry)

    #expect(info?["Speaker 1"]?.displayName == "Аня")
    #expect(info?["Speaker 1"]?.confidence == 0.87)
}

@Test func testResolverNoAutoVetoSuppressesMatch() {
    let registry = MockSpeakerRegistry()
    let entry = makeEntry(label: "Аня")
    registry.entries = [entry]
    registry.matchResult = (entry, 0.87)

    let meta = makeMeta(speakers: [
        "S1": RecordingMetadata.SpeakerMeta(
            embedding: [Float](repeating: 0.1, count: 256), noAuto: true
        )
    ])
    let info = SpeakerNameResolver.resolveWithColors(metadata: meta, registry: registry)

    #expect(info?["Speaker 1"] == nil)
}

@Test func testSpeakerMetaNoAutoSurvivesYAMLRoundTrip() {
    let meta = makeMeta(speakers: [
        "S1": RecordingMetadata.SpeakerMeta(noAuto: true),
        "S2": RecordingMetadata.SpeakerMeta()
    ])
    let yaml = meta.toYAML()
    let parsed = RecordingMetadata.parse(yaml: yaml)

    #expect(parsed != nil)
    #expect(parsed!.speakers?["S1"]?.noAuto == true)
    #expect(parsed!.speakers?["S2"]?.noAuto == false)
}

// swiftlint:enable force_unwrapping
