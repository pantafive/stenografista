import Foundation
@testable import Stenografista
import Testing

// MARK: - Transcriber Pipeline Tests

@Test(.timeLimit(.minutes(1))) func bothTrackTranscribed_wordsLabeledCorrectly() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()

    extractor.stubbedTracks = [
        1: [Float](repeating: 0.1, count: 16000),
        2: [Float](repeating: 0.2, count: 16000)
    ]

    recognizer.callResults = [
        [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5, confidence: 0.95)],
        [TranscriptionWord(text: "Hi", startTime: 1.0, endTime: 1.4, confidence: 0.90)]
    ]

    let transcriber = Transcriber(
        speechRecognizer: recognizer,
        trackExtractor: extractor
    )

    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_merged.m4a").path

    let result = try await transcriber.transcribe(mergedPath)

    #expect(result.speakers.contains("You"))
    #expect(result.speakers.contains("Unknown"))
    #expect(result.segments.count == 2)

    #expect(result.segments[0].speaker == "You")
    #expect(result.segments[0].text == "Hello")
    #expect(result.segments[1].speaker == "Unknown")
    #expect(result.segments[1].text == "Hi")

    try? FileManager.default.removeItem(atPath: Transcriber.transcriptPath(for: mergedPath))
}

@Test(.timeLimit(.minutes(1))) func interleavedWords_groupedIntoCorrectSegments() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()

    extractor.stubbedTracks = [
        1: [Float](repeating: 0.1, count: 48000),
        2: [Float](repeating: 0.2, count: 48000)
    ]

    recognizer.callResults = [
        [
            TranscriptionWord(text: "Hey.", startTime: 0.0, endTime: 0.3),
            TranscriptionWord(text: "sure", startTime: 5.5, endTime: 5.8)
        ],
        [
            TranscriptionWord(text: "what's up", startTime: 0.5, endTime: 5.0)
        ]
    ]

    let transcriber = Transcriber(speechRecognizer: recognizer, trackExtractor: extractor)
    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-31-00_merged.m4a").path

    let result = try await transcriber.transcribe(mergedPath)

    #expect(result.segments.count == 3)
    #expect(result.segments[0].speaker == "You")
    #expect(result.segments[0].text == "Hey.")
    #expect(result.segments[1].speaker == "Unknown")
    #expect(result.segments[1].text == "what's up")
    #expect(result.segments[2].speaker == "You")
    #expect(result.segments[2].text == "sure")

    try? FileManager.default.removeItem(atPath: Transcriber.transcriptPath(for: mergedPath))
}

@Test(.timeLimit(.minutes(1))) func emptyMicTrack_onlySystemSpeaker() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()

    extractor.stubbedTracks = [
        1: [],
        2: [Float](repeating: 0.2, count: 16000)
    ]

    recognizer.callResults = [
        [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)]
    ]

    let transcriber = Transcriber(speechRecognizer: recognizer, trackExtractor: extractor)
    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-32-00_merged.m4a").path

    let result = try await transcriber.transcribe(mergedPath)

    #expect(result.speakers == ["Unknown"])
    #expect(result.segments.count == 1)
    #expect(result.segments[0].speaker == "Unknown")

    try? FileManager.default.removeItem(atPath: Transcriber.transcriptPath(for: mergedPath))
}

@Test(.timeLimit(.minutes(1))) func emptySystemTrack_onlyMicSpeaker() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()

    extractor.stubbedTracks = [
        1: [Float](repeating: 0.1, count: 16000),
        2: []
    ]

    recognizer.callResults = [
        [TranscriptionWord(text: "Testing", startTime: 0.0, endTime: 0.5)]
    ]

    let transcriber = Transcriber(speechRecognizer: recognizer, trackExtractor: extractor)
    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-33-00_merged.m4a").path

    let result = try await transcriber.transcribe(mergedPath)

    #expect(result.speakers == ["You"])
    #expect(result.segments.count == 1)
    #expect(result.segments[0].speaker == "You")

    try? FileManager.default.removeItem(atPath: Transcriber.transcriptPath(for: mergedPath))
}

