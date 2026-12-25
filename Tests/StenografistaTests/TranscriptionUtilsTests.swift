import Foundation
@testable import Stenografista
import Testing

@Suite("TranscriptionUtils.filterEchoOverlap")
struct FilterEchoOverlapTests {
    // MARK: - Helpers

    private func word(_ text: String, start: Double, end: Double) -> TranscriptionWord {
        TranscriptionWord(text: text, startTime: start, endTime: end, confidence: nil)
    }

    // MARK: - Core behavior

    @Test func unknownWordOverlappingMicIsDropped() {
        let mic = [word("hello", start: 1.0, end: 2.0)]
        let system = [word("hello", start: 1.2, end: 1.8)]
        let labels = ["Unknown"]

        let result = TranscriptionUtils.filterEchoOverlap(
            micWords: mic, systemWords: system, systemSpeakerLabels: labels
        )

        #expect(result.words.isEmpty)
        #expect(result.labels.isEmpty)
    }

    @Test func namedSpeakerOverlappingMicIsKept() {
        let mic = [word("hello", start: 1.0, end: 2.0)]
        let system = [word("world", start: 1.2, end: 1.8)]
        let labels = ["S1"]

        let result = TranscriptionUtils.filterEchoOverlap(
            micWords: mic, systemWords: system, systemSpeakerLabels: labels
        )

        #expect(result.words.count == 1)
        #expect(result.words[0].text == "world")
        #expect(result.labels == ["S1"])
    }

    @Test func unknownWordNotOverlappingMicIsKept() {
        let mic = [word("hello", start: 1.0, end: 2.0)]
        let system = [word("later", start: 5.0, end: 6.0)]
        let labels = ["Unknown"]

        let result = TranscriptionUtils.filterEchoOverlap(
            micWords: mic, systemWords: system, systemSpeakerLabels: labels
        )

        #expect(result.words.count == 1)
        #expect(result.words[0].text == "later")
        #expect(result.labels == ["Unknown"])
    }

    // MARK: - Overlap boundary conditions

    @Test func wordsTouchingAtBoundaryDoNotOverlap() {
        let mic = [word("a", start: 1.0, end: 2.0)]
        let system = [word("b", start: 2.0, end: 3.0)]
        let labels = ["Unknown"]

        let result = TranscriptionUtils.filterEchoOverlap(
            micWords: mic, systemWords: system, systemSpeakerLabels: labels
        )

        #expect(result.words.count == 1)
        #expect(result.labels == ["Unknown"])
    }

    @Test func partialOverlapCausesDropForUnknown() {
        let mic = [word("a", start: 1.0, end: 3.0)]
        let system = [word("b", start: 2.5, end: 4.0)]
        let labels = ["Unknown"]

        let result = TranscriptionUtils.filterEchoOverlap(
            micWords: mic, systemWords: system, systemSpeakerLabels: labels
        )

        #expect(result.words.isEmpty)
    }

    // MARK: - Mixed system words

    @Test func mixedSystemWordsFilteredSelectively() {
        let mic = [word("hello", start: 1.0, end: 2.0)]
        let system = [
            word("echo", start: 1.2, end: 1.8),
            word("them", start: 3.0, end: 4.0),
            word("named", start: 1.5, end: 1.9)
        ]
        let labels = ["Unknown", "Unknown", "S1"]

        let result = TranscriptionUtils.filterEchoOverlap(
            micWords: mic, systemWords: system, systemSpeakerLabels: labels
        )

        #expect(result.words.count == 2)
        #expect(result.words[0].text == "them")
        #expect(result.words[1].text == "named")
        #expect(result.labels == ["Unknown", "S1"])
    }

    // MARK: - Labels stay in sync

