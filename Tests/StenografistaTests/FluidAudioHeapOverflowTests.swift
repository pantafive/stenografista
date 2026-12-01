import FluidAudio
import Foundation
@testable import Stenografista
import Testing

@Suite("FluidAudio heap overflow", .tags(.fluidAudioBug))
struct FluidAudioHeapOverflowTests {
    @Test(.enabled(if: slowTestsEnabled), arguments: [
        16000,
        24000,
        32000,
        48000,
        80000,
        160000
    ])
    func extractSpeakerEmbedding_heapOverflow(sampleCount: Int) async throws {
        let models = try await DiarizerModels.load()
        let manager = DiarizerManager()
        manager.initialize(models: models)
        defer { manager.cleanup() }

        let audio = generateTestAudio(sampleCount: sampleCount, sampleRate: 16000)

        let embedding = try manager.extractSpeakerEmbedding(from: audio)

        #expect(embedding.count == HostVoiceprintManager.embeddingDimension)
    }

    @Test(.enabled(if: slowTestsEnabled))
    func speakerClusterer_triggersOverflow() async {
        let segments = [
            DiarizationSegment(speakerId: "S0", startTime: 0.0, endTime: 3.0),
            DiarizationSegment(speakerId: "S1", startTime: 3.0, endTime: 6.0)
        ]

        let audio = generateTestAudio(sampleCount: 96000, sampleRate: 16000)

        let clusterer = SpeakerClusterer()
        let result = await clusterer.clusterSpeakers(
            segments: segments,
            audioSamples: audio,
            sampleRate: 16000
        )

        #expect(!result.segments.isEmpty)
    }

    // MARK: - Helpers

    private func generateTestAudio(sampleCount: Int, sampleRate: Int) -> [Float] {
        var audio = [Float](repeating: 0, count: sampleCount)
        let frequencies: [Float] = [130.0, 260.0, 390.0]
        let sr = Float(sampleRate)
        for i in 0..<sampleCount {
            let t = Float(i) / sr
            var sample: Float = 0
            for freq in frequencies {
                sample += sinf(2.0 * .pi * freq * t)
            }
            audio[i] = sample / Float(frequencies.count) * 0.5
        }
        return audio
    }
}

extension Tag {
    @Tag static var fluidAudioBug: Self
}