@Test(.timeLimit(.minutes(1))) func sttFailure_errorPropagated() async throws {
    let recognizer = MockSpeechRecognizer()
    recognizer.shouldThrow = true
    let extractor = MockTrackExtractor()

    extractor.stubbedTracks = [
        1: [Float](repeating: 0.1, count: 16000),
        2: [Float](repeating: 0.2, count: 16000)
    ]

    let transcriber = Transcriber(speechRecognizer: recognizer, trackExtractor: extractor)
    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-34-00_merged.m4a").path

    await #expect(throws: MockTranscriptionError.self) {
        try await transcriber.transcribe(mergedPath)
    }
}

// MARK: - Diarization Tests

@Test(.timeLimit(.minutes(1))) func diarization_systemWordsLabeledBySpeakerId() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()
    let diarizer = MockSpeakerDiarizer()

    extractor.stubbedTracks = [
        1: [Float](repeating: 0.1, count: 16000),
        2: [Float](repeating: 0.2, count: 48000)
    ]

    recognizer.callResults = [
        [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)],
        [
            TranscriptionWord(text: "Hi", startTime: 0.6, endTime: 1.0),
            TranscriptionWord(text: "there", startTime: 1.0, endTime: 1.5),
            TranscriptionWord(text: "Bye", startTime: 2.0, endTime: 2.5)
        ]
    ]

    diarizer.stubbedSegments = [
        DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.5, endTime: 1.6),
        DiarizationSegment(speakerId: "SPEAKER_01", startTime: 1.8, endTime: 2.6)
    ]

    let transcriber = Transcriber(
        speechRecognizer: recognizer,
        speakerDiarizer: diarizer,
        trackExtractor: extractor
    )

    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_15-00-00_merged.m4a").path

    let result = try await transcriber.transcribe(mergedPath)

    #expect(diarizer.diarizeCallCount == 1)

    #expect(result.speakers.contains("You"))
    #expect(result.speakers.contains("S1"))
    #expect(result.speakers.contains("S2"))
    #expect(!result.speakers.contains("Them"))

    #expect(result.segments.count == 3)
    #expect(result.segments[0].speaker == "You")
    #expect(result.segments[0].text == "Hello")
    #expect(result.segments[1].speaker == "S1")
    #expect(result.segments[1].text == "Hi there")
    #expect(result.segments[2].speaker == "S2")
    #expect(result.segments[2].text == "Bye")

    try? FileManager.default.removeItem(atPath: Transcriber.transcriptPath(for: mergedPath))
}

@Test(.timeLimit(.minutes(1))) func diarization_emptySegments_fallsBackToUnknown() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()
    let diarizer = MockSpeakerDiarizer()

    extractor.stubbedTracks = [
        1: [Float](repeating: 0.1, count: 16000),
        2: [Float](repeating: 0.2, count: 16000)
    ]

    recognizer.callResults = [
        [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)],
        [TranscriptionWord(text: "Hi", startTime: 1.0, endTime: 1.4)]
    ]

    diarizer.stubbedSegments = []

    let transcriber = Transcriber(
        speechRecognizer: recognizer,
        speakerDiarizer: diarizer,
        trackExtractor: extractor
    )

    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_15-01-00_merged.m4a").path

    let result = try await transcriber.transcribe(mergedPath)

    #expect(diarizer.diarizeCallCount == 1)

    #expect(result.speakers.contains("You"))
    #expect(result.speakers.contains("Unknown"))
    #expect(!result.speakers.contains("Them"))
    #expect(result.segments[0].speaker == "You")
    #expect(result.segments[0].text == "Hello")
    #expect(result.segments[1].speaker == "Unknown")
    #expect(result.segments[1].text == "Hi")

    try? FileManager.default.removeItem(atPath: Transcriber.transcriptPath(for: mergedPath))
}

@Test(.timeLimit(.minutes(1))) func diarization_noDiarizer_fallsBackToUnknown() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()

    extractor.stubbedTracks = [
        1: [Float](repeating: 0.1, count: 16000),
        2: [Float](repeating: 0.2, count: 16000)
    ]

    recognizer.callResults = [
        [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)],
        [TranscriptionWord(text: "Hi", startTime: 1.0, endTime: 1.4)]
    ]

    let transcriber = Transcriber(
        speechRecognizer: recognizer,
        trackExtractor: extractor
    )

    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_15-02-00_merged.m4a").path

    let result = try await transcriber.transcribe(mergedPath)

    #expect(result.speakers.contains("You"))
    #expect(result.speakers.contains("Unknown"))
    #expect(result.segments[1].speaker == "Unknown")

    try? FileManager.default.removeItem(atPath: Transcriber.transcriptPath(for: mergedPath))
}

