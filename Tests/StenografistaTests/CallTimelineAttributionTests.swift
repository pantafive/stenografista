import Foundation
@testable import Stenografista
import Testing

@Suite("CallTimelineAttribution")
struct CallTimelineAttributionTests {
    private let startMs = 1_000_000.0

    private func context(_ spans: [(String, Double, Double)], startMs: Double = 1_000_000) -> CallTimelineContext {
        let segments = spans.map { CallSpeechSegment(speaker: $0.0, startMs: startMs + $0.1 * 1000, endMs: startMs + $0.2 * 1000) }
        return CallTimelineContext(timeline: CallTimeline(service: "meet", segments: segments), recordingStartMs: startMs)
    }

    private func word(_ start: Double, _ end: Double) -> TranscriptionWord {
        TranscriptionWord(text: "w", startTime: start, endTime: end)
    }

    @Test func findsClockShiftAndLabelsSpeakersInOrderOfFirstSpeech() throws {
        let call = context([("key:2", 3.5, 6.0), ("name:Ann", 1.0, 3.0), (CallTimeline.selfSpeaker, 0, 1)])
        let words = [word(0.7, 1.7), word(1.7, 2.7), word(3.2, 4.45), word(4.45, 5.7)]
        let plan = try #require(CallTimelineAttribution.plan(context: call, systemWords: words, audioDuration: 10))

        #expect(plan.shiftMs == 300)
        #expect(plan.coverage == 1)
        #expect(plan.isUsable)
        #expect(plan.segments.map(\.speakerId) == ["SPEAKER_0", "SPEAKER_1"])
        #expect(abs(plan.segments[0].startTime - 0.7) < 1e-9 && abs(plan.segments[1].endTime - 5.7) < 1e-9)
        #expect(plan.cleanSegments.count == 2)
    }

