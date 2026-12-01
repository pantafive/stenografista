import AudioCommon
@testable import Stenografista
import Testing

@Suite("ForcedAligner")
struct ForcedAlignerTests {
    // MARK: - Chunking Logic

    @Test("splitIntoChunks splits at maxDuration boundary")
    func splitIntoChunks() {
        let aligner = ForcedAligner()
        let words = [
            TranscriptionWord(text: "hello", startTime: 0.0, endTime: 1.0),
            TranscriptionWord(text: "world", startTime: 1.0, endTime: 2.0),
            TranscriptionWord(text: "this", startTime: 100.0, endTime: 101.0),
            TranscriptionWord(text: "is", startTime: 101.0, endTime: 102.0),
            TranscriptionWord(text: "late", startTime: 250.0, endTime: 251.0)
        ]

        let chunks = aligner.splitIntoChunks(words: words, maxDuration: 150.0)
        #expect(chunks.count == 2)
        #expect(chunks[0].count == 4)
        #expect(chunks[1].count == 1)
    }

    @Test("splitIntoChunks keeps all words in one chunk when under limit")
    func splitIntoChunksSingleChunk() {
        let aligner = ForcedAligner()
        let words = [
            TranscriptionWord(text: "a", startTime: 0.0, endTime: 1.0),
            TranscriptionWord(text: "b", startTime: 1.0, endTime: 2.0),
            TranscriptionWord(text: "c", startTime: 2.0, endTime: 3.0)
        ]

        let chunks = aligner.splitIntoChunks(words: words, maxDuration: 300.0)
        #expect(chunks.count == 1)
        #expect(chunks[0].count == 3)
    }

    @Test("splitIntoChunks handles empty input")
    func splitIntoChunksEmpty() {
        let aligner = ForcedAligner()
        let chunks = aligner.splitIntoChunks(words: [], maxDuration: 300.0)
        #expect(chunks.isEmpty)
    }

    // MARK: - Language Mapping

    @Test("mapLanguageHint maps ISO codes to language names")
    func languageMapping() {
        #expect(ForcedAligner.mapLanguageHint("en") == "English")
        #expect(ForcedAligner.mapLanguageHint("ru") == "Russian")
        #expect(ForcedAligner.mapLanguageHint("zh") == "Chinese")
        #expect(ForcedAligner.mapLanguageHint("ja") == "Japanese")
        #expect(ForcedAligner.mapLanguageHint(nil) == "English")
        #expect(ForcedAligner.mapLanguageHint("unknown") == "English")
    }

    @Test("languageHint prefers the configured language over the detected one")
    func languageHintPrefersConfigured() {
        #expect(ForcedAligner.languageHint(configured: "ru", detected: "en") == "Russian")
        #expect(ForcedAligner.languageHint(configured: "en", detected: nil) == "English")
    }

    @Test("languageHint falls back to the detected language on Auto-detect")
    func languageHintUsesDetected() {
        #expect(ForcedAligner.languageHint(configured: nil, detected: "ru") == "Russian")
        #expect(ForcedAligner.languageHint(configured: nil, detected: nil) == "English")
    }

    // MARK: - Resampling

    @Test("resample changes sample count proportionally")
    func resampleBasic() {
        let input = [Float](repeating: 0.0, count: 16000)
        let output = ForcedAligner.resample(input, from: 16000, to: 24000)
        #expect(output.count == 24000)
    }

    @Test("resample preserves constant signal")
    func resampleConstant() {
        let input = [Float](repeating: 0.5, count: 1000)
        let output = ForcedAligner.resample(input, from: 16000, to: 24000)
        for sample in output {
            #expect(abs(sample - 0.5) < 0.001)
        }
    }

    @Test("resample is identity when sample rates match")
    func resampleIdentity() {
        let input: [Float] = [1.0, 2.0, 3.0, 4.0, 5.0]
        let output = ForcedAligner.resample(input, from: 16000, to: 16000)
        #expect(output == input)
    }

    // MARK: - Model State

    @Test("isLoaded returns false before loadModels")
    func notLoadedByDefault() {
        let aligner = ForcedAligner()
        #expect(!aligner.isLoaded)
    }

    @Test("align throws when models not loaded")
    func alignWithoutModels() async {
        let aligner = ForcedAligner()
        let words = [TranscriptionWord(text: "test", startTime: 0.0, endTime: 1.0)]
        do {
            _ = try await aligner.align(words: words, audioSamples: [0.0], sttSampleRate: 16000)
            Issue.record("Expected ForcedAlignerError.modelsNotLoaded")
        } catch {
            #expect(error is ForcedAlignerError)
        }
    }

