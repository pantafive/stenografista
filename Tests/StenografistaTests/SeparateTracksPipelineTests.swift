import Foundation
@testable import Stenografista
import Testing

// MARK: - SeparateTracksPipeline Tests

@Suite("SeparateTracksPipeline")
struct SeparateTracksPipelineTests {
    @Test(.timeLimit(.minutes(1))) func basicRun_micAndSystemTranscribedSeparately() async throws {
        let recognizer = MockSpeechRecognizer()
        let extractor = MockTrackExtractor()

        extractor.stubbedTracks = [
            1: [Float](repeating: 0.1, count: 16000),
            2: [Float](repeating: 0.1, count: 16000)
        ]

        recognizer.callResults = [
            [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)],
            [TranscriptionWord(text: "Hi", startTime: 1.0, endTime: 1.5)]
        ]

        let pipeline = SeparateTracksPipeline(speechRecognizer: recognizer)

        let result = try await pipeline.run(
            m4aPath: "/tmp/test_separate.m4a", trackExtractor: extractor, sttSampleRate: 16000
        )

        #expect(recognizer.transcribeCallCount == 2)
        #expect(result.labeledWords.count == 2)

        #expect(result.labeledWords[0].speaker == "You")
        #expect(result.labeledWords[0].word.text == "Hello")
        #expect(result.labeledWords[1].speaker == "Unknown")
        #expect(result.labeledWords[1].word.text == "Hi")

