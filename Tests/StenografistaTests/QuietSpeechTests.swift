@testable import Stenografista
import Testing

private final class StubDetector: VoiceActivityDetector, @unchecked Sendable {
    private let findsSpeech: Bool

    init(findsSpeech: Bool) {
        self.findsSpeech = findsSpeech
        super.init()
    }

    override func filter(samples: [Float], sampleRate: Int) async throws -> Compaction {
        let whole = try await super.filter(samples: samples, sampleRate: sampleRate)
        guard findsSpeech else { return whole }
        return Compaction(samples: samples, segmentMap: whole.segmentMap,
                          speechRanges: Self.speechRanges(whole.segmentMap, sampleRate: sampleRate))
    }
}

private final class FailingDetector: VoiceActivityDetector, @unchecked Sendable {
    private let cancelsTheTask: Bool

    init(cancelsTheTask: Bool) {
        self.cancelsTheTask = cancelsTheTask
        super.init()
    }

    override func filter(samples _: [Float], sampleRate _: Int) async throws -> Compaction {
        if cancelsTheTask { withUnsafeCurrentTask { $0?.cancel() } }
        throw MockTranscriptionError.transcribeFailed
    }
}

@Suite("Quiet speech")
struct QuietSpeechTests {
    private static let belowTheLoudnessCheck = [Float](repeating: 0.0005, count: 16000)
    private static let digitalSilence = [Float](repeating: 0, count: 16000)

    private func words(
        in samples: [Float], detector: VoiceActivityDetector?, merged: Bool
    ) async throws -> [String] {
        let recognizer = MockSpeechRecognizer()
        recognizer.stubbedWords = [TranscriptionWord(text: "Hello", startTime: 0, endTime: 0.5)]
        let extractor = MockTrackExtractor()
        extractor.stubbedTrackCount = 1
        extractor.stubbedTracks = [0: samples]
        let pipeline: TranscriptionPipeline = merged
            ? MergedTrackPipeline(speechRecognizer: recognizer, vad: detector)
            : SeparateTracksPipeline(speechRecognizer: recognizer, vad: detector)
        return try await pipeline.run(m4aPath: "/tmp/quiet.m4a", trackExtractor: extractor, sttSampleRate: 16000)
            .labeledWords.map(\.word.text)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func quietTrackWithSpeechIsTranscribed(merged: Bool) async throws {
        let heard = try await words(
            in: Self.belowTheLoudnessCheck, detector: StubDetector(findsSpeech: true), merged: merged
        )
        #expect(heard == ["Hello"])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func quietTrackWithoutSpeechNeverReachesTheRecognizer(merged: Bool) async throws {
        for detector in [StubDetector(findsSpeech: false), VoiceActivityDetector(), nil] {
            #expect(try await words(in: Self.belowTheLoudnessCheck, detector: detector, merged: merged).isEmpty)
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func digitalSilenceNeverReachesTheRecognizer(merged: Bool) async throws {
        let heard = try await words(in: Self.digitalSilence, detector: StubDetector(findsSpeech: true), merged: merged)
        #expect(heard.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func failedDetectionOnAQuietTrackMeansNoSpeech(merged: Bool) async throws {
        let heard = try await words(
            in: Self.belowTheLoudnessCheck, detector: FailingDetector(cancelsTheTask: false), merged: merged
        )
        #expect(heard.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func cancellationDuringDetectionOnAQuietTrackIsPassedOn(merged: Bool) async {
        let task = Task {
            try await words(in: Self.belowTheLoudnessCheck, detector: FailingDetector(cancelsTheTask: true), merged: merged)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [(Float(0.0005), ["Helo", "Hello"]), (Float(0.1), ["Helo"])])
    func onlyALoudMicrophoneReplacesUnknownFarEndWords(microphoneLevel: Float, expected: [String]) async throws {
        let recognizer = MockSpeechRecognizer()
        recognizer.callResults = [
            [TranscriptionWord(text: "Helo", startTime: 0.1, endTime: 0.5)],
            [TranscriptionWord(text: "Hello", startTime: 0.2, endTime: 0.6)]
        ]
        let extractor = MockTrackExtractor()
        extractor.stubbedTracks = [
            1: [Float](repeating: microphoneLevel, count: 16000), 2: [Float](repeating: 0.1, count: 16000)
        ]
        let result = try await SeparateTracksPipeline(speechRecognizer: recognizer, vad: StubDetector(findsSpeech: true))
            .run(m4aPath: "/tmp/headphone-leak.m4a", trackExtractor: extractor, sttSampleRate: 16000)
        #expect(result.labeledWords.map(\.word.text) == expected)
    }

    @Test(.timeLimit(.minutes(1)))
    func quietMicrophoneIsKeptBesideALoudFarEnd() async throws {
        let recognizer = MockSpeechRecognizer()
        recognizer.callResults = [
            [TranscriptionWord(text: "Hello", startTime: 0, endTime: 0.4)],
            [TranscriptionWord(text: "Hi", startTime: 0.5, endTime: 0.9)]
        ]
        let extractor = MockTrackExtractor()
        extractor.stubbedTracks = [1: Self.belowTheLoudnessCheck, 2: [Float](repeating: 0.1, count: 16000)]
        let result = try await SeparateTracksPipeline(speechRecognizer: recognizer, vad: StubDetector(findsSpeech: true))
            .run(m4aPath: "/tmp/quiet-microphone.m4a", trackExtractor: extractor, sttSampleRate: 16000)
        #expect(result.labeledWords.map(\.speaker) == ["You", "Unknown"])
        #expect(result.labeledWords.map(\.word.text) == ["Hello", "Hi"])
    }
}
