import Foundation
@testable import Stenografista
import Testing

// MARK: - MergedTrackPipeline Tests

@Test(.timeLimit(.minutes(1))) func mergedPipeline_singleSTTPass_attributesBySpeaker() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()

    extractor.stubbedTracks = [
        0: [Float](repeating: 0.1, count: 16000),
        1: generateMicWithSpeech(sampleRate: 16000, duration: 1.0, speechRanges: [(0.0, 0.5)])
    ]

    recognizer.callResults = [
        [
            TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.4),
            TranscriptionWord(text: "Hi", startTime: 0.6, endTime: 0.9)
        ]
    ]

    let pipeline = MergedTrackPipeline(speechRecognizer: recognizer, micEnergyThreshold: 0.005)

    let result = try await pipeline.run(
        m4aPath: "/tmp/test_merged.m4a", trackExtractor: extractor, sttSampleRate: 16000
    )

    #expect(result.labeledWords.count == 2)
    #expect(result.labeledWords[0].speaker == "You")
    #expect(result.labeledWords[0].word.text == "Hello")
    #expect(result.labeledWords[1].speaker == "Unknown")
    #expect(result.labeledWords[1].word.text == "Hi")

    #expect(recognizer.transcribeCallCount == 1)
}

@Test(.timeLimit(.minutes(1))) func mergedPipeline_silentMix_returnsEmpty() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()

    extractor.stubbedTracks = [
        0: [Float](repeating: 0.0, count: 16000),
        1: [Float](repeating: 0.0, count: 16000)
    ]

    let pipeline = MergedTrackPipeline(speechRecognizer: recognizer)

    let result = try await pipeline.run(
        m4aPath: "/tmp/test_merged.m4a", trackExtractor: extractor, sttSampleRate: 16000
    )

    #expect(result.labeledWords.isEmpty)
    #expect(result.speakers.isEmpty)
    #expect(recognizer.transcribeCallCount == 0)
}

@Test(.timeLimit(.minutes(1))) func mergedPipeline_noMicAudio_allUnknown() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()

    extractor.stubbedTracks = [
        0: [Float](repeating: 0.1, count: 16000),
        1: []
    ]

    recognizer.callResults = [
        [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)]
    ]

    let pipeline = MergedTrackPipeline(speechRecognizer: recognizer)

    let result = try await pipeline.run(
        m4aPath: "/tmp/test_merged.m4a", trackExtractor: extractor, sttSampleRate: 16000
    )

    #expect(result.labeledWords.count == 1)
    #expect(result.labeledWords[0].speaker == "Unknown")
    #expect(result.speakers == ["Unknown"])
}

@Test(.timeLimit(.minutes(1))) func mergedPipeline_withDiarization_relabelsSystemSpeakers() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()
    let diarizer = MockSpeakerDiarizer()

    extractor.stubbedTracks = [
        0: [Float](repeating: 0.1, count: 48000),
        1: generateMicWithSpeech(sampleRate: 16000, duration: 3.0, speechRanges: [(0.0, 0.5)]),
        2: generateMicWithSpeech(sampleRate: 16000, duration: 3.0, speechRanges: [(0.5, 1.5), (1.8, 2.6)])
    ]

    recognizer.callResults = [
        [
            TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.4),
            TranscriptionWord(text: "Hi", startTime: 0.6, endTime: 1.0),
            TranscriptionWord(text: "Bye", startTime: 2.0, endTime: 2.5)
        ]
    ]

    diarizer.stubbedSegments = [
        DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.5, endTime: 1.5),
        DiarizationSegment(speakerId: "SPEAKER_01", startTime: 1.8, endTime: 2.6)
    ]

    let pipeline = MergedTrackPipeline(
        speechRecognizer: recognizer,
        speakerDiarizer: diarizer,
        micEnergyThreshold: 0.005
    )

    let result = try await pipeline.run(
        m4aPath: "/tmp/test_merged.m4a", trackExtractor: extractor, sttSampleRate: 16000
    )

    #expect(result.labeledWords.count == 3)
    #expect(result.labeledWords[0].speaker == "You")
    #expect(result.labeledWords[1].speaker == "S1")
    #expect(result.labeledWords[2].speaker == "S2")
    #expect(diarizer.diarizeCallCount == 1)
}