    @Test func labelsArrayStaysInSyncWithWordsArray() {
        let mic = [word("a", start: 0.0, end: 1.0)]
        let system = [
            word("drop1", start: 0.1, end: 0.9),
            word("keep1", start: 2.0, end: 3.0),
            word("drop2", start: 0.3, end: 0.7),
            word("keep2", start: 4.0, end: 5.0)
        ]
        let labels = ["Unknown", "Unknown", "Unknown", "S2"]

        let result = TranscriptionUtils.filterEchoOverlap(
            micWords: mic, systemWords: system, systemSpeakerLabels: labels
        )

        #expect(result.words.count == result.labels.count)
        #expect(result.words.count == 2)
        #expect(result.words[0].text == "keep1")
        #expect(result.labels[0] == "Unknown")
        #expect(result.words[1].text == "keep2")
        #expect(result.labels[1] == "S2")
    }

    // MARK: - Empty inputs

    @Test func emptyMicAndSystemReturnsEmpty() {
        let result = TranscriptionUtils.filterEchoOverlap(
            micWords: [], systemWords: [], systemSpeakerLabels: []
        )

        #expect(result.words.isEmpty)
        #expect(result.labels.isEmpty)
    }

    @Test func emptyMicWordsPassesAllSystemThrough() {
        let system = [
            word("a", start: 1.0, end: 2.0),
            word("b", start: 3.0, end: 4.0)
        ]
        let labels = ["Unknown", "Unknown"]

        let result = TranscriptionUtils.filterEchoOverlap(
            micWords: [], systemWords: system, systemSpeakerLabels: labels
        )

        #expect(result.words.count == 2)
        #expect(result.labels == ["Unknown", "Unknown"])
    }

    @Test func emptySystemReturnsEmpty() {
        let mic = [word("hello", start: 0.0, end: 1.0)]

        let result = TranscriptionUtils.filterEchoOverlap(
            micWords: mic, systemWords: [], systemSpeakerLabels: []
        )

        #expect(result.words.isEmpty)
        #expect(result.labels.isEmpty)
    }
}

// MARK: - Silence-hallucination filter

@Suite("TranscriptionUtils.filterSilenceHallucinations")
struct SilenceHallucinationFilterTests {
    private static let sampleRate = 16000

    // MARK: - Helpers

    private func word(_ text: String, start: Double, end: Double) -> TranscriptionWord {
        TranscriptionWord(text: text, startTime: start, endTime: end, confidence: nil)
    }

    private func level(_ amplitude: Float, seconds: Double) -> [Float] {
        [Float](repeating: amplitude, count: Int(seconds * Double(Self.sampleRate)))
    }

    private func tone(_ amplitude: Float, seconds: Double) -> [Float] {
        let count = Int(seconds * Double(Self.sampleRate))
        let step = 2.0 * Double.pi * 220.0 / Double(Self.sampleRate)
        return (0..<count).map { i in
            amplitude * Float(sin(Double(i) * step))
        }
    }

    // MARK: - Core behavior

    @Test func wordsOverDigitalSilenceDropped_wordsOverToneKept() {
        let samples = tone(0.05, seconds: 2.0) + level(0.0, seconds: 1.0)
        let words = (0..<8).map { word("speech\($0)", start: Double($0) * 0.25, end: Double($0) * 0.25 + 0.2) }
            + [word("outro1", start: 2.2, end: 2.4), word("outro2", start: 2.5, end: 2.7)]

        let result = TranscriptionUtils.filterSilenceHallucinations(
            words: words, samples: samples, sampleRate: Self.sampleRate
        )

        #expect(result.count == 8)
        #expect(result.allSatisfy { $0.text.hasPrefix("speech") })
    }

    @Test func allSpeechTrackDropsNothing() {
        let samples = tone(0.05, seconds: 3.0)
        let words = [
            word("a", start: 0.2, end: 0.6),
            word("b", start: 1.0, end: 1.4),
            word("c", start: 2.1, end: 2.7)
        ]

        let result = TranscriptionUtils.filterSilenceHallucinations(
            words: words, samples: samples, sampleRate: Self.sampleRate
        )

        #expect(result.count == 3)
    }

    // MARK: - Guards against deleting real speech

