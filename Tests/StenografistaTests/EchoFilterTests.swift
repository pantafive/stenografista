import Foundation
@testable import Stenografista
import Testing

// MARK: - EchoFilter Tests

@Suite("EchoFilter")
struct EchoFilterTests {
    // MARK: - Grouping

    @Test func groupBySpeaker_groupsCorrectly() {
        let filter = makeFilter()
        let segments = [
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 1.0),
            DiarizationSegment(speakerId: "SPEAKER_01", startTime: 1.0, endTime: 2.0),
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 3.0, endTime: 4.0)
        ]
        let grouped = filter.groupBySpeaker(segments)
        #expect(grouped.count == 2)
        #expect(grouped["SPEAKER_00"]?.count == 2)
        #expect(grouped["SPEAKER_01"]?.count == 1)
    }

    @Test func groupBySpeaker_emptySegments() {
        let filter = makeFilter()
        let grouped = filter.groupBySpeaker([])
        #expect(grouped.isEmpty)
    }

    // MARK: - Representative Segment

    @Test func findRepresentative_prefersLongestOver2Seconds() {
        let filter = makeFilter()
        let segments = [
            DiarizationSegment(speakerId: "S0", startTime: 0.0, endTime: 1.5),
            DiarizationSegment(speakerId: "S0", startTime: 2.0, endTime: 5.0),
            DiarizationSegment(speakerId: "S0", startTime: 6.0, endTime: 8.5)
        ]
        let rep = filter.findRepresentativeSegment(segments)
        #expect(rep != nil)
        #expect(rep?.startTime == 2.0)
        #expect(rep?.endTime == 5.0)
    }

    @Test func findRepresentative_fallsBackToLongestIfNoneOver2s() {
        let filter = makeFilter()
        let segments = [
            DiarizationSegment(speakerId: "S0", startTime: 0.0, endTime: 0.5),
            DiarizationSegment(speakerId: "S0", startTime: 1.0, endTime: 2.2),
            DiarizationSegment(speakerId: "S0", startTime: 3.0, endTime: 3.8)
        ]
        let rep = filter.findRepresentativeSegment(segments)
        #expect(rep != nil)
        #expect(rep?.startTime == 1.0)
        #expect(rep?.endTime == 2.2)
    }

    @Test func findRepresentative_emptyReturnsNil() {
        let filter = makeFilter()
        let rep = filter.findRepresentativeSegment([])
        #expect(rep == nil)
    }

    // MARK: - Filter Behavior (no host voiceprint)

    @Test func filterEcho_noVoiceprint_returnsUnchanged() async {
        let tempPath = NSTemporaryDirectory() + "echo_test_\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: tempPath) }
        let manager = HostVoiceprintManager(storagePath: tempPath)
        let filter = EchoFilter(hostVoiceprint: manager)

        let segments = [
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 3.0),
            DiarizationSegment(speakerId: "SPEAKER_01", startTime: 3.0, endTime: 6.0)
        ]
        let samples = [Float](repeating: 0.1, count: 96000)

        let result = await filter.filterEcho(
            segments: segments, systemSamples: samples, sampleRate: 16000
        )
        #expect(result.count == 2)
    }

    // MARK: - Filter Behavior (empty segments)

    @Test func filterEcho_emptySegments_returnsEmpty() async {
        let filter = makeFilterWithVoiceprint()
        let result = await filter.filterEcho(
            segments: [], systemSamples: [], sampleRate: 16000
        )
        #expect(result.isEmpty)
    }

    // MARK: - Helpers

    private func makeFilter() -> EchoFilter {
        let tempPath = NSTemporaryDirectory() + "echo_test_\(UUID().uuidString).json"
        let manager = HostVoiceprintManager(storagePath: tempPath)
        return EchoFilter(hostVoiceprint: manager)
    }

    private func makeFilterWithVoiceprint() -> EchoFilter {
        let tempPath = NSTemporaryDirectory() + "echo_test_\(UUID().uuidString).json"
        let manager = HostVoiceprintManager(storagePath: tempPath)
        let embedding = makeTestEmbedding(seed: 42)
        manager.updateVoiceprint(with: embedding)
        return EchoFilter(hostVoiceprint: manager)
    }
}

// MARK: - Test Helpers

private func makeTestEmbedding(seed: UInt64) -> [Float] {
    var rng = seed
    return (0..<256).map { _ in
        rng = rng &* 6364136223846793005 &+ 1442695040888963407
        return Float(Int64(bitPattern: rng >> 33)) / Float(Int32.max)
    }
}