private func diarizedMergedFixture() -> (MockSpeechRecognizer, MockTrackExtractor, MockSpeakerDiarizer) {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()
    let diarizer = MockSpeakerDiarizer()
    extractor.stubbedTracks = [
        0: [Float](repeating: 0.1, count: 48000),
        1: generateMicWithSpeech(sampleRate: 16000, duration: 3.0, speechRanges: [(0.0, 0.5)]),
        2: generateMicWithSpeech(sampleRate: 16000, duration: 3.0, speechRanges: [(0.5, 1.5), (1.8, 2.6)])
    ]
    recognizer.callResults = [[
        TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.4),
        TranscriptionWord(text: "Hi", startTime: 0.6, endTime: 1.0),
        TranscriptionWord(text: "Bye", startTime: 2.0, endTime: 2.5)
    ]]
    diarizer.stubbedSegments = [
        DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.5, endTime: 1.5),
        DiarizationSegment(speakerId: "SPEAKER_01", startTime: 1.8, endTime: 2.6)
    ]
    return (recognizer, extractor, diarizer)
}

@Test(.timeLimit(.minutes(1))) func mergedPipeline_runIsTranscribeThenDiarize() async throws {
    let (recognizer, extractor, diarizer) = diarizedMergedFixture()
    let whole = try await MergedTrackPipeline(
        speechRecognizer: recognizer, speakerDiarizer: diarizer, micEnergyThreshold: 0.005
    ).run(m4aPath: "/tmp/test_merged.m4a", trackExtractor: extractor, sttSampleRate: 16000)

    let (recognizer2, extractor2, _) = diarizedMergedFixture()
    let (attribution, input) = try await MergedTrackPipeline(speechRecognizer: recognizer2, micEnergyThreshold: 0.005)
        .transcribeAndAttribute(m4aPath: "/tmp/test_merged.m4a", trackExtractor: extractor2, sttSampleRate: 16000)
    let stored = try JSONDecoder().decode(
        MergedTrackPipeline.Attribution.self, from: JSONEncoder().encode(attribution)
    )
    let (failing, _, diarizer3) = diarizedMergedFixture()
    failing.shouldThrow = true
    let stepped = try await MergedTrackPipeline(
        speechRecognizer: failing, speakerDiarizer: diarizer3, micEnergyThreshold: 0.005
    ).diarizeAndLabel(stored, input: input, sttSampleRate: 16000)

    #expect(stepped.labeledWords.map(\.speaker) == whole.labeledWords.map(\.speaker))
    #expect(stepped.labeledWords.map(\.word) == whole.labeledWords.map(\.word))
    #expect(stepped.speakers == whole.speakers)
    #expect(stepped.duration == whole.duration)
    #expect(whole.labeledWords.map(\.speaker) == ["You", "S1", "S2"])
    #expect(failing.transcribeCallCount == 0)
    #expect(diarizer3.diarizeCallCount == 1)
}

