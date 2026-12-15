import Foundation
@testable import Stenografista

final class MockSpeechRecognizer: SpeechRecognizer, @unchecked Sendable {
    var loadModelsCallCount = 0
    var transcribeCallCount = 0
    var shouldThrow = false
    var stubbedWords: [TranscriptionWord] = []
    var receivedSpeechRanges: [[Range<TimeInterval>]?] = []

    var callResults: [[TranscriptionWord]]?
    private var callIndex = 0

    // swiftlint:disable:next async_without_await - mock conforming to SpeechRecognizer protocol
    func loadModels() async throws {
        loadModelsCallCount += 1
        if shouldThrow { throw MockTranscriptionError.loadFailed }
    }

    func unloadModels() { /* no-op */ }

    func transcribe(
        _ samples: [Float], sampleRate: Int, speechRanges: [Range<TimeInterval>]?
    ) async throws -> [TranscriptionWord] {
        receivedSpeechRanges.append(speechRanges)
        return try await transcribe(samples, sampleRate: sampleRate)
    }

    // swiftlint:disable:next async_without_await - mock conforming to SpeechRecognizer protocol
    func transcribe(_: [Float], sampleRate _: Int) async throws -> [TranscriptionWord] {
        transcribeCallCount += 1
        if shouldThrow { throw MockTranscriptionError.transcribeFailed }

        if let results = callResults, callIndex < results.count {
            let result = results[callIndex]
            callIndex += 1
            return result
        }

        return stubbedWords
    }
}

enum MockTranscriptionError: Error {
    case loadFailed
    case transcribeFailed
    case extractFailed
}