    @Test("align returns empty array for empty input")
    func alignEmptyWords() async throws {
        let aligner = ForcedAligner()
        let result = try await aligner.align(words: [], audioSamples: [0.0], sttSampleRate: 16000)
        #expect(result.isEmpty)
    }

    // MARK: - Levenshtein Distance

    @Test("levenshtein: identical strings have distance 0")
    func levenshteinIdentical() {
        #expect(ForcedAligner.levenshtein("hello", "hello") == 0)
        #expect(ForcedAligner.levenshtein("", "") == 0)
    }

    @Test("levenshtein: single edit distance")
    func levenshteinSingleEdit() {
        #expect(ForcedAligner.levenshtein("cat", "car") == 1)
        #expect(ForcedAligner.levenshtein("cat", "cats") == 1)
        #expect(ForcedAligner.levenshtein("cats", "cat") == 1)
    }

    @Test("levenshtein: ё→е variation in Russian")
    func levenshteinYoToE() {
        #expect(ForcedAligner.levenshtein("ещё", "еще") == 1)
    }

    @Test("levenshtein: empty vs non-empty")
    func levenshteinEmpty() {
        #expect(ForcedAligner.levenshtein("", "abc") == 3)
        #expect(ForcedAligner.levenshtein("abc", "") == 3)
    }

    // MARK: - Common Prefix Length

    @Test("commonPrefixLength: identical strings")
    func commonPrefixIdentical() {
        #expect(ForcedAligner.commonPrefixLength("hello", "hello") == 5)
    }

    @Test("commonPrefixLength: shared prefix")
    func commonPrefixShared() {
        #expect(ForcedAligner.commonPrefixLength("автоматизированный", "автоматизация") == 9)
    }

    @Test("commonPrefixLength: no common prefix")
    func commonPrefixNone() {
        #expect(ForcedAligner.commonPrefixLength("abc", "xyz") == 0)
    }

    @Test("commonPrefixLength: empty string")
    func commonPrefixEmpty() {
        #expect(ForcedAligner.commonPrefixLength("", "hello") == 0)
        #expect(ForcedAligner.commonPrefixLength("hello", "") == 0)
    }

    // MARK: - wordsMatch Predicate

    @Test("wordsMatch: exact match always works")
    func wordsMatchExact() {
        #expect(ForcedAligner.wordsMatch("hello", "hello"))
        #expect(ForcedAligner.wordsMatch("а", "а"))
    }

    @Test("wordsMatch: rejects short-word fuzzy (prevents от/который false match)")
    func wordsMatchRejectsShortFuzzy() {
        #expect(!ForcedAligner.wordsMatch("от", "который"))
        #expect(!ForcedAligner.wordsMatch("во", "восемь"))
        #expect(!ForcedAligner.wordsMatch("на", "начало"))
        #expect(!ForcedAligner.wordsMatch("по", "после"))
    }

    @Test("wordsMatch: Levenshtein ≤ 1 for words ≥ 5 chars")
    func wordsMatchLevenshtein() {
        #expect(ForcedAligner.wordsMatch("hello", "hallo"))
        #expect(ForcedAligner.wordsMatch("привет", "привед"))
        #expect(!ForcedAligner.wordsMatch("test", "tset"))
    }

    @Test("wordsMatch: common prefix ≥ 4 for words ≥ 6 chars (Russian morphology)")
    func wordsMatchPrefix() {
        #expect(ForcedAligner.wordsMatch("работать", "работал"))
        #expect(ForcedAligner.wordsMatch("маленький", "маленькая"))
    }

    @Test("wordsMatch: rejects words below length thresholds")
    func wordsMatchRejectsShort() {
        #expect(!ForcedAligner.wordsMatch("abc", "abd"))
        #expect(!ForcedAligner.wordsMatch("abcde", "abxyz"))
    }

    // MARK: - matchByText Full Integration

