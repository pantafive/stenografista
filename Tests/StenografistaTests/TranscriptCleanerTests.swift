import Foundation
@testable import Stenografista
import Testing

// MARK: - TranscriptCleaner Tests

@Suite("TranscriptCleaner")
struct TranscriptCleanerTests {
    // MARK: - Helpers

    func words(_ texts: [String]) -> [TranscriptionWord] {
        texts.enumerated().map { i, text in
            TranscriptionWord(text: text, startTime: Double(i) * 0.5, endTime: Double(i) * 0.5 + 0.4)
        }
    }

    func texts(_ words: [TranscriptionWord]) -> [String] {
        words.map(\.text)
    }

    // MARK: - Empty / trivial input

    @Test func emptyInput_returnsEmpty() {
        let result = TranscriptCleaner.clean([])
        #expect(result.isEmpty)
    }

    @Test func singleWord_unchanged() {
        let input = words(["Hello"])
        let result = TranscriptCleaner.clean(input)
        #expect(texts(result) == ["Hello"])
    }

    @Test func normalText_noFalsePositives() {
        let input = words(["The", "quick", "brown", "fox", "jumps", "over", "the", "lazy", "dog"])
        let result = TranscriptCleaner.clean(input)
        #expect(result.count == input.count)
    }

    // MARK: - Step 1: Consecutive duplicate word removal

    @Test func tripleDuplicate_collapsedToOne() {
        let input = words(["Hello", "Hello", "Hello", "world"])
        let result = TranscriptCleaner.clean(input)
        #expect(texts(result) == ["Hello", "world"])
    }

    @Test func quadrupleDuplicate_collapsedToOne() {
        let input = words(["yes", "yes", "yes", "yes", "I", "agree"])
        let result = TranscriptCleaner.clean(input)
        #expect(texts(result) == ["yes", "I", "agree"])
    }

    @Test func naturalDouble_preserved() {
        let input = words(["very", "very", "important"])
        let result = TranscriptCleaner.clean(input)
        #expect(texts(result) == ["very", "very", "important"])
    }

    @Test func naturalDouble_noNoPreserved() {
        let input = words(["no", "no", "that", "is", "wrong"])
        let result = TranscriptCleaner.clean(input)
        #expect(texts(result) == ["no", "no", "that", "is", "wrong"])
    }

    @Test func caseInsensitiveDuplicateDetection() {
        let input = words(["Hello", "hello", "HELLO", "world"])
        let result = TranscriptCleaner.clean(input)
        #expect(texts(result) == ["Hello", "world"])
    }

    @Test func casePreservedAfterCollapse() {
        let input = words(["Hello", "hello", "hello", "world"])
        let result = TranscriptCleaner.clean(input)
        #expect(result.first?.text == "Hello")
    }

    @Test func tripleAtEnd_collapsedToOne() {
        let input = words(["I", "am", "done", "done", "done"])
        let result = TranscriptCleaner.clean(input)
        #expect(texts(result) == ["I", "am", "done"])
    }

    @Test func multipleRunsInSentence() {
        let input = words(["So", "um", "um", "um", "anyway", "bye", "bye", "bye"])
        let result = TranscriptCleaner.clean(input)
        #expect(texts(result) == ["So", "um", "anyway", "bye"])
    }

    // MARK: - Step 2: Repeated phrase removal

    @Test func twoPhraseThreeReps_collapsedToOne() {
        let input = words(["thank", "you", "thank", "you", "thank", "you"])
        let result = TranscriptCleaner.clean(input)
        #expect(texts(result) == ["thank", "you"])
    }

    @Test func threePhraseThreeReps_collapsedToOne() {
        let input = words(["I", "love", "you", "I", "love", "you", "I", "love", "you", "okay"])
        let result = TranscriptCleaner.clean(input)
        #expect(texts(result) == ["I", "love", "you", "okay"])
    }

    @Test func twoPhraseDoubleRep_preserved() {
        let input = words(["thank", "you", "thank", "you", "goodbye"])
        let result = TranscriptCleaner.clean(input)
        #expect(texts(result) == ["thank", "you", "thank", "you", "goodbye"])
    }

    @Test func phraseCaseInsensitiveMatch() {
        let input = words(["Good", "day", "good", "day", "good", "day"])
        let result = TranscriptCleaner.clean(input)
        #expect(result.count == 2)
        #expect(result[0].text == "Good")
        #expect(result[1].text == "day")
    }