    @Test func uncoveredSpeechBecomesRegionsOnlyWhenLongEnough() throws {
        let call = context([("name:Ann", 1.0, 3.0)])
        let long = (0..<12).map { word(20 + Double($0), 20.5 + Double($0)) }
        let short = (0..<4).map { word(40 + Double($0), 40.5 + Double($0)) }
        let plan = try #require(CallTimelineAttribution.plan(
            context: call, systemWords: [word(1.0, 1.6), word(1.7, 2.3), word(2.4, 3.0)] + long + short, audioDuration: 60
        ))

        #expect(plan.isUsable)
        #expect(plan.uncoveredRegions == [CallTimelineAttribution.Region(start: 19, end: 32.5)])
    }

    @Test func maskedKeepsOnlyRegionAudio() {
        let samples = [Float](repeating: 1, count: 10)
        let masked = CallTimelineAttribution.masked(
            samples, keeping: [CallTimelineAttribution.Region(start: 0.2, end: 0.5)], sampleRate: 10
        )
        #expect(masked == [0, 0, 1, 1, 1, 0, 0, 0, 0, 0])
    }

    @Test func diarizedVoicesJoinMatchingCallParticipants() {
        let segments = [
            DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0, endTime: 1),
            DiarizationSegment(speakerId: "SPEAKER_01", startTime: 2, endTime: 3)
        ]
        let rename = CallTimelineAttribution.renaming(
            segments, embeddings: ["SPEAKER_00": [1, 0], "SPEAKER_01": [0, 1]],
            callEmbeddings: ["SPEAKER_0": [0.99, 0.1]], firstFreeIndex: 1
        )
        #expect(rename == ["SPEAKER_00": "SPEAKER_0", "SPEAKER_01": "SPEAKER_1"])
    }

    @Test func selfOnlyTimelineGivesNoPlan() {
        let call = context([(CallTimeline.selfSpeaker, 1.0, 3.0)])
        #expect(CallTimelineAttribution.plan(context: call, systemWords: [word(1, 2)], audioDuration: 5) == nil)
    }

    @Test func cleanPiecesDropOverlapsAndShortRemainders() {
        let pieces = CallTimelineAttribution.cleanPieces([
            DiarizationSegment(speakerId: "SPEAKER_0", startTime: 0, endTime: 5),
            DiarizationSegment(speakerId: "SPEAKER_1", startTime: 2, endTime: 3),
            DiarizationSegment(speakerId: "SPEAKER_0", startTime: 6, endTime: 6.5)
        ])
        #expect(pieces == [
            DiarizationSegment(speakerId: "SPEAKER_0", startTime: 0, endTime: 2),
            DiarizationSegment(speakerId: "SPEAKER_0", startTime: 3, endTime: 5)
        ])
    }

    private func pipelineFixture() -> (SeparateTracksPipeline.Transcripts, SeparateTracksPipeline.DiarizationInput) {
        let transcripts = SeparateTracksPipeline.Transcripts(
            micWords: [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)],
            systemWords: [
                TranscriptionWord(text: "Hi", startTime: 1.0, endTime: 1.4),
                TranscriptionWord(text: "Bye", startTime: 2.0, endTime: 2.5)
            ],
            isSingleTrack: false, micHasAudio: true, systemHasAudio: true
        )
        let input = SeparateTracksPipeline.DiarizationInput(
            micSamples: [Float](repeating: 0.1, count: 16000), systemSamples: [Float](repeating: 0.1, count: 48000)
        )
        return (transcripts, input)
    }

    @Test(.timeLimit(.minutes(1))) func pipelineLabelsFromCallTimelineWithoutDiarizer() async throws {
        let (transcripts, input) = pipelineFixture()
        let diarizer = MockSpeakerDiarizer()
        let call = context([("name:Ann", 1.0, 1.5), ("name:Bob", 1.9, 2.6)])
        let result = try await SeparateTracksPipeline(speechRecognizer: MockSpeechRecognizer(), speakerDiarizer: diarizer)
            .diarizeAndLabel(transcripts, input: input, sttSampleRate: 16000, callTimeline: call)

        #expect(result.labeledWords.map(\.speaker) == ["You", "S1", "S2"])
        #expect(diarizer.diarizeCallCount == 0)
        #expect(result.diarization == nil)
        #expect(result.callNames == ["S1": "Ann", "S2": "Bob"])
    }

    @Test(.timeLimit(.minutes(1))) func pipelineFallsBackToDiarizerWhenTimelineMissesTheSpeech() async throws {
        let (transcripts, input) = pipelineFixture()
        let diarizer = MockSpeakerDiarizer()
        diarizer.stubbedSegments = [DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.8, endTime: 3.0)]
        let call = context([("name:Ann", 30, 31)])
        let result = try await SeparateTracksPipeline(speechRecognizer: MockSpeechRecognizer(), speakerDiarizer: diarizer)
            .diarizeAndLabel(transcripts, input: input, sttSampleRate: 16000, callTimeline: call)

        #expect(result.labeledWords.map(\.speaker) == ["You", "S1", "S1"])
        #expect(diarizer.diarizeCallCount == 1)
        #expect(result.callNames == nil)
    }

    @Test(.timeLimit(.minutes(1))) func mergedPipelineLabelsRemoteWordsFromCallTimeline() async throws {
        let words = [
            LabeledWord(word: TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5), speaker: "You"),
            LabeledWord(word: TranscriptionWord(text: "Hi", startTime: 1.0, endTime: 1.4), speaker: "Them"),
            LabeledWord(word: TranscriptionWord(text: "Bye", startTime: 2.0, endTime: 2.5), speaker: "Them")
        ]
        let attribution = MergedTrackPipeline.Attribution(
            labeledWords: words, speakers: ["You", "Them"], wordAttributions: [], isSingleTrack: false,
            originalAudioDuration: 3, timestampsAligned: true
        )
        let input = MergedTrackPipeline.DiarizationInput(
            mixSamples: [Float](repeating: 0.1, count: 48000), systemSamples: [Float](repeating: 0.1, count: 48000)
        )
        let diarizer = MockSpeakerDiarizer()
        let pipeline = MergedTrackPipeline(speechRecognizer: MockSpeechRecognizer(), speakerDiarizer: diarizer)

        let named = try await pipeline.diarizeAndLabel(
            attribution, input: input, sttSampleRate: 16000,
            callTimeline: context([("name:Ann", 1.0, 1.5), ("key:9", 1.9, 2.6)])
        )
        #expect(named.labeledWords.map(\.speaker) == ["You", "S1", "S2"])
        #expect(named.callNames == ["S1": "Ann"])
        #expect(diarizer.diarizeCallCount == 0)

        diarizer.stubbedSegments = [DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.8, endTime: 3.0)]
        let fallback = try await pipeline.diarizeAndLabel(
            attribution, input: input, sttSampleRate: 16000, callTimeline: context([("name:Ann", 30, 31)])
        )
        #expect(fallback.labeledWords.map(\.speaker) == ["You", "S1", "S1"])
        #expect(fallback.callNames == nil)
        #expect(diarizer.diarizeCallCount == 1)
    }

    @Test(.timeLimit(.minutes(1))) func pipelineDiarizesOnlyTheStretchTheCallMissed() async throws {
        let late = (0..<12).map { TranscriptionWord(text: "w", startTime: 10 + Double($0), endTime: 10.5 + Double($0)) }
        let transcripts = SeparateTracksPipeline.Transcripts(
            micWords: [], systemWords: [word(1.0, 1.5), word(1.6, 2.1), word(2.2, 2.7)] + late,
            isSingleTrack: false, micHasAudio: false, systemHasAudio: true
        )
        let input = SeparateTracksPipeline.DiarizationInput(
            micSamples: [], systemSamples: [Float](repeating: 0.1, count: 16000 * 25)
        )
        let diarizer = MockSpeakerDiarizer()
        diarizer.stubbedSegments = [DiarizationSegment(speakerId: "SPEAKER_00", startTime: 9.5, endTime: 22)]
        let result = try await SeparateTracksPipeline(speechRecognizer: MockSpeechRecognizer(), speakerDiarizer: diarizer)
            .diarizeAndLabel(transcripts, input: input, sttSampleRate: 16000, callTimeline: context([("name:Ann", 1.0, 2.7)]))

        #expect(result.labeledWords.map(\.speaker) == ["S1", "S1", "S1"] + [String](repeating: "S2", count: 12))
        #expect(result.callNames == ["S1": "Ann"])
        #expect(diarizer.diarizeCallCount == 1)
    }
}
