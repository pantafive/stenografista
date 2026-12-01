@testable import Stenografista

final class MockSpeakerDiarizer: SpeakerDiarizer, @unchecked Sendable {
    var loadModelsCallCount = 0
    var diarizeCallCount = 0
    var shouldThrow = false
    var diarizeError: Error?
    var stubbedSegments: [DiarizationSegment] = []
    var maxSpeakers: Int?
    var callResults: [Result<[DiarizationSegment], Error>] = []
    var cancelOnCall: Int?

    // swiftlint:disable:next async_without_await - mock conforming to SpeakerDiarizer protocol
    func loadModels() async throws {
        loadModelsCallCount += 1
        if shouldThrow { throw MockTranscriptionError.loadFailed }
    }

    func unloadModels() { /* no-op */ }

    // swiftlint:disable:next async_without_await - mock conforming to SpeakerDiarizer protocol
    func diarize(_: [Float], sampleRate _: Int) async throws -> [DiarizationSegment] {
        diarizeCallCount += 1
        if cancelOnCall == diarizeCallCount { withUnsafeCurrentTask { $0?.cancel() } }
        if diarizeCallCount <= callResults.count { return try callResults[diarizeCallCount - 1].get() }
        if shouldThrow { throw MockTranscriptionError.transcribeFailed }
        if let diarizeError { throw diarizeError }
        return stubbedSegments
    }
}
