import Foundation
@testable import Stenografista
import Testing

@Suite("PersonIndex")
struct PersonIndexTests {
    private func entry(_ label: String?, host: Bool = false) -> SpeakerEntry {
        SpeakerEntry(id: UUID(), label: label, fingerprints: [], updateCount: 1, lastUpdated: Date(),
                     recordingCount: 1, isHost: host, modelId: nil, color: nil)
    }

    private func item(_ name: String, minutesAgo: Double) -> RecordingItem {
        RecordingItem(
            timestamp: Date().addingTimeInterval(-minutesAgo * 60), timestampString: name, mergedPath: "/tmp/\(name)_merged.m4a",
            hasMic: true, hasSystem: true, hasTranscript: true, hasSummary: true, hasAudio: true, duration: 60,
            title: name, sourceAppName: nil, sourceAppBundleID: nil, importedFilename: nil,
            processingTerminal: nil, processingReason: nil
        )
    }

    @Test func intersectionKeepsRecordingsWithEverySelectedPerson() {
        let host = entry("Alice", host: true)
        let bob = entry("Bob")
        let emma = entry("Emma")
        let index = PersonIndex(entries: [
            .init(item: item("a", minutesAgo: 30), labels: [host.id: ["You"], bob.id: ["S1"]]),
            .init(item: item("b", minutesAgo: 20), labels: [host.id: ["You"], bob.id: ["S1"], emma.id: ["S2"]]),
            .init(item: item("c", minutesAgo: 10), labels: [bob.id: ["S2"], emma.id: ["S1", "S3"]])
        ])
        #expect(index.entries(withAll: [bob.id, emma.id]).map(\.item.title) == ["c", "b"])
        #expect(index.entries(withAll: [host.id, emma.id]).map(\.item.title) == ["b"])
        #expect(index.entries(withAll: [host.id, emma.id, UUID()]).isEmpty)
        #expect(index.entries(withAll: []).isEmpty)
        #expect(index.count(of: bob.id) == 3)
        #expect(index.count(of: emma.id) == 2)
    }

    @Test func peopleUsesManualAssignmentThenAutomaticMatch() {
        let host = entry("Alice", host: true)
        let bob = entry("Bob")
        let emma = entry("Emma")
        let registry = MockSpeakerRegistry()
        registry.entries = [host, bob, emma]
        registry.matchResult = (emma, 0.8)
        let speakers: [String: RecordingMetadata.SpeakerMeta] = [
            "You": .init(),
            "S1": .init(registryId: bob.id),
            "S2": .init(embedding: [1, 0]),
            "S3": .init(embedding: [0, 1], noAuto: true)
        ]
        let people = PersonIndex.people(in: speakers, automatic: true, hostID: host.id, registry: registry)
        #expect(people == [host.id: ["You"], bob.id: ["S1"], emma.id: ["S2"]])
        let saturated = PersonIndex.people(in: speakers, automatic: false, hostID: host.id, registry: registry)
        #expect(saturated == [host.id: ["You"], bob.id: ["S1"]])
        registry.matchResult = (host, 0.9)
        let echo = PersonIndex.people(in: speakers, automatic: true, hostID: host.id, registry: registry)
        #expect(echo[host.id] == ["You"])
    }
}