@Test(.timeLimit(.minutes(1))) func attributeSpeakers_zeroDurationWords_usesWindowRMS() {
    let pipeline = MergedTrackPipeline(
        speechRecognizer: MockSpeechRecognizer(),
        micEnergyThreshold: 0.01
    )
    let sampleRate = 16000

    let micSamples = generateMicWithSpeech(
        sampleRate: sampleRate, duration: 2.0, speechRanges: [(0.4, 0.9)]
    )
    let systemSamples = [Float](repeating: 0.0, count: 2 * sampleRate)

    let words: [TranscriptionWord] = [
        TranscriptionWord(text: "завтра", startTime: 0.40, endTime: 0.64),
        TranscriptionWord(text: "обсудим", startTime: 0.70, endTime: 0.70),
        TranscriptionWord(text: "этот", startTime: 0.75, endTime: 0.75),
        TranscriptionWord(text: "план", startTime: 0.80, endTime: 0.88)
    ]

    let (labeled, debug) = pipeline.attributeSpeakers(
        words: words, micSamples: micSamples, systemSamples: systemSamples, sampleRate: sampleRate
    )

    #expect(labeled[0].speaker == "You")
    #expect(labeled[1].speaker == "You", "zero-duration word uses 80ms window, which lands on mic speech")
    #expect(labeled[2].speaker == "You", "zero-duration word uses 80ms window, which lands on mic speech")
    #expect(labeled[3].speaker == "You")

    #expect(debug[1].reason == "mic_only", "zero-dur word with silent system and active mic → mic_only")
    #expect(debug[2].reason == "mic_only", "zero-dur word with silent system and active mic → mic_only")
}

// MARK: - Silence filter

@Suite("Silence filter of the merged track")
struct MergedTrackSilenceFilterTests {
    private func spoken(
        _ words: [TranscriptionWord], mic: [(Double, Double)], system: [(Double, Double)], diarizer: SpeakerDiarizer? = nil
    ) async throws -> [String] {
        let recognizer = MockSpeechRecognizer()
        recognizer.stubbedWords = words
        let extractor = MockTrackExtractor()
        extractor.stubbedTracks = [
            0: generateMicWithSpeech(sampleRate: 16000, duration: 10, speechRanges: mic + system),
            1: generateMicWithSpeech(sampleRate: 16000, duration: 10, speechRanges: mic),
            2: generateMicWithSpeech(sampleRate: 16000, duration: 10, speechRanges: system)
        ]
        let result = try await MergedTrackPipeline(speechRecognizer: recognizer, speakerDiarizer: diarizer)
            .run(m4aPath: "/tmp/test_merged.m4a", trackExtractor: extractor, sttSampleRate: 16000)
        return Transcriber.groupIntoSegments(result.labeledWords).map { "\($0.speaker): \($0.text)" }
    }

    private func phrase(_ parts: (String, Double, Double)...) -> [TranscriptionWord] {
        parts.enumerated().map { index, part in
            TranscriptionWord(text: part.0, startTime: part.1, endTime: part.2,
                              attachment: index == 0 ? .afterMark : .always)
        }
    }

    @Test("The first character of a phrase stays when its time lies in the pause before the phrase")
    func firstCharacterStays() async throws {
        let japanese = phrase(("お", 0.55, 0.93), ("は", 0.93, 1.05), ("よう", 1.05, 1.19), ("ございます。", 1.19, 1.57))
        #expect(try await spoken(japanese, mic: [(0.94, 1.6)], system: [(5, 6)]) == ["You: おはようございます。"])
        let thai = phrase(("ปัญหา", 1, 1.6), ("ครับ", 1.6, 2)) + phrase(("ค", 2.22, 2.4), ("ื", 2.41, 2.56), ("นนี้", 2.56, 2.9))
        #expect(try await spoken(thai, mic: [(1, 2), (2.41, 3)], system: [(5, 6)]) == ["You: ปัญหาครับ คืนนี้"])
    }