    // MARK: - Step 3: High-repetition segment filtering

    @Test func hallucinationLoop_heavilyRepeated_cleaned() {
        let loopWords = ["the", "the", "the", "the", "the",
                         "the", "the", "the", "the", "the",
                         "the", "the", "the", "the", "the",
                         "the", "the", "the", "the", "the"]
        let input = words(loopWords)
        let result = TranscriptCleaner.clean(input)
        #expect(result.count < input.count)
    }

    @Test func lowRepetitionSegment_notFiltered() {
        let input = words(["I", "went", "to", "the", "store", "and", "bought", "some",
                           "milk", "eggs", "bread", "butter", "and", "coffee"])
        let result = TranscriptCleaner.clean(input)
        #expect(result.count >= 12)
    }

    // MARK: - Step 4: Hallucination pattern removal

    @Test func bracketedApplause_removed() {
        let input = words(["Great", "job", "[applause]", "thank", "you"])
        let result = TranscriptCleaner.clean(input)
        #expect(!texts(result).contains("[applause]"))
    }

    @Test func bracketedMusic_removed() {
        let input = words(["[music]", "Hello", "everyone"])
        let result = TranscriptCleaner.clean(input)
        #expect(!texts(result).contains("[music]"))
        #expect(texts(result).contains("Hello"))
    }

    @Test func bracketedLaughter_removed() {
        let input = words(["That", "was", "funny", "[laughter]", "right"])
        let result = TranscriptCleaner.clean(input)
        #expect(!texts(result).contains("[laughter]"))
    }

    @Test func parenthesizedApplause_removed() {
        let input = words(["(applause)", "Thank", "you"])
        let result = TranscriptCleaner.clean(input)
        #expect(!texts(result).contains("(applause)"))
        #expect(texts(result).contains("Thank"))
    }

    @Test func normalBracketedContent_notRemoved() {
        let input = words(["[This is a very long bracketed token that exceeds the limit here]", "Hello"])
        let result = TranscriptCleaner.clean(input)
        #expect(texts(result).contains("Hello"))
    }

    // MARK: - Timestamp preservation

    @Test func timestamps_preservedAfterCleaning() {
        let input = [
            TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5),
            TranscriptionWord(text: "Hello", startTime: 0.5, endTime: 1.0),
            TranscriptionWord(text: "Hello", startTime: 1.0, endTime: 1.5),
            TranscriptionWord(text: "world", startTime: 1.5, endTime: 2.0)
        ]
        let result = TranscriptCleaner.clean(input)
        #expect(result.count == 2)
        #expect(result[0].startTime == 0.0)
        #expect(result[0].endTime == 0.5)
        #expect(result[1].text == "world")
        #expect(result[1].startTime == 1.5)
    }

    // MARK: - Stats logging

    @Test func cleanWithStats_countsCorrectly() {
        let input = words(["hello", "hello", "hello", "[applause]", "world"])
        let (result, stats) = TranscriptCleaner.cleanWithStats(input)
        #expect(result.count < input.count)
        #expect(stats.repetitions >= 2)
        #expect(stats.hallucinations >= 1)
    }

    @Test func cleanWithStats_emptyInput_zeroStats() {
        let (result, stats) = TranscriptCleaner.cleanWithStats([])
        #expect(result.isEmpty)
        #expect(stats.total == 0)
    }

    // MARK: - Real Whisper artifact scenarios

    @Test func whisperEndOfAudioLoop_cleaned() {
        let input = words(["The", "meeting", "is", "over",
                           "Thank", "you", "Thank", "you", "Thank", "you",
                           "Thank", "you", "Thank", "you"])
        let result = TranscriptCleaner.clean(input)
        let thanksCount = texts(result).filter { $0.lowercased() == "thank" }.count
        #expect(thanksCount <= 2)
    }

    @Test func whisperUmUmUm_cleaned() {
        let input = words(["So", "um", "um", "um", "um", "um", "I", "think"])
        let result = TranscriptCleaner.clean(input)
        let umCount = texts(result).filter { $0 == "um" }.count
        #expect(umCount <= 1)
        #expect(texts(result).contains("So"))
        #expect(texts(result).contains("I"))
        #expect(texts(result).contains("think"))
    }
}