// MARK: - Speaker Attribution Gap Tests

@Test func assignSpeakerLabels_wordInGap_beyondThreshold_getsUnknown() {
    let words = [
        TranscriptionWord(text: "hello", startTime: 6.0, endTime: 6.5)
    ]
    let segments = [
        DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 2.0),
        DiarizationSegment(speakerId: "SPEAKER_01", startTime: 10.0, endTime: 12.0)
    ]

    let labels = SpeakerAttribution.assignSpeakerLabels(words: words, diarizationSegments: segments)

    #expect(labels == ["Unknown"])
}

@Test func assignSpeakerLabels_wordNearSegment_inheritsSpeaker() {
    let words = [
        TranscriptionWord(text: "um", startTime: 2.5, endTime: 2.8)
    ]
    let segments = [
        DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 2.0),
        DiarizationSegment(speakerId: "SPEAKER_01", startTime: 5.0, endTime: 7.0)
    ]

    let labels = SpeakerAttribution.assignSpeakerLabels(words: words, diarizationSegments: segments)

    #expect(labels == ["S1"])
}

@Test func assignSpeakerLabels_wordFarFromAllSegments_getsUnknown() {
    let words = [
        TranscriptionWord(text: "noise", startTime: 20.0, endTime: 20.5)
    ]
    let segments = [
        DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 2.0),
        DiarizationSegment(speakerId: "SPEAKER_01", startTime: 3.0, endTime: 5.0)
    ]

    let labels = SpeakerAttribution.assignSpeakerLabels(words: words, diarizationSegments: segments)

    #expect(labels == ["Unknown"])
}

@Test func assignSpeakerLabels_noThemWhenDiarized() {
    let words = [
        TranscriptionWord(text: "Hi", startTime: 0.5, endTime: 1.0),
        TranscriptionWord(text: "um", startTime: 1.8, endTime: 2.0),
        TranscriptionWord(text: "bye", startTime: 3.0, endTime: 3.5),
        TranscriptionWord(text: "noise", startTime: 50.0, endTime: 50.5)
    ]
    let segments = [
        DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 1.5),
        DiarizationSegment(speakerId: "SPEAKER_01", startTime: 2.5, endTime: 4.0)
    ]

    let labels = SpeakerAttribution.assignSpeakerLabels(words: words, diarizationSegments: segments)

    #expect(labels[0] == "S1")
    #expect(labels[1] == "S1")
    #expect(labels[2] == "S2")
    #expect(labels[3] == "Unknown")
    #expect(!labels.contains("Them"))
}

@Test func assignSpeakerLabels_wordBetweenSegments_picksCloser() {
    let words = [
        TranscriptionWord(text: "hmm", startTime: 4.0, endTime: 4.2)
    ]
    let segments = [
        DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 3.0),
        DiarizationSegment(speakerId: "SPEAKER_01", startTime: 5.0, endTime: 7.0)
    ]

    let labels = SpeakerAttribution.assignSpeakerLabels(words: words, diarizationSegments: segments)

    #expect(labels == ["S2"])
}

@Test func assignSpeakerLabels_edgeToEdge_nearLongSegmentEdge_inherits() {
    let words = [
        TranscriptionWord(text: "руководитель", startTime: 10.3, endTime: 10.6)
    ]
    let segments = [
        DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 10.0)
    ]

    let labels = SpeakerAttribution.assignSpeakerLabels(words: words, diarizationSegments: segments)

    #expect(labels == ["S1"])
}

// MARK: - Path Derivation Tests

@Test func transcriptPathDerivation() {
    let merged = "/records/2025-01-15_14-30-00_merged.m4a"
    let expected = "/records/2025-01-15_14-30-00_transcript.srt"
    #expect(Transcriber.transcriptPath(for: merged) == expected)
}

