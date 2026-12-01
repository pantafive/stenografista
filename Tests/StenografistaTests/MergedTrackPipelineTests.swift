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
    #expect(STTModel.gigaamV3.prefersMergedAudio == false)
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