    @Test("matchByText: perfect alignment with window 10")
    func matchByTextPerfect() {
        let aligner = ForcedAligner()
        let original = [
            TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5),
            TranscriptionWord(text: "world", startTime: 0.5, endTime: 1.0)
        ]
        let aligned = [
            AlignedWord(text: "hello", startTime: 0.1, endTime: 0.4),
            AlignedWord(text: "world", startTime: 0.5, endTime: 0.9)
        ]
        let result = aligner.matchByText(original: original, aligned: aligned, audioOffset: 0.0)
        #expect(result.count == 2)
        #expect(abs(result[0].startTime - 0.1) < 0.001)
        #expect(abs(result[1].startTime - 0.5) < 0.001)
    }

    @Test("matchByText: concatenation matching for BPE splits")
    func matchByTextConcatenation() {
        let aligner = ForcedAligner()
        let original = [
            TranscriptionWord(text: "чатбота", startTime: 0.0, endTime: 1.0),
            TranscriptionWord(text: "работает", startTime: 1.0, endTime: 2.0)
        ]
        let aligned = [
            AlignedWord(text: "чат", startTime: 0.1, endTime: 0.3),
            AlignedWord(text: "бота", startTime: 0.3, endTime: 0.8),
            AlignedWord(text: "работает", startTime: 1.1, endTime: 1.9)
        ]
        let result = aligner.matchByText(original: original, aligned: aligned, audioOffset: 0.0)
        #expect(result.count == 2)
        #expect(abs(result[0].startTime - 0.1) < 0.001)
        #expect(abs(result[0].endTime - 0.8) < 0.001)
        #expect(abs(result[1].startTime - 1.1) < 0.001)
    }

    @Test("matchByText: interpolation for unmatched words")
    func matchByTextInterpolation() {
        let aligner = ForcedAligner()
        let original = [
            TranscriptionWord(text: "hello", startTime: 0.0, endTime: 0.5),
            TranscriptionWord(text: "xyz", startTime: 0.5, endTime: 0.5),
            TranscriptionWord(text: "world", startTime: 1.0, endTime: 1.5)
        ]
        let aligned = [
            AlignedWord(text: "hello", startTime: 0.1, endTime: 0.4),
            AlignedWord(text: "world", startTime: 0.8, endTime: 1.2)
        ]
        let result = aligner.matchByText(original: original, aligned: aligned, audioOffset: 0.0)
        #expect(result.count == 3)
        #expect(result[1].startTime >= 0.4 - 0.001)
        #expect(result[1].endTime <= 0.8 + 0.001)
        #expect(result[1].endTime > result[1].startTime)
    }

    @Test("matchByText: 50% guard returns originals on bad match")
    func matchByTextGuard() {
        let aligner = ForcedAligner()
        let original = [
            TranscriptionWord(text: "hello", startTime: 0.0, endTime: 0.5),
            TranscriptionWord(text: "completely", startTime: 0.5, endTime: 1.0),
            TranscriptionWord(text: "different", startTime: 1.0, endTime: 1.5),
            TranscriptionWord(text: "words", startTime: 1.5, endTime: 2.0)
        ]
        let aligned = [
            AlignedWord(text: "hello", startTime: 0.1, endTime: 0.4),
            AlignedWord(text: "абсолютно", startTime: 0.5, endTime: 0.9),
            AlignedWord(text: "другие", startTime: 1.0, endTime: 1.4),
            AlignedWord(text: "слова", startTime: 1.5, endTime: 1.9)
        ]
        let result = aligner.matchByText(original: original, aligned: aligned, audioOffset: 0.0)
        #expect(result.count == 4)
        #expect(result[0].startTime == 0.0)
        #expect(result[1].startTime == 0.5)
    }

    @Test("matchByText: monotonicity enforced")
    func matchByTextMonotonicity() {
        let aligner = ForcedAligner()
        let original = [
            TranscriptionWord(text: "word1", startTime: 0.0, endTime: 0.5),
            TranscriptionWord(text: "word2", startTime: 0.5, endTime: 1.0)
        ]
        let aligned = [
            AlignedWord(text: "word1", startTime: 0.5, endTime: 0.6),
            AlignedWord(text: "word2", startTime: 0.1, endTime: 0.2)
        ]
        let result = aligner.matchByText(original: original, aligned: aligned, audioOffset: 0.0)
        #expect(result.count == 2)
        #expect(result[1].startTime >= result[0].startTime)
    }

    @Test("matchByText: 40ms minimum duration enforced")
    func matchByTextMinDuration() {
        let aligner = ForcedAligner()
        let original = [
            TranscriptionWord(text: "tiny", startTime: 0.0, endTime: 0.01)
        ]
        let aligned = [
            AlignedWord(text: "tiny", startTime: 0.0, endTime: 0.01)
        ]
        let result = aligner.matchByText(original: original, aligned: aligned, audioOffset: 0.0)
        #expect(result.count == 1)
        let duration = result[0].endTime - result[0].startTime
        #expect(duration >= 0.04 - 0.001)
    }
}