        #expect(result.speakers.contains("You"))
        #expect(result.speakers.contains("Unknown"))
    }

    @Test(.timeLimit(.minutes(1))) func unfilteredAudioLeavesSegmentationToTheRecognizer() async throws {
        let recognizer = MockSpeechRecognizer()
        let extractor = MockTrackExtractor()
        extractor.stubbedTracks = [1: [Float](repeating: 0.1, count: 16000), 2: [Float](repeating: 0.1, count: 16000)]

        _ = try await SeparateTracksPipeline(speechRecognizer: recognizer, vad: VoiceActivityDetector())
            .run(m4aPath: "/tmp/test_ranges.m4a", trackExtractor: extractor, sttSampleRate: 16000)
        _ = try await SeparateTracksPipeline(speechRecognizer: recognizer)
            .run(m4aPath: "/tmp/test_ranges.m4a", trackExtractor: extractor, sttSampleRate: 16000)

        #expect(recognizer.receivedSpeechRanges.count == 4)
        #expect(recognizer.receivedSpeechRanges.allSatisfy { $0 == nil })
    }

    @Test(.timeLimit(.minutes(1))) func speechRegionsReachTheRecognizer() async throws {
        let recognizer = MockSpeechRecognizer()
        let regions: [Range<TimeInterval>] = [0..<4.5, 4.5..<37.5]
        _ = try await TranscriptionUtils.transcribeWithTimeout(
            recognizer: recognizer, samples: [Float](repeating: 0.1, count: 600_000), sampleRate: 16000,
            speechRanges: regions, audioDuration: 37.5, label: "mic"
        )
        #expect(recognizer.receivedSpeechRanges == [regions])
    }

    @Test func speechRegionsAreSecondsOfTheCompactedTrack() {
        let map = [
            VoiceActivityDetector.SegmentMap(compactStart: 0, compactEnd: 72000, originalStartTime: 3, originalEndTime: 7.5),
            VoiceActivityDetector.SegmentMap(compactStart: 72000, compactEnd: 600_000, originalStartTime: 9, originalEndTime: 42)
        ]
        #expect(VoiceActivityDetector.speechRanges(map, sampleRate: 16000) == [0..<4.5, 4.5..<37.5])
    }

    @Test(.timeLimit(.minutes(1))) func speakerLabels_micIsYou_systemIsThem() async throws {
        let recognizer = MockSpeechRecognizer()
        let extractor = MockTrackExtractor()

        extractor.stubbedTracks = [
            1: [Float](repeating: 0.1, count: 16000),
            2: [Float](repeating: 0.1, count: 16000)
        ]

        recognizer.callResults = [
            [TranscriptionWord(text: "A", startTime: 0.0, endTime: 0.3)],
            [
                TranscriptionWord(text: "B", startTime: 1.0, endTime: 1.3),
                TranscriptionWord(text: "C", startTime: 1.5, endTime: 1.8)
            ]
        ]

        let pipeline = SeparateTracksPipeline(speechRecognizer: recognizer)
        let result = try await pipeline.run(
            m4aPath: "/tmp/test.m4a", trackExtractor: extractor, sttSampleRate: 16000
        )

        for lw in result.labeledWords {
            if lw.word.text == "A" {
                #expect(lw.speaker == "You")
            } else {
                #expect(lw.speaker == "Unknown")
            }
        }
    }

    @Test(.timeLimit(.minutes(1))) func errorPropagation_recognizerThrows() async throws {
        let recognizer = MockSpeechRecognizer()
        recognizer.shouldThrow = true
        let extractor = MockTrackExtractor()

        extractor.stubbedTracks = [
            1: [Float](repeating: 0.1, count: 16000),
            2: [Float](repeating: 0.1, count: 16000)
        ]

        let pipeline = SeparateTracksPipeline(speechRecognizer: recognizer)

        await #expect(throws: MockTranscriptionError.self) {
            _ = try await pipeline.run(
                m4aPath: "/tmp/test.m4a", trackExtractor: extractor, sttSampleRate: 16000
            )
        }
    }

    @Test(.timeLimit(.minutes(1))) func silentTrack_onlyOtherTrackReturned() async throws {
        let recognizer = MockSpeechRecognizer()
        let extractor = MockTrackExtractor()

        extractor.stubbedTracks = [
            1: [Float](repeating: 0.1, count: 16000),
            2: [Float](repeating: 0.0, count: 16000)
        ]

        recognizer.callResults = [
            [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)]
        ]

        let pipeline = SeparateTracksPipeline(speechRecognizer: recognizer)
        let result = try await pipeline.run(
            m4aPath: "/tmp/test.m4a", trackExtractor: extractor, sttSampleRate: 16000
        )

        #expect(recognizer.transcribeCallCount == 1)
        #expect(result.labeledWords.count == 1)
        #expect(result.labeledWords[0].speaker == "You")
        #expect(result.labeledWords[0].word.text == "Hello")
    }

    @Test(.timeLimit(.minutes(1))) func bothTracksSilent_returnsEmpty() async throws {
        let recognizer = MockSpeechRecognizer()
        let extractor = MockTrackExtractor()

        extractor.stubbedTracks = [
            1: [Float](repeating: 0.0, count: 16000),
            2: [Float](repeating: 0.0, count: 16000)
        ]

        let pipeline = SeparateTracksPipeline(speechRecognizer: recognizer)
        let result = try await pipeline.run(
            m4aPath: "/tmp/test.m4a", trackExtractor: extractor, sttSampleRate: 16000
        )

        #expect(recognizer.transcribeCallCount == 0)
        #expect(result.labeledWords.isEmpty)
        #expect(result.speakers.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func withDiarization_systemSpeakersRelabeled() async throws {
        let recognizer = MockSpeechRecognizer()
        let extractor = MockTrackExtractor()
        let diarizer = MockSpeakerDiarizer()

        extractor.stubbedTracks = [
            1: [Float](repeating: 0.1, count: 16000),
            2: [Float](repeating: 0.1, count: 48000)
        ]

        recognizer.callResults = [
            [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)],
            [
                TranscriptionWord(text: "Hi", startTime: 0.2, endTime: 0.8),
                TranscriptionWord(text: "Bye", startTime: 2.0, endTime: 2.5)
            ]
        ]

        diarizer.stubbedSegments = [
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 1.0),
            DiarizationSegment(speakerId: "SPEAKER_01", startTime: 1.5, endTime: 3.0)
        ]

        let pipeline = SeparateTracksPipeline(
            speechRecognizer: recognizer, speakerDiarizer: diarizer
        )
        let result = try await pipeline.run(
            m4aPath: "/tmp/test.m4a", trackExtractor: extractor, sttSampleRate: 16000
        )

        #expect(diarizer.diarizeCallCount == 1)
        let you = result.labeledWords.filter { $0.speaker == "You" }
        #expect(you.count == 1)

        let nonYou = result.labeledWords.filter { $0.speaker != "You" }
        #expect(nonYou.count == 2)
    }

    @Test(.timeLimit(.minutes(1))) func extractorThrows_propagatesError() async throws {
        let recognizer = MockSpeechRecognizer()
        let extractor = MockTrackExtractor()
        extractor.shouldThrow = true

        let pipeline = SeparateTracksPipeline(speechRecognizer: recognizer)

        await #expect(throws: MockTranscriptionError.self) {
            _ = try await pipeline.run(
                m4aPath: "/tmp/test.m4a", trackExtractor: extractor, sttSampleRate: 16000
            )
        }
    }

    // MARK: - Silence-hallucination filter (parity with the merged path)

    @Test(.timeLimit(.minutes(1))) func silenceFilter_dropsWordsOverSilenceOnBothTracks() async throws {
        let recognizer = MockSpeechRecognizer()
        let extractor = MockTrackExtractor()

        extractor.stubbedTracks = [
            1: Self.track(sampleRate: 16000, seconds: 2.0, speechRanges: [(0.0, 1.0)]),
            2: Self.track(sampleRate: 16000, seconds: 2.0, speechRanges: [(1.0, 2.0)])
        ]

        func words(_ prefix: String, from origin: Double) -> [TranscriptionWord] {
            (0..<4).map { i in
                let start = origin + Double(i) * 0.25
                return TranscriptionWord(text: "\(prefix)\(i)", startTime: start, endTime: start + 0.2)
            }
        }

        recognizer.callResults = [
            words("mic-speech", from: 0.0) + [TranscriptionWord(text: "mic-outro", startTime: 1.2, endTime: 1.5)],
            [TranscriptionWord(text: "sys-outro", startTime: 0.5, endTime: 0.8)] + words("sys-speech", from: 1.0)
        ]

        let pipeline = SeparateTracksPipeline(speechRecognizer: recognizer)
        let result = try await pipeline.run(
            m4aPath: "/tmp/test_silence.m4a", trackExtractor: extractor, sttSampleRate: 16000
        )

        let texts = result.labeledWords.map { $0.word.text }
        #expect(!texts.contains("mic-outro"))
        #expect(!texts.contains("sys-outro"))
        #expect(texts.filter { $0.hasPrefix("mic-speech") }.count == 4)
        #expect(texts.filter { $0.hasPrefix("sys-speech") }.count == 4)
        #expect(result.labeledWords[0].speaker == "You")
    }

    // MARK: - Diarization gap fill (parity with the merged path)

    @Test(.timeLimit(.minutes(1))) func gapFill_extendsSameSpeakerSegmentBeforeLabelling() async throws {
        let recognizer = MockSpeechRecognizer()
        let extractor = MockTrackExtractor()
        let diarizer = MockSpeakerDiarizer()

        extractor.stubbedTracks = [
            1: [Float](repeating: 0.1, count: 16000),
            2: [Float](repeating: 0.1, count: 104000)
        ]

        let systemWords = [TranscriptionWord(text: "gapword", startTime: 2.2, endTime: 2.6)]
        recognizer.callResults = [
            [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)],
            systemWords
        ]

        let segments = [
            DiarizationSegment(speakerId: "SPEAKER_01", startTime: 0.0, endTime: 2.45),
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.5, endTime: 2.0),
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 3.5, endTime: 6.0)
        ]
        diarizer.stubbedSegments = segments

        let pipeline = SeparateTracksPipeline(speechRecognizer: recognizer, speakerDiarizer: diarizer)
        let result = try await pipeline.run(
            m4aPath: "/tmp/test_gapfill.m4a", trackExtractor: extractor, sttSampleRate: 16000
        )

        let withoutGapFill = SpeakerAttribution.assignSpeakerLabels(
            words: systemWords, diarizationSegments: segments
        )
        #expect(withoutGapFill == ["S2"])

        let expected = SpeakerAttribution.assignSpeakerLabels(
            words: systemWords,
            diarizationSegments: SpeakerAttribution.fillDiarizationGaps(segments)
        )
        #expect(expected == ["S1"])

        let labelled = result.labeledWords.first { $0.word.text == "gapword" }
        #expect(labelled?.speaker == expected[0])
    }

    // MARK: - Helpers

    private static func track(
        sampleRate: Int,
        seconds: Double,
        speechRanges: [(Double, Double)]
    ) -> [Float] {
        let count = Int(seconds * Double(sampleRate))
        var samples = (0..<count).map { i in Float(3e-5) * (i % 2 == 0 ? 1 : -1) }
        for (start, end) in speechRanges {
            let startIdx = max(0, Int(start * Double(sampleRate)))
            let endIdx = min(count, Int(end * Double(sampleRate)))
            for i in startIdx..<endIdx {
                samples[i] = 0.1
            }
        }
        return samples
    }

    private func diarizedFixture() -> (MockSpeechRecognizer, MockTrackExtractor, MockSpeakerDiarizer) {
        let recognizer = MockSpeechRecognizer()
        let extractor = MockTrackExtractor()
        let diarizer = MockSpeakerDiarizer()
        extractor.stubbedTracks = [
            1: [Float](repeating: 0.1, count: 16000),
            2: [Float](repeating: 0.1, count: 48000)
        ]
        recognizer.callResults = [
            [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)],
            [
                TranscriptionWord(text: "Hi", startTime: 1.0, endTime: 1.4),
                TranscriptionWord(text: "Bye", startTime: 2.0, endTime: 2.5)
            ]
        ]
        diarizer.stubbedSegments = [
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.8, endTime: 1.5),
            DiarizationSegment(speakerId: "SPEAKER_01", startTime: 1.8, endTime: 3.0)
        ]
        return (recognizer, extractor, diarizer)
    }

    @Test(.timeLimit(.minutes(1))) func runIsTranscribeThenDiarize() async throws {
        let (recognizer, extractor, diarizer) = diarizedFixture()
        let whole = try await SeparateTracksPipeline(speechRecognizer: recognizer, speakerDiarizer: diarizer)
            .run(m4aPath: "/tmp/test.m4a", trackExtractor: extractor, sttSampleRate: 16000)

        let (recognizer2, extractor2, _) = diarizedFixture()
        let (transcripts, input) = try await SeparateTracksPipeline(speechRecognizer: recognizer2)
            .transcribeTracks(m4aPath: "/tmp/test.m4a", trackExtractor: extractor2, sttSampleRate: 16000)
        let stored = try JSONDecoder().decode(
            SeparateTracksPipeline.Transcripts.self, from: JSONEncoder().encode(transcripts)
        )
        let (failing, _, diarizer3) = diarizedFixture()
        failing.shouldThrow = true
        let stepped = try await SeparateTracksPipeline(speechRecognizer: failing, speakerDiarizer: diarizer3)
            .diarizeAndLabel(stored, input: input, sttSampleRate: 16000)

        #expect(stepped.labeledWords.map(\.speaker) == whole.labeledWords.map(\.speaker))
        #expect(stepped.labeledWords.map(\.word) == whole.labeledWords.map(\.word))
        #expect(stepped.speakers == whole.speakers)
        #expect(stepped.duration == whole.duration)
        #expect(whole.labeledWords.map(\.speaker) == ["You", "S1", "S2"])
        #expect(failing.transcribeCallCount == 0)
        #expect(diarizer3.diarizeCallCount == 1)
    }

    @Test(.timeLimit(.minutes(1))) func durationFromLongerTrack() async throws {
        let recognizer = MockSpeechRecognizer()
        let extractor = MockTrackExtractor()

        extractor.stubbedTracks = [
            1: [Float](repeating: 0.1, count: 16000),
            2: [Float](repeating: 0.1, count: 32000)
        ]

        recognizer.callResults = [
            [TranscriptionWord(text: "A", startTime: 0.0, endTime: 0.5)],
            [TranscriptionWord(text: "B", startTime: 1.0, endTime: 1.5)]
        ]

        let pipeline = SeparateTracksPipeline(speechRecognizer: recognizer)
        let result = try await pipeline.run(
            m4aPath: "/tmp/test.m4a", trackExtractor: extractor, sttSampleRate: 16000
        )

        #expect(result.duration == 2.0)
    }
}