    @Test("A first character in the pause goes to the speaker of its own phrase, not to the one before")
    func firstCharacterKeepsItsSpeaker() async throws {
        let words = phrase(("は", 1, 1.4), ("い。", 1.4, 2)) + phrase(("了", 2.1, 2.3), ("解", 2.31, 2.6), ("しました。", 2.6, 3))
            + phrase(("で", 3.1, 3.3), ("は、", 3.31, 3.9))
        #expect(try await spoken(words, mic: [(2.31, 3)], system: [(1, 2), (3.31, 4)])
            == ["Unknown: はい。", "You: 了解しました。", "Unknown: では、"])
    }

    @Test("Between two far-end speakers a first character in the pause goes to the one who says the phrase")
    func firstCharacterKeepsItsFarEndSpeaker() async throws {
        let diarizer = MockSpeakerDiarizer()
        diarizer.stubbedSegments = [
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 1, endTime: 2.25),
            DiarizationSegment(speakerId: "SPEAKER_01", startTime: 2.3, endTime: 3)
        ]
        let words = phrase(("は", 1, 1.4), ("い。", 1.4, 2)) + phrase(("了", 2.1, 2.3), ("解", 2.31, 2.6), ("しました。", 2.6, 3))
        #expect(try await spoken(words, mic: [(5, 6)], system: [(1, 2), (2.31, 3)], diarizer: diarizer)
            == ["S1: はい。", "S2: 了解しました。"])
    }

    @Test("A phrase invented over silence is dropped as a whole")
    func inventedPhraseIsDropped() async throws {
        let words = phrase(("は", 1, 1.4), ("い。", 1.4, 2))
            + phrase(("ご", 5, 5.2), ("視", 5.2, 5.4), ("聴", 5.4, 5.6), ("ありがとう", 5.6, 6), ("ございました。", 6.7, 6.9))
            + phrase(("了", 7, 7.2), ("解。", 7.2, 8))
        #expect(try await spoken(words, mic: [(1, 2)], system: [(7, 8)]) == ["You: はい。", "Unknown: 了解。"])
    }

    @Test("A sentence invented over silence is dropped when the next real one follows without a space")
    func inventedSentenceBeforeSpeechIsDropped() async throws {
        let words = phrase(("ご視聴", 5, 5.6), ("ありがとう", 5.6, 6), ("ございました。", 6, 6.5), ("了", 7, 7.2), ("解。", 7.2, 8))
        #expect(try await spoken(words, mic: [(1, 2)], system: [(7, 8)]) == ["Unknown: 了解。"])
    }

    @Test("The space before a phrase stays when its first word was invented over silence")
    func spaceBeforePhraseStays() async throws {
        let one = phrase(("好的", 1, 2)) + phrase(("我们", 4, 4.4), ("开始吧", 7, 8))
        #expect(try await spoken(one, mic: [(1, 2), (7, 8)], system: [(9, 9.5)]) == ["You: 好的 开始吧"])
        let several = phrase(("好的", 1, 2)) + phrase(("我们", 4, 4.4), ("今天", 4.4, 4.8), ("开始吧", 7, 8), ("明天", 8, 8.5))
        #expect(try await spoken(several, mic: [(1, 2), (7, 8.5)], system: [(9, 9.5)]) == ["You: 好的 开始吧明天"])
    }

    @Test("No space appears where a word was dropped from the middle of a phrase")
    func noSpaceInsidePhrase() async throws {
        let words = phrase(("好的", 1, 2), ("我们", 4, 4.4), ("开始吧", 7, 8))
        #expect(try await spoken(words, mic: [(1, 2), (7, 8)], system: [(9, 9.5)]) == ["You: 好的开始吧"])
    }

    private func spacedWords(_ parts: (String, Double, Double)...) -> [TranscriptionWord] {
        parts.map { TranscriptionWord(text: $0.0, startTime: $0.1, endTime: $0.2) }
    }

    @Test("A short first word stays in a language with spaces and goes to the speaker of its own phrase")
    func shortFirstWordStays() async throws {
        let words = spacedWords(("Is", 1, 1.4), ("Anna", 1.4, 1.7), ("coming?", 1.7, 2), ("I", 2.1, 2.5), ("am", 2.5, 2.7), ("not", 2.7, 3))
        #expect(try await spoken(words, mic: [(2.51, 3)], system: [(1, 2)]) == ["Unknown: Is Anna coming?", "You: I am not"])
    }

    @Test("Words invented over silence are dropped in a language with spaces")
    func inventedWordsAreDropped() async throws {
        let words = spacedWords(("Hello.", 1, 2), ("Thank", 5, 5.3), ("you.", 5.3, 5.6), ("Fine.", 7, 8))
        #expect(try await spoken(words, mic: [(1, 2)], system: [(7, 8)]) == ["You: Hello.", "Unknown: Fine."])
    }

    @Test("Short first words with a comma and the first word of the call stay")
    func otherShortFirstWordsStay() async throws {
        let comma = spacedWords(("Coming?", 1, 1.7), ("No,", 2.1, 2.5), ("not", 2.51, 3))
        #expect(try await spoken(comma, mic: [(2.51, 3)], system: [(1, 1.7)]) == ["Unknown: Coming?", "You: No, not"])
        let opening = spacedWords(("I", 0.1, 0.4), ("think", 0.41, 1))
        #expect(try await spoken(opening, mic: [(0.41, 1)], system: [(5, 6)]) == ["You: I think"])
    }

    @Test("The Arabic question mark, the Hindi and the Armenian full stop end a sentence", arguments: [
        (ended: "صحيح؟", first: "أنا", next: "هنا"),
        (ended: "ठीक।", first: "मैं", next: "यहाँ"),
        (ended: "լավ։", first: "Ես", next: "այստեղ")
    ])
    func marksOfOtherScriptsEndSentence(ended: String, first: String, next: String) async throws {
        let firstWord = spacedWords((ended, 1, 1.7), (first, 2.1, 2.5), (next, 2.51, 3))
        #expect(try await spoken(firstWord, mic: [(2.51, 3)], system: [(1, 1.7)]) == ["Unknown: \(ended)", "You: \(first) \(next)"])
        let quietAnswer = spacedWords(("OK.", 1, 1.7), (ended, 2.1, 2.5), (next, 2.51, 3))
        #expect(try await spoken(quietAnswer, mic: [(2.51, 3)], system: [(1, 1.7)]) == ["Unknown: OK.", "You: \(next)"])
    }

    @Test("The small first letter of a name stays in a Japanese phrase")
    func smallFirstLetterOfNameStays() async throws {
        let words = phrase(("はい。", 1, 1.7), ("i", 2.1, 2.4), ("Phone", 2.41, 2.7), ("です", 2.7, 3))
        #expect(try await spoken(words, mic: [(2.41, 3)], system: [(1, 1.7)]) == ["Unknown: はい。", "You: iPhoneです"])
    }

    @Test("The last invented word is dropped when speech follows at once", arguments: [
        [("Hello.", 1.0, 2.0), ("Thank", 4.3, 4.6), ("you.", 4.65, 4.9), ("Fine.", 5, 6)],
        [("Hello.", 1, 2), ("Субтитры", 3.4, 3.9), ("сделал", 3.9, 4.3), ("DimaTorzok", 4.55, 4.95), ("Fine.", 5, 6)],
        [("Hello.", 1, 2), ("you", 4.6, 4.9), ("Fine.", 5, 6)]
    ])
    func lastInventedWordBeforeSpeechIsDropped(_ parts: [(String, Double, Double)]) async throws {
        let words = parts.map { TranscriptionWord(text: $0.0, startTime: $0.1, endTime: $0.2) }
        #expect(try await spoken(words, mic: [(1, 2)], system: [(5, 6)]) == ["You: Hello.", "Unknown: Fine."])
    }

    @Test("A quiet last word of one speaker is not given to the other who answers at once", arguments: ["right?", "later", "Anna"])
    func quietLastWordIsNotGivenToTheOtherSpeaker(_ last: String) async throws {
        let words = spacedWords(("It", 1, 1.3), ("works,", 1.3, 1.7), (last, 1.75, 2.05), ("Yes.", 2.1, 3))
        #expect(try await spoken(words, mic: [(2.1, 3)], system: [(1, 1.7)]) == ["Unknown: It works,", "You: Yes."])
    }

    @Test("The end of an invented Japanese sentence is dropped when speech follows at once")
    func endOfInventedJapaneseSentenceIsDropped() async throws {
        let sameSegment = phrase(("ご視聴", 5, 5.6), ("ありがとう", 5.6, 6), ("ございました。", 6.65, 6.95), ("了", 7, 7.2), ("解。", 7.2, 8))
        #expect(try await spoken(sameSegment, mic: [(1, 2)], system: [(7, 8)]) == ["Unknown: 了解。"])
        let nextWindowInEnglish = phrase(("はい。", 1, 1.7), ("す。", 2.1, 2.4)) + spacedWords(("Hello.", 2.51, 3))
        #expect(try await spoken(nextWindowInEnglish, mic: [(2.51, 3)], system: [(1, 1.7)]) == ["Unknown: はい。", "You: Hello."])
    }

    @Test("Words invented in the last stretch of a window are dropped although their time lies after the next real word")
    func inventedWordsOutOfOrderAreDropped() async throws {
        let words = spacedWords(("Hello.", 1, 2), ("[BLANK", 8.5, 9), ("_AUDIO]", 9, 9.5), ("Fine.", 5, 6))
        #expect(try await spoken(words, mic: [(1, 2)], system: [(5, 6)]) == ["You: Hello.", "Unknown: Fine."])
    }

    @Test("A long word invented over silence is dropped even when the next one reaches into real speech")
    func longInventedWordIsDropped() async throws {
        let words = phrase(("は", 1, 1.4), ("い。", 1.4, 2)) + phrase(("音", 4.1, 5.5), ("楽)", 5.5, 7))
        #expect(try await spoken(words, mic: [(1, 2)], system: [(6.9, 8)]) == ["You: はい。", "Unknown: 楽)"])
    }
}