@Test func mergedPathFromMicPath() {
    let micPath = "/records/2025-01-15_14-30-00_mic.wav"
    let expected = "/records/2025-01-15_14-30-00_merged.m4a"
    #expect(Transcriber.mergedPath(fromMicPath: micPath) == expected)
}

// MARK: - SRT Output Tests

@Test(.timeLimit(.minutes(1))) func transcriptionResultWritesValidSRT() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()

    extractor.stubbedTracks = [
        1: [Float](repeating: 0.1, count: 16000),
        2: []
    ]

    recognizer.callResults = [
        [TranscriptionWord(text: "Test", startTime: 0.0, endTime: 0.5, confidence: 0.99)]
    ]

    let transcriber = Transcriber(speechRecognizer: recognizer, trackExtractor: extractor)
    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-35-00_merged.m4a").path
    let srtPath = Transcriber.transcriptPath(for: mergedPath)

    _ = try await transcriber.transcribe(mergedPath)

    let srtContent = try String(contentsOfFile: srtPath, encoding: .utf8)
    #expect(srtContent.contains("1\n"))
    #expect(srtContent.contains("00:00:00,000 --> 00:00:00,500"))
    #expect(srtContent.contains("Test"))

    try? FileManager.default.removeItem(atPath: srtPath)
}

// MARK: - Silence Detection Tests

@Test func hasAudio_emptyArray_returnsFalse() {
    #expect(!Transcriber.hasAudio([]))
}

@Test func hasAudio_allZeros_returnsFalse() {
    let silence = [Float](repeating: 0.0, count: 16000)
    #expect(!Transcriber.hasAudio(silence))
}

@Test func hasAudio_lowLevelNoise_returnsFalse() {
    var noise = [Float](repeating: 0.0, count: 16000)
    for i in 0..<noise.count {
        noise[i] = Float.random(in: -0.0001...0.0001)
    }
    #expect(!Transcriber.hasAudio(noise))
}

@Test func hasAudio_quietSpeech_returnsTrue() {
    let speech = [Float](repeating: 0.02, count: 16000)
    #expect(Transcriber.hasAudio(speech))
}

@Test func hasAudio_normalAudio_returnsTrue() {
    let audio = [Float](repeating: 0.1, count: 16000)
    #expect(Transcriber.hasAudio(audio))
}

@Test func hasAudio_singlePeakAboveThreshold_returnsTrue() {
    var samples = [Float](repeating: 0.0, count: 16000)
    samples[8000] = 0.05
    #expect(Transcriber.hasAudio(samples))
}

@Test func audioStats_emptyArray_returnsZeros() {
    let stats = Transcriber.audioStats([])
    #expect(stats.rms == 0)
    #expect(stats.peak == 0)
}

@Test func audioStats_computesCorrectly() {
    let stats = Transcriber.audioStats([0.3, -0.5, 0.1])
    #expect(stats.peak == 0.5)
    #expect(stats.rms > 0.34 && stats.rms < 0.35)
}

// MARK: - Short Track Skipping Tests

@Test(.timeLimit(.minutes(1))) func shortSystemTrack_skippedForSTT() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()

    extractor.stubbedTracks = [
        1: [Float](repeating: 0.1, count: 16000),
        2: [Float](repeating: 0.2, count: 4000)
    ]

    recognizer.callResults = [
        [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)]
    ]

    let transcriber = Transcriber(speechRecognizer: recognizer, trackExtractor: extractor)
    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-40-00_merged.m4a").path

    let result = try await transcriber.transcribe(mergedPath)

    #expect(recognizer.transcribeCallCount == 1)
    #expect(result.speakers == ["You"])
    #expect(result.segments.count == 1)

    try? FileManager.default.removeItem(atPath: Transcriber.transcriptPath(for: mergedPath))
}

