@testable import Stenografista

final class MockTranscriptionPipeline: TranscriptionPipeline, @unchecked Sendable {
    let recognizers: [SpeechRecognizer]
    let diarizer: SpeakerDiarizer?

    var stubbedResult: PipelineResult = PipelineResult(labeledWords: [], speakers: [], duration: 0)
    var shouldThrow = false
    var whileRunning: (() -> Void)?
    var runCallCount = 0

    init(recognizers: [SpeechRecognizer] = [], diarizer: SpeakerDiarizer? = nil) {
        self.recognizers = recognizers
        self.diarizer = diarizer
    }

    // swiftlint:disable async_without_await - mock conforming to TranscriptionPipeline protocol
    func run(
        m4aPath _: String,
        trackExtractor _: TrackExtracting,
        sttSampleRate _: Int,
        onProgress _: (@Sendable (PipelineProgress) -> Void)? = nil
    ) async throws -> PipelineResult {
        // swiftlint:enable async_without_await
        runCallCount += 1
        whileRunning?()
        if shouldThrow { throw MockTranscriptionError.transcribeFailed }
        return stubbedResult
    }
}