    @Test func quietWordUnderTheFloorButInsideTheMarginIsKept() {
        let samples = tone(0.05, seconds: 2.4) + level(0.004, seconds: 0.3) + level(0.0025, seconds: 0.3)
        let words = (0..<4).map { word("loud\($0)", start: Double($0) * 0.5 + 0.2, end: Double($0) * 0.5 + 0.4) }
            + [word("quietest", start: 2.75, end: 2.95)]

        let result = TranscriptionUtils.filterSilenceHallucinations(
            words: words, samples: samples, sampleRate: Self.sampleRate
        )

        #expect(result.count == 5)
    }

    @Test func trackWhoseWordsAreMostlyUnderTheFloorIsLeftAlone() {
        let samples = tone(0.05, seconds: 0.3) + level(0.0001, seconds: 2.7)
        let words = [
            word("real", start: 0.05, end: 0.25),
            word("quiet1", start: 0.5, end: 0.7),
            word("quiet2", start: 1.0, end: 1.2),
            word("quiet3", start: 1.5, end: 1.7),
            word("quiet4", start: 2.0, end: 2.2)
        ]

        let result = TranscriptionUtils.filterSilenceHallucinations(
            words: words, samples: samples, sampleRate: Self.sampleRate
        )

        #expect(result.count == 5)
    }

    @Test func wordBeyondTrackEndIsKept() {
        let samples = tone(0.05, seconds: 1.0)
        let words = [word("trailing", start: 1.2, end: 1.6)]

        let result = TranscriptionUtils.filterSilenceHallucinations(
            words: words, samples: samples, sampleRate: Self.sampleRate
        )

        #expect(result.count == 1)
    }

    @Test func emptySamplesKeepAllWords() {
        let words = [word("a", start: 0.0, end: 1.0)]

        let result = TranscriptionUtils.filterSilenceHallucinations(
            words: words, samples: [], sampleRate: Self.sampleRate
        )

        #expect(result.count == 1)
    }

    @Test func emptyWordsReturnEmpty() {
        let result = TranscriptionUtils.filterSilenceHallucinations(
            words: [], samples: tone(0.05, seconds: 1.0), sampleRate: Self.sampleRate
        )

        #expect(result.isEmpty)
    }

    // MARK: - Short words whose time lies in the pause next to their sentence

    private func filtered(_ call: String, room: Float = 0) -> [TranscriptionWord] {
        let restOfTheCall = 20
        var words: [TranscriptionWord] = [], samples: [Float] = []
        for part in call.split(separator: " ") + ["|"] + [Substring](repeating: "word", count: restOfTheCall) {
            let start = Double(samples.count) / Double(Self.sampleRate)
            guard part != "|" else {
                samples += level(room, seconds: 1)
                continue
            }
            let isSilent = part.hasPrefix("(")
            samples += isSilent ? level(room, seconds: 0.3) : tone(0.05, seconds: 0.3)
            words.append(word(isSilent ? String(part.dropFirst().dropLast()) : String(part), start: start, end: (start + 0.3).rounded3()))
        }
        return TranscriptionUtils.filterSilenceHallucinations(words: words, samples: samples, sampleRate: Self.sampleRate)
            .dropLast(restOfTheCall)
    }

    @Test("A short word whose time lies in the pause stays, in brackets here", arguments: [
        "(A) small question first.",
        "We start. | (I) am not sure.",
        "We start. | (Is) Anna coming?",
        "I am not sure, (a) friend of mine saw her.",
        "В три часа (с) ней приедет коллега.",
        "Es una idea, (¿a) ti te gusta?",
        "Ya veo, (y) ¿esperamos?",
        "We meet (at) 5 today.",
        "We need | (a) new plan.",
        "A good idea, I like (it.)",
        "Es reicht (auch.) | Na gut.",
        "It works, (right?) Yes.",
        "Սա լավ (է։) Այո։"
    ])
    func shortWordStays(_ call: String) {
        let everyWord = call.replacing("| ", with: "").replacing("(", with: "").replacing(")", with: "")

        #expect(filtered(call).map(\.text).joined(separator: " ") == everyWord)
        #expect(filtered(call, room: 0.0003).map(\.text).joined(separator: " ") == everyWord)
    }