@Test(.timeLimit(.minutes(1))) func shortMicTrack_skippedForSTT() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()

    extractor.stubbedTracks = [
        1: [Float](repeating: 0.1, count: 2000),
        2: [Float](repeating: 0.2, count: 16000)
    ]

    recognizer.callResults = [
        [TranscriptionWord(text: "Hi", startTime: 0.0, endTime: 0.5)]
    ]

    let transcriber = Transcriber(speechRecognizer: recognizer, trackExtractor: extractor)
    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-41-00_merged.m4a").path

    let result = try await transcriber.transcribe(mergedPath)

    #expect(recognizer.transcribeCallCount == 1)
    #expect(result.speakers == ["Unknown"])
    #expect(result.segments.count == 1)

    try? FileManager.default.removeItem(atPath: Transcriber.transcriptPath(for: mergedPath))
}

// MARK: - Low-Level Noise System Track (Regression Test)

@Test(.timeLimit(.minutes(1))) func lowNoiseSystemTrack_treatedAsSilent() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()

    var systemNoise = [Float](repeating: 0.0, count: 16000)
    for i in 0..<systemNoise.count {
        systemNoise[i] = Float.random(in: -0.00005...0.00005)
    }

    extractor.stubbedTracks = [
        1: [Float](repeating: 0.1, count: 16000),
        2: systemNoise
    ]

    recognizer.callResults = [
        [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)]
    ]

    let transcriber = Transcriber(speechRecognizer: recognizer, trackExtractor: extractor)
    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-42-00_merged.m4a").path

    let result = try await transcriber.transcribe(mergedPath)

    #expect(recognizer.transcribeCallCount == 1)
    #expect(result.speakers == ["You"])
    #expect(result.segments.count == 1)
    #expect(result.segments[0].speaker == "You")
    #expect(result.segments[0].text == "Hello")

    try? FileManager.default.removeItem(atPath: Transcriber.transcriptPath(for: mergedPath))
}

// MARK: - Speaker ID Normalisation Tests

@Test func readableSpeakerId_pyannoteFormat_mapsToShortLabel() {
    #expect(Transcriber.readableSpeakerId("SPEAKER_00") == "S1")
    #expect(Transcriber.readableSpeakerId("SPEAKER_01") == "S2")
    #expect(Transcriber.readableSpeakerId("SPEAKER_09") == "S10")
}

@Test func readableSpeakerId_alreadyShortForm_passesThrough() {
    #expect(Transcriber.readableSpeakerId("S1") == "S1")
    #expect(Transcriber.readableSpeakerId("S2") == "S2")
}

@Test func readableSpeakerId_unknownId_passesThrough() {
    #expect(Transcriber.readableSpeakerId("unknown") == "unknown")
    #expect(Transcriber.readableSpeakerId("") == "")
}

// MARK: - Duplicate Segment Regression Test

@Test(.timeLimit(.minutes(1))) func noDuplicates_micAndSystemProcessedSeparately() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()
    let diarizer = MockSpeakerDiarizer()

    extractor.stubbedTracks = [
        1: [Float](repeating: 0.1, count: 32000),
        2: [Float](repeating: 0.2, count: 32000)
    ]

    let micWords = [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)]
    let systemWords = [TranscriptionWord(text: "Hi there", startTime: 0.6, endTime: 1.2)]
    recognizer.callResults = [micWords, systemWords]

    diarizer.stubbedSegments = [
        DiarizationSegment(speakerId: "S1", startTime: 0.0, endTime: 2.0)
    ]

    let transcriber = Transcriber(
        speechRecognizer: recognizer,
        speakerDiarizer: diarizer,
        trackExtractor: extractor
    )

    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2026-01-05_10-00-00_merged.m4a").path

    let result = try await transcriber.transcribe(mergedPath)

    #expect(result.speakers.count == 2)
    #expect(result.speakers.contains("You"))
    #expect(result.speakers.contains("S1"))
    #expect(!result.speakers.contains("S2"))

    #expect(result.segments.count == 2)
    #expect(result.segments[0].speaker == "You")
    #expect(result.segments[0].text == "Hello")
    #expect(result.segments[1].speaker == "S1")
    #expect(result.segments[1].text == "Hi there")

    #expect(diarizer.diarizeCallCount == 1)

    try? FileManager.default.removeItem(atPath: Transcriber.transcriptPath(for: mergedPath))
}

// MARK: - STT Timeout Tests

// MARK: - No-Retry After Model Loading Failure Tests

