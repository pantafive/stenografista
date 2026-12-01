@testable import Stenografista
import Testing
import WhisperKit

@Suite("WhisperKit language")
struct WhisperKitLanguageTests {
    typealias Recognizer = WhisperKitSpeechRecognizer
    typealias Window = WhisperKitSpeechRecognizer.LanguageWindow

    // MARK: - Decoding Options

    @Test("Auto-detect turns detection on and leaves the language unset")
    func autoDetectEnablesDetection() {
        let options = Recognizer.makeDecodingOptions(language: nil)

        #expect(options.detectLanguage)
        #expect(options.language == nil)
        #expect(options.usePrefillPrompt)
    }

    @Test("A configured language is passed through with detection off")
    func configuredLanguageSkipsDetection() {
        let options = Recognizer.makeDecodingOptions(language: "ru")

        #expect(options.language == "ru")
        #expect(!options.detectLanguage)
        #expect(options.usePrefillPrompt)
    }

    @Test("Fallbacks, thresholds and chunking are unchanged by the language setting")
    func decodingOptionsAreOtherwiseUnchanged() {
        let languages: [String?] = [nil, "ru"]
        for language in languages {
            let options = Recognizer.makeDecodingOptions(language: language)

            #expect(options.task.description == "transcribe")
            #expect(!options.verbose)
            #expect(options.wordTimestamps)
            #expect(options.chunkingStrategy?.rawValue == "vad")
            #expect(options.temperatureFallbackCount == 0)
            #expect(options.compressionRatioThreshold == nil)
            #expect(options.logProbThreshold == nil)
            #expect(options.noSpeechThreshold == nil)
            #expect(options.firstTokenLogProbThreshold == -1.5)
        }
    }

    // MARK: - Recording-Level Vote

    @Test("The language with the most speech wins, not the one with the most windows")
    func longestSpeechWins() {
        let vote = Recognizer.majorityLanguage(across: [
            Window(language: "en", duration: 3),
            Window(language: "ru", duration: 40),
            Window(language: "en", duration: 4),
            Window(language: "ru", duration: 35)
        ])

        #expect(vote.language == "ru")
        #expect(vote.tallies.count == 2)
        #expect(vote.tallies.first == Recognizer.LanguageTally(language: "ru", windows: 2, seconds: 75))
        #expect(vote.tallies.last == Recognizer.LanguageTally(language: "en", windows: 2, seconds: 7))
    }

    @Test("A single window decides the recording")
    func singleWindow() {
        let vote = Recognizer.majorityLanguage(across: [Window(language: "de", duration: 12)])

        #expect(vote.language == "de")
        #expect(vote.tallies == [Recognizer.LanguageTally(language: "de", windows: 1, seconds: 12)])
    }

    @Test("Windows without a language do not vote")
    func nilLanguagesIgnored() {
        let vote = Recognizer.majorityLanguage(across: [
            Window(language: nil, duration: 900),
            Window(language: "", duration: 900),
            Window(language: "ru", duration: 5)
        ])

        #expect(vote.language == "ru")
        #expect(vote.tallies.count == 1)
    }

    @Test("Silent windows do not vote")
    func zeroDurationWindowsIgnored() {
        let vote = Recognizer.majorityLanguage(across: [
            Window(language: "en", duration: 0),
            Window(language: "en", duration: 0),
            Window(language: "ru", duration: 1.5)
        ])

        #expect(vote.language == "ru")
        #expect(vote.tallies == [Recognizer.LanguageTally(language: "ru", windows: 1, seconds: 1.5)])
    }

    @Test("Equal speech is broken by window count")
    func tieBrokenByWindowCount() {
        let vote = Recognizer.majorityLanguage(across: [
            Window(language: "en", duration: 10),
            Window(language: "ru", duration: 5),
            Window(language: "ru", duration: 5)
        ])

        #expect(vote.language == "ru")
    }

    @Test("A full tie keeps the language seen first")
    func fullTieKeepsFirstSeen() {
        let vote = Recognizer.majorityLanguage(across: [
            Window(language: "en", duration: 10),
            Window(language: "ru", duration: 10)
        ])

        #expect(vote.language == "en")
        #expect(vote.tallies.map(\.language) == ["en", "ru"])
    }

    @Test("No windows means no detected language")
    func emptyVote() {
        #expect(Recognizer.majorityLanguage(across: []).language == nil)
        #expect(Recognizer.majorityLanguage(across: []).tallies.isEmpty)
    }
}

@Suite("WhisperKit chunk retries")
struct WhisperKitChunkRetryTests {
    private typealias Recognizer = WhisperKitSpeechRecognizer

    private enum ChunkError: Error {
        case decodeFailed
    }

    private static let failedPositions = [0, 5, 12]

    private static func firstPass() -> [Result<Int, any Error>] {
        (0..<20).map { index in
            failedPositions.contains(index) ? .failure(ChunkError.decodeFailed) : .success(index)
        }
    }

    @Test("Every failed chunk is found, in order")
    func failedIndicesFindsEveryFailure() {
        #expect(Recognizer.failedIndices(in: Self.firstPass()) == Self.failedPositions)
        #expect(Recognizer.failedIndices(in: [Result<Int, any Error>]()).isEmpty)
    }

    @Test("A retried chunk replaces its own position and shifts nothing")
    func retryGoesBackAtItsOwnIndex() {
        var results = Self.firstPass()
        for index in Self.failedPositions {
            results = Recognizer.replacing(results, at: index, with: .success(1000 + index))
        }

        #expect(results.count == 20)
        #expect(Recognizer.failedIndices(in: results).isEmpty)
        for (index, result) in results.enumerated() {
            let expected = Self.failedPositions.contains(index) ? 1000 + index : index
            #expect((try? result.get()) == expected)
        }
    }

    @Test("An out-of-range index leaves the results untouched")
    func replacingIgnoresAnIndexOutsideTheResults() {
        let results = Recognizer.replacing(Self.firstPass(), at: 99, with: .success(7))
        #expect(results.count == 20)
        #expect(Recognizer.failedIndices(in: results) == Self.failedPositions)
    }
}