// MARK: - Transcriber Pipeline Delegation Tests

@Test(.timeLimit(.minutes(1))) func transcriber_delegatesToPipeline() async throws {
    let mockPipeline = MockTranscriptionPipeline(recognizers: [MockSpeechRecognizer()])
    mockPipeline.stubbedResult = PipelineResult(
        labeledWords: [
            LabeledWord(word: TranscriptionWord(text: "Test", startTime: 0.0, endTime: 0.5), speaker: "You")
        ],
        speakers: ["You"],
        duration: 1.0
    )

    let transcriber = Transcriber(pipeline: mockPipeline, trackExtractor: MockTrackExtractor())
    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2026-03-06_12-00-00_merged.m4a").path

    let result = try await transcriber.transcribe(mergedPath)

    #expect(mockPipeline.runCallCount == 1)
    #expect(result.segments.count == 1)
    #expect(result.segments[0].speaker == "You")
    #expect(result.segments[0].text == "Test")

    try? FileManager.default.removeItem(atPath: Transcriber.transcriptPath(for: mergedPath))
}

@Test func prefersMergedAudio_whisperModelsTrue() {
    #expect(STTModel.whisperSmall.prefersMergedAudio == true)
    #expect(STTModel.whisperLargeTurbo.prefersMergedAudio == true)
}

@Test func prefersMergedAudio_ctcModelsFalse() {
    #expect(STTModel.parakeet.prefersMergedAudio == false)
    #expect(STTModel.gigaam.prefersMergedAudio == false)
}

// MARK: - Helpers

private func generateMicWithSpeech(
    sampleRate: Int,
    duration: Double,
    speechRanges: [(Double, Double)]
) -> [Float] {
    let count = Int(duration * Double(sampleRate))
    var samples = [Float](repeating: 0.0001, count: count)
    for (start, end) in speechRanges {
        let startIdx = max(0, Int(start * Double(sampleRate)))
        let endIdx = min(count, Int(end * Double(sampleRate)))
        for i in startIdx..<endIdx {
            samples[i] = 0.1
        }
    }
    return samples
}
