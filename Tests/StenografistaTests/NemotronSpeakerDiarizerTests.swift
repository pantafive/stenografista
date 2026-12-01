import CoreML
import FluidAudio
import Foundation
@testable import Stenografista
import Testing

@Suite("Nemotron speaker diarizer")
struct NemotronSpeakerDiarizerTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int { lock.withLock { value += 1; return value } }
        var count: Int { lock.withLock { value } }
    }

    private struct LoadFailure: Error {}

    private static func probabilities(frameCount: Int, active: [(slot: Int, frames: Range<Int>)]) -> [Float] {
        var p = [Float](repeating: 0.1, count: frameCount * 8)
        for a in active { for f in a.frames { p[f * 8 + a.slot] = 0.9 } }
        return p
    }

    @Test("configuration: offline preset, GPU, threshold 0.5, minimum 0.2 s, pinned weights")
    func pinnedConfiguration() {
        let c = NemotronSpeakerDiarizer.modelConfig
        #expect(c.chunkLen == 340)
        #expect(c.chunkLeftContext == 0)
        #expect(c.chunkRightContext == 40)
        #expect(c.fifoLen == 40)
        #expect(c.spkcacheLen == 264)
        #expect(c.spkcacheUpdatePeriod == 300)
        #expect(c.modelFileName == "Nemotron3Diarizer_offline.mlmodelc")
        #expect(c.splitGraph == false)
        #expect(c.numSpeakers == 8)
        #expect(NemotronSpeakerDiarizer.computeUnits == .cpuAndGPU)
        #expect(NemotronSpeakerDiarizer.activityThreshold == 0.5)
        #expect(NemotronSpeakerDiarizer.minSegmentSeconds == 0.2)
        #expect(NemotronSpeakerDiarizer.frameSeconds == 0.01)
        #expect(NemotronSpeakerDiarizer.modelRevision == "25a90f97f254428d4b30374b76af9c74fdee8327")
        #expect(NemotronSpeakerDiarizer.streamPieceSamples == 435_200)
    }

    @Test("frame probabilities become slot segments; runs under 0.2 s are dropped")
    func probabilitiesToSegments() {
        let p = Self.probabilities(frameCount: 300, active: [(0, 10..<110), (2, 150..<169), (2, 200..<230)])
        let segments = NemotronSpeakerDiarizer.segments(probabilities: p, frameCount: 300)
        #expect(segments.count == 2)
        #expect(segments[0].speakerId == "SPEAKER_00")
        #expect(abs(segments[0].startTime - 0.10) < 1e-6 && abs(segments[0].endTime - 1.10) < 1e-6)
        #expect(segments[1].speakerId == "SPEAKER_02")
        #expect(abs(segments[1].startTime - 2.00) < 1e-6 && abs(segments[1].endTime - 2.30) < 1e-6)
        #expect(SpeakerAttribution.readableSpeakerId(segments[1].speakerId) == "S3")
    }

    @Test("a probability equal to the threshold is not activity")
    func thresholdIsExclusive() {
        var p = [Float](repeating: 0, count: 100 * 8)
        for f in 0..<100 { p[f * 8] = 0.5 }
        #expect(NemotronSpeakerDiarizer.segments(probabilities: p, frameCount: 100).isEmpty)
    }

    @Test("saturation means all 8 slots are used")
    func saturation() {
        let all = (0..<8).map { DiarizationSegment(speakerId: NemotronSpeakerDiarizer.speakerId(slot: $0), startTime: 0, endTime: 1) }
        #expect(NemotronSpeakerDiarizer.slotsUsed(all) == 8)
        #expect(NemotronSpeakerDiarizer.isSaturated(slotsUsed: 8))
        #expect(!NemotronSpeakerDiarizer.isSaturated(slotsUsed: 7))
    }

    @Test("a failed model load throws from diarize, and the next call loads again")
    func loadFailureIsSafeAndRetried() async throws {
        let loads = Counter()
        let modes = Counter()
        let diarizer = NemotronSpeakerDiarizer(mode: .complete) {
            if loads.next() == 1 { throw LoadFailure() }
            return { _, mode in
                if mode == .complete { _ = modes.next() }
                return (Self.probabilities(frameCount: 100, active: [(1, 0..<50)]), 100)
            }
        }
        await #expect(throws: LoadFailure.self) { try await diarizer.loadModels() }
        let segments = try await diarizer.diarize([Float](repeating: 0, count: 16000), sampleRate: 16000)
        #expect(loads.count == 2)
        #expect(modes.count == 1)
        #expect(segments.map(\.speakerId) == ["SPEAKER_01"])

        let failing = NemotronSpeakerDiarizer { throw LoadFailure() }
        await #expect(throws: LoadFailure.self) {
            _ = try await failing.diarize([Float](repeating: 0, count: 16000), sampleRate: 16000)
        }
        #expect(failing.maxSpeakers == 8)
    }

    @Test("unloaded models are loaded again on the next call")
    func reloadAfterUnload() async throws {
        let loads = Counter()
        let diarizer = NemotronSpeakerDiarizer {
            _ = loads.next()
            return { _, _ in ([], 0) }
        }
        try await diarizer.loadModels()
        diarizer.unloadModels()
        _ = try await diarizer.diarize([Float](repeating: 0, count: 160), sampleRate: 16000)
        #expect(loads.count == 2)
    }

    @Test("audio at another sample rate is refused")
    func sampleRateGuard() async {
        let diarizer = NemotronSpeakerDiarizer { { _, _ in ([], 0) } }
        await #expect(throws: NemotronSpeakerDiarizerError.self) {
            _ = try await diarizer.diarize([0], sampleRate: 48000)
        }
    }
}
