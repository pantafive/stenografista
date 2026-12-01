import Foundation
@testable import Stenografista
import Testing

@Suite struct SpeakerClustererLinkageTests {
    @Test func windowStitchingDoesNotBridgeDifferentVoices() {
        let segments = [
            DiarizationSegment(speakerId: "A", startTime: 0, endTime: 10),
            DiarizationSegment(speakerId: "B", startTime: 60, endTime: 70),
            DiarizationSegment(speakerId: "C", startTime: 120, endTime: 130)
        ]
        let result = SpeakerClusterer(linkage: .complete).merge(
            segments: segments, embeddings: ["A": unit(0), "B": unit(35), "C": unit(73)]
        )
        #expect(result.segments.map(\.speakerId) == ["A", "A", "C"])
    }

    private func unit(_ degrees: Double) -> [Float] {
        let r = degrees * .pi / 180
        return [Float(cos(r)), Float(sin(r))]
    }

    @Test func equalMassStopsTheChainThatSingleLinkWouldClose() {
        let nodes = [
            SpeakerClusterer.MergeNode(id: "A", centroid: unit(0), seconds: 10, segmentCount: 3),
            SpeakerClusterer.MergeNode(id: "B", centroid: unit(35), seconds: 10, segmentCount: 3),
            SpeakerClusterer.MergeNode(id: "C", centroid: unit(73), seconds: 10, segmentCount: 3)
        ]
        let r = SpeakerClusterer.centroidMassMerges(nodes, threshold: 0.75)
        #expect(r.map == ["B": "A"])
        #expect(r.steps.count == 1)
    }

    @Test func heavyClusterPullsTheCentroidAndAbsorbsTheThird() {
        let nodes = [
            SpeakerClusterer.MergeNode(id: "A", centroid: unit(0), seconds: 1, segmentCount: 1),
            SpeakerClusterer.MergeNode(id: "B", centroid: unit(35), seconds: 99, segmentCount: 5),
            SpeakerClusterer.MergeNode(id: "C", centroid: unit(73), seconds: 1, segmentCount: 1)
        ]
        let r = SpeakerClusterer.centroidMassMerges(nodes, threshold: 0.75)
        #expect(r.map == ["A": "B", "C": "B"])
        #expect(r.steps.map(\.absorbed) == ["A", "C"])
    }

    @Test func nothingAtThresholdMergesNothing() {
        let nodes = [
            SpeakerClusterer.MergeNode(id: "A", centroid: unit(0), seconds: 5, segmentCount: 1),
            SpeakerClusterer.MergeNode(id: "B", centroid: unit(60), seconds: 5, segmentCount: 1)
        ]
        #expect(SpeakerClusterer.centroidMassMerges(nodes, threshold: 0.78).map.isEmpty)
    }
}