    @Test func shortWordTakesTheTimeOfItsNeighbour() {
        let result = filtered("(A) small one is (enough.)")

        #expect(result == [word("A small", start: 0.3, end: 0.6), word("one", start: 0.6, end: 0.9), word("is enough.", start: 0.9, end: 1.2)])
    }

    @Test("A silent word joins a neighbour less than half a second away", arguments: [(0.48, true), (0.5, false)])
    func silentWordJoinsOnlyCloseNeighbour(shift: Double, joins: Bool) {
        let samples = level(0, seconds: 2) + tone(0.05, seconds: 8) + level(0, seconds: 2)
        let heard = (0..<16).map { word("word", start: 2 + Double($0) * 0.5, end: 2.5 + Double($0) * 0.5) }
        let words = [word("A", start: 2 - shift, end: 2.1 - shift)] + heard + [word("too.", start: 10 + shift, end: 10.1 + shift)]

        let result = TranscriptionUtils.filterSilenceHallucinations(words: words, samples: samples, sampleRate: Self.sampleRate)

        #expect(result.count == heard.count)
        #expect(result.first?.text == (joins ? "A word" : "word"))
        #expect(result.last?.text == (joins ? "word too." : "word"))
    }

    @Test("Words over silence are dropped when speech follows at once", arguments: [
        ("Hello. | (Thank) (you.) Fine.", "Hello. Fine."),
        ("Hello. | (Субтитры) (сделал) (DimaTorzok) Fine.", "Hello. Fine."),
        ("Hello. | (you) Fine.", "Hello. Fine."),
        ("Hello. | (Thank) (you) for that.", "Hello. for that."),
        ("We wait, (Thank) (you.) Fine.", "We wait, Fine."),
        ("We wait, (Bye.) Fine.", "We wait, Fine."),
        ("We wait, | (you.) Fine.", "We wait, Fine."),
        ("We wait, | (you) so what", "We wait, so what"),
        ("We wait. (you.) Fine.", "We wait. Fine."),
        ("We wait. (Bye.) Fine.", "We wait. Fine."),
        ("We think (so) | Fine.", "We think Fine."),
        ("See you (later) Yes.", "See you Yes."),
        ("See you (later) ¿Vale?", "See you ¿Vale?"),
        ("Hello. (I) | am here.", "Hello. am here.")
    ])
    func inventedWordsBeforeSpeechAreDropped(_ call: String, _ expected: String) {
        #expect(filtered(call).map(\.text).joined(separator: " ") == expected)
    }

    // MARK: - Adaptive noise floor

    @Test func noiseFloorIsTenthPercentileOfFrameRMS() {
        let samples = level(0.004, seconds: 1.2) + level(0.006, seconds: 8.8)

        let floorRMS = TranscriptionUtils.noiseFloor(samples, sampleRate: Self.sampleRate)

        #expect(abs(floorRMS - 0.004) < 1e-4)
    }

    @Test func noiseFloorHasMinimumOfOneThousandth() {
        let floorRMS = TranscriptionUtils.noiseFloor(level(0.0, seconds: 2.0), sampleRate: Self.sampleRate)

        #expect(floorRMS == 0.001)
    }

    @Test func noiseFloorClampedAtSpeechLevel() {
        let floorRMS = TranscriptionUtils.noiseFloor(level(0.1, seconds: 2.0), sampleRate: Self.sampleRate)

        #expect(floorRMS == TranscriptionUtils.maxNoiseFloor)
    }

    @Test func noiseFloorOfEmptyTrackIsFallback() {
        #expect(TranscriptionUtils.noiseFloor([], sampleRate: Self.sampleRate) == 0.002)
    }
}
