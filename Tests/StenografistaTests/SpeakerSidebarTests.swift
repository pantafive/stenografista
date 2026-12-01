import Foundation
@testable import Stenografista
import Testing

private func sidebarPill(_ label: String, personID: UUID? = nil, autoID: UUID? = nil,
                         host: Bool = false) -> RecordingManagerWindow.PillModel {
    RecordingManagerWindow.PillModel(transcriptLabels: [label], displayName: "Same name", isHost: host,
        registryId: personID, autoMatch: autoID.map { ($0, Float(0.9)) }, noAuto: false,
        embedding: nil, isMerged: false, color: nil)
}

@Test func sidebarGroupsByIdentityAcrossManualAndAutomaticAssignments() {
    let first = UUID()
    let second = UUID()
    let model = SpeakerSidebar(pills: [sidebarPill("You", host: true), sidebarPill("S1", personID: first),
        sidebarPill("S2", autoID: first), sidebarPill("S3", personID: second), sidebarPill("S4")], segments: [])
    #expect(model.recognizedCount == 2)
    #expect(model.unnamedCount == 1)
    #expect(model.groups.first?.isHost == true)
    #expect(model.groups.first { $0.personID == first }?.labels == ["S1", "S2"])
    #expect(model.groups.first { $0.personID == second }?.labels == ["S3"])
}

@Test func sidebarDurationsUnionOverlapsAndSortUnnamedBySpeakingTime() {
    let segments = [
        TranscriptSegment(speaker: "Speaker 1", startTime: 10, endTime: 20, text: "a", words: []),
        TranscriptSegment(speaker: "S1", startTime: 15, endTime: 25, text: "b", words: []),
        TranscriptSegment(speaker: "S1", startTime: 30, endTime: 35, text: "c", words: []),
        TranscriptSegment(speaker: "S2", startTime: 0, endTime: 21, text: "d", words: [])
    ]
    let model = SpeakerSidebar(pills: [sidebarPill("S1"), sidebarPill("S2")], segments: segments)
    #expect(model.speech(labels: ["S1"]).duration == 20)
    #expect(model.speech(labels: ["S1"]).firstStart == 10)
    #expect(model.groups.map(\.labels) == [["S2"], ["S1"]])
    #expect(model.speech(labels: ["S1", "S2"]).duration == 30)
    #expect(model.speech(labels: ["S1", "S2"]).firstLabel == "S2")
}

@Test func sidebarCanManageOnePersonWithoutAHost() {
    let person = UUID()
    let registry = MockSpeakerRegistry()
    registry.entries = [SpeakerEntry(id: person, label: "Alex", fingerprints: [], updateCount: 0,
                                    lastUpdated: Date(), recordingCount: 0, isHost: false, modelId: nil, color: nil)]
    var metadata = RecordingMetadata(createdAt: Date())
    metadata.speakers = ["S1": .init(registryId: person), "S2": .init(registryId: person)]
    let pills = RecordingManagerWindow.buildPillModels(metadata: metadata, registry: registry)
    #expect(pills.flatMap(\.transcriptLabels).sorted() == ["S1", "S2"])
    #expect(SpeakerSidebar(pills: pills, segments: []).recognizedCount == 1)
}