@Test(.timeLimit(.minutes(1))) func modelLoadingFailure_setsModelLoadingError() async throws {
    let recognizer = MockSpeechRecognizer()
    recognizer.shouldThrow = true

    let transcriber = Transcriber(speechRecognizer: recognizer)
    transcriber.startLoadingModels()

    await #expect(throws: MockTranscriptionError.self) {
        try await transcriber.waitForModels()
    }

    #expect(transcriber.modelLoadingError != nil)
    #expect(!transcriber.modelsReady)
}

@Test(.timeLimit(.minutes(1))) func modelLoadingFailure_subsequentTranscribeAsyncReportsFailure() async throws {
    let recognizer = MockSpeechRecognizer()
    recognizer.shouldThrow = true
    let extractor = MockTrackExtractor()
    extractor.stubbedTracks = [1: [Float](repeating: 0.1, count: 16000), 2: []]

    let transcriber = Transcriber(speechRecognizer: recognizer, trackExtractor: extractor)

    var completionCount = 0
    var lastResult: Result<TranscriptionResult, Error>?
    transcriber.onTranscriptionComplete = { _, result in
        completionCount += 1
        lastResult = result
    }

    transcriber.startLoadingModels()
    _ = try? await transcriber.waitForModels()

    #expect(transcriber.modelLoadingError != nil)

    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-50-00_merged.m4a").path

    transcriber.transcribeAsync(mergedPath)
    transcriber.transcribeAsync(mergedPath)
    transcriber.transcribeAsync(mergedPath)

    try await Task.sleep(nanoseconds: 100_000_000)

    #expect(completionCount == 3)
    if case .failure = lastResult { /* no-op */ } else {
        Issue.record("Expected failure result but got \(String(describing: lastResult))")
    }
    #expect(recognizer.transcribeCallCount == 0)
}

@Test(.timeLimit(.minutes(1))) func diarizerLoadFailure_doesNotBlockTranscription() async throws {
    let recognizer = MockSpeechRecognizer()
    let diarizer = MockSpeakerDiarizer()
    diarizer.shouldThrow = true

    let transcriber = Transcriber(speechRecognizer: recognizer, speakerDiarizer: diarizer)
    transcriber.startLoadingModels()
    try await transcriber.waitForModels()

    #expect(diarizer.loadModelsCallCount == 1)
    #expect(transcriber.modelLoadingError == nil)
    #expect(transcriber.modelsReady)
}

@Test(.timeLimit(.minutes(1))) func resetModelLoadingError_allowsRetry() async throws {
    let recognizer = MockSpeechRecognizer()
    recognizer.shouldThrow = true

    let transcriber = Transcriber(speechRecognizer: recognizer)
    transcriber.startLoadingModels()

    _ = try? await transcriber.waitForModels()

    #expect(transcriber.modelLoadingError != nil)
    #expect(!transcriber.modelsReady)

    transcriber.resetModelLoadingError()

    #expect(transcriber.modelLoadingError == nil)

    recognizer.shouldThrow = false

    transcriber.startLoadingModels()
    try await transcriber.waitForModels()

    #expect(transcriber.modelsReady)
    #expect(transcriber.modelLoadingError == nil)
}

@Test(.timeLimit(.minutes(1))) func modelLoadingSuccess_transcribeAsyncStillWorks() async throws {
    let recognizer = MockSpeechRecognizer()
    recognizer.shouldThrow = false
    let extractor = MockTrackExtractor()
    extractor.stubbedTracks = [
        1: [Float](repeating: 0.1, count: 16000),
        2: []
    ]
    recognizer.callResults = [
        [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)]
    ]

    let transcriber = Transcriber(speechRecognizer: recognizer, trackExtractor: extractor)

    var completionCount = 0
    transcriber.onTranscriptionComplete = { _, _ in completionCount += 1 }

    transcriber.startLoadingModels()
    try await transcriber.waitForModels()

    #expect(transcriber.modelLoadingError == nil)
    #expect(transcriber.modelsReady)

    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-51-00_merged.m4a").path

    transcriber.transcribeAsync(mergedPath)
    transcriber.waitForCompletion(timeout: 5)

    #expect(completionCount == 1)

    try? FileManager.default.removeItem(atPath: Transcriber.transcriptPath(for: mergedPath))
}
