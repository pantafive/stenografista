import Foundation
@testable import Stenografista
import Testing

private struct InferenceFailure: Error {}

@Test func recoveredMergedRecordingDoesNotNameWordsInAnEmptyWindow() async throws {
    let diarizer = MockSpeakerDiarizer()
    diarizer.maxSpeakers = 2
    diarizer.callResults = [
        .success([DiarizationSegment(speakerId: "A", startTime: 1, endTime: 20),
                  DiarizationSegment(speakerId: "B", startTime: 70, endTime: 80)]),
        .success([DiarizationSegment(speakerId: "A", startTime: 1, endTime: 20)]),
        .success([])
    ]
    let recognizer = MockSpeechRecognizer()
    recognizer.callResults = [[TranscriptionWord(text: "Hello", startTime: 10, endTime: 11),
                              TranscriptionWord(text: "Other", startTime: 75, endTime: 76)]]
    let extractor = MockTrackExtractor()
    extractor.stubbedTracks = [0: speech(duration: 90, in: [(0, 0.5), (9, 12), (74, 77)]),
                              1: speech(duration: 90, in: [(0, 0.5)]),
                              2: speech(duration: 90, in: [(9, 12), (74, 77)])]
    let pipeline = MergedTrackPipeline(speechRecognizer: recognizer, speakerDiarizer: diarizer)
    let result = try await pipeline.run(m4aPath: "/tmp/windowed.m4a", trackExtractor: extractor, sttSampleRate: 16000)
    #expect(result.labeledWords.map(\.speaker) == ["S1", "Unknown"])
}

@Test func cancellationDuringFinalWindowDoesNotPublishRecoveryOrFallback() async throws {
    let original = [DiarizationSegment(speakerId: "A", startTime: 0, endTime: 60),
                    DiarizationSegment(speakerId: "B", startTime: 60, endTime: 61)]
    let window = [DiarizationSegment(speakerId: "A", startTime: 0, endTime: 70)]
    for final in [Result<[DiarizationSegment], Error>.success(window), .success(original), .failure(InferenceFailure())] {
        let diarizer = MockSpeakerDiarizer()
        diarizer.maxSpeakers = 2
        diarizer.callResults = [.success(original), .success(window), final]
        diarizer.cancelOnCall = 3
        let task = Task {
            try await DiarizationStep.run(diarizer, samples: [Float](repeating: 0.1, count: 61), sampleRate: 1, tag: "Test")
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }
}

@Test func saturatedRecordingRecoversIndependentWindowLabelsWithoutDuplicateContext() async throws {
    let diarizer = MockSpeakerDiarizer()
    diarizer.maxSpeakers = 2
    diarizer.callResults = [
        .success([DiarizationSegment(speakerId: "A", startTime: 0, endTime: 60),
                  DiarizationSegment(speakerId: "B", startTime: 60, endTime: 121)]),
        .success([DiarizationSegment(speakerId: "A", startTime: 0, endTime: 70)]),
        .success([DiarizationSegment(speakerId: "A", startTime: 0, endTime: 80)]),
        .success([DiarizationSegment(speakerId: "A", startTime: 0, endTime: 11)])
    ]
    let result = try await DiarizationStep.run(diarizer, samples: [Float](repeating: 0.1, count: 121), sampleRate: 1, tag: "Test")
    #expect(result.segments.map(\.speakerId) == ["SPEAKER_0", "SPEAKER_1", "SPEAKER_2"])
    #expect(result.segments.map(\.startTime) == [0, 60, 120])
    #expect(result.segments.map(\.endTime) == [60, 120, 121])
    #expect(result.summary == DiarizationSummary(slotsUsed: 1, slotCount: 2, windowCount: 3))
    #expect(!result.summary.saturated)
}

@Test func incompleteWindowRecoveryKeepsOriginalBlockedLabels() async throws {
    let original = [DiarizationSegment(speakerId: "A", startTime: 0, endTime: 60),
                    DiarizationSegment(speakerId: "B", startTime: 60, endTime: 121)]
    for failedWindow in [Result<[DiarizationSegment], Error>.failure(InferenceFailure()), .success(original)] {
        let diarizer = MockSpeakerDiarizer()
        diarizer.maxSpeakers = 2
        diarizer.callResults = [.success(original),
                               .success([DiarizationSegment(speakerId: "A", startTime: 0, endTime: 70)]), failedWindow]
        let result = try await DiarizationStep.run(diarizer, samples: [Float](repeating: 0.1, count: 121), sampleRate: 1, tag: "Test")
        #expect(result.segments.map(\.speakerId) == ["A", "B"])
        #expect(result.summary.saturated)
        #expect(result.summary.windowCount == nil)
    }
}

private func speech(duration: Double, in ranges: [(Double, Double)]) -> [Float] {
    var samples = [Float](repeating: 0.0001, count: Int(duration * 16000))
    for (start, end) in ranges {
        for i in Int(start * 16000)..<min(samples.count, Int(end * 16000)) { samples[i] = 0.1 }
    }
    return samples
}

private func mergedFixture(_ diarizer: MockSpeakerDiarizer) -> (MergedTrackPipeline, MockTrackExtractor) {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()
    extractor.stubbedTracks = [
        0: [Float](repeating: 0.1, count: 48000),
        1: speech(duration: 3.0, in: [(0.0, 0.5)]),
        2: speech(duration: 3.0, in: [(0.5, 1.5), (1.8, 2.6)])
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
    let pipeline = MergedTrackPipeline(speechRecognizer: recognizer, speakerDiarizer: diarizer, micEnergyThreshold: 0.005)
    return (pipeline, extractor)
}

private func separateFixture(_ diarizer: MockSpeakerDiarizer) -> (SeparateTracksPipeline, MockTrackExtractor) {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()
    extractor.stubbedTracks = [1: [Float](repeating: 0.1, count: 16000), 2: [Float](repeating: 0.1, count: 48000)]
    recognizer.callResults = [
        [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)],
        [TranscriptionWord(text: "Hi", startTime: 0.2, endTime: 0.8), TranscriptionWord(text: "Bye", startTime: 2.0, endTime: 2.5)]
    ]
    diarizer.stubbedSegments = [
        DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0.0, endTime: 1.0),
        DiarizationSegment(speakerId: "SPEAKER_01", startTime: 1.5, endTime: 3.0)
    ]
    return (SeparateTracksPipeline(speechRecognizer: recognizer, speakerDiarizer: diarizer), extractor)
}

@Test(.timeLimit(.minutes(1))) func mergedPipeline_diarizerInferenceError_keepsTranscriptWithUnknownRemoteWords() async throws {
    let diarizer = MockSpeakerDiarizer()
    diarizer.diarizeError = InferenceFailure()
    let (pipeline, extractor) = mergedFixture(diarizer)

    let result = try await pipeline.run(m4aPath: "/tmp/test_merged.m4a", trackExtractor: extractor, sttSampleRate: 16000)

    #expect(result.labeledWords.map(\.speaker) == ["You", "Unknown", "Unknown"])
    #expect(result.diarization?.failure != nil)
    #expect(result.diarization?.slotsUsed == nil)
}

@Test(.timeLimit(.minutes(1))) func separatePipeline_diarizerInferenceError_keepsTranscriptWithUnknownRemoteWords() async throws {
    let diarizer = MockSpeakerDiarizer()
    diarizer.diarizeError = InferenceFailure()
    let (pipeline, extractor) = separateFixture(diarizer)

    let result = try await pipeline.run(m4aPath: "/tmp/test.m4a", trackExtractor: extractor, sttSampleRate: 16000)

    #expect(result.labeledWords.map(\.speaker) == ["You", "Unknown"])
    #expect(result.labeledWords.map(\.word.text) == ["Hello", "Bye"])
    #expect(result.diarization?.failure != nil)
}

@Test(.timeLimit(.minutes(1))) func diarizerCancellation_stillCancelsTheTranscript() async throws {
    let merged = MockSpeakerDiarizer()
    merged.diarizeError = CancellationError()
    let (mergedPipeline, mergedExtractor) = mergedFixture(merged)
    await #expect(throws: CancellationError.self) {
        _ = try await mergedPipeline.run(m4aPath: "/tmp/m.m4a", trackExtractor: mergedExtractor, sttSampleRate: 16000)
    }

    let separate = MockSpeakerDiarizer()
    separate.diarizeError = CancellationError()
    let (separatePipeline, separateExtractor) = separateFixture(separate)
    await #expect(throws: CancellationError.self) {
        _ = try await separatePipeline.run(m4aPath: "/tmp/s.m4a", trackExtractor: separateExtractor, sttSampleRate: 16000)
    }
}

@Test(.timeLimit(.minutes(1))) func diarizationSummary_countsRawSlotsAndSaturation() async throws {
    let diarizer = MockSpeakerDiarizer()
    diarizer.maxSpeakers = 2
    let (pipeline, extractor) = separateFixture(diarizer)
    let result = try await pipeline.run(m4aPath: "/tmp/test.m4a", trackExtractor: extractor, sttSampleRate: 16000)
    #expect(result.diarization == DiarizationSummary(slotsUsed: 2, slotCount: 2))
    #expect(result.diarization?.saturated == true)

    #expect(!DiarizationSummary(slotsUsed: 7, slotCount: 8).saturated)
    #expect(!DiarizationSummary(slotsUsed: 9, slotCount: nil).saturated)
    #expect(!DiarizationSummary(slotsUsed: nil, slotCount: 8, failure: "x").saturated)
}

@Test func diarizationMeta_roundTripsAndClears() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("diar-meta-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent("x_meta.yaml").path
    try RecordingMetadataStore.save(RecordingMetadata(createdAt: Date()), to: path)

    RecordingMetadataStore.setDiarization(DiarizationSummary(slotsUsed: 8, slotCount: 8), at: path)
    var meta = try #require(RecordingMetadataStore.load(from: path))
    #expect(meta.diarizerSlotsUsed == 8)
    #expect(meta.diarizerSaturated)
    #expect(!meta.allowsAutomaticNames)

    RecordingMetadataStore.setDiarization(DiarizationSummary(slotsUsed: 3, slotCount: 8, windowCount: 4), at: path)
    meta = try #require(RecordingMetadataStore.load(from: path))
    #expect(meta.diarizerSlotsUsed == 3)
    #expect(!meta.diarizerSaturated)
    #expect(meta.allowsAutomaticNames)
    #expect(meta.diarizerWindowCount == 4)

    RecordingMetadataStore.setDiarization(DiarizationSummary(slotsUsed: nil, slotCount: 8, failure: "x"), at: path)
    meta = try #require(RecordingMetadataStore.load(from: path))
    #expect(meta.diarizerSlotsUsed == nil)
    #expect(meta.diarizerWindowCount == nil)
    #expect(!meta.diarizerSaturated)
    #expect(meta.allowsAutomaticNames)
}

private func registryWithMatch() -> (MockSpeakerRegistry, SpeakerEntry) {
    let registry = MockSpeakerRegistry()
    let entry = SpeakerEntry(id: UUID(), label: "Аня", fingerprints: [[Float](repeating: 0.1, count: 256)], updateCount: 1,
                             lastUpdated: Date(), recordingCount: 1, isHost: false, modelId: nil, color: "#8FBDD3")
    registry.entries = [entry]
    registry.matchResult = (entry, 0.9)
    return (registry, entry)
}

private func saturatedMeta(manual: UUID? = nil) -> RecordingMetadata {
    var meta = RecordingMetadata(createdAt: Date())
    meta.speakers = [
        "You": RecordingMetadata.SpeakerMeta(),
        "S1": RecordingMetadata.SpeakerMeta(embedding: [Float](repeating: 0.1, count: 256)),
        "S2": RecordingMetadata.SpeakerMeta(registryId: manual, embedding: [Float](repeating: 0.2, count: 256))
    ]
    meta.diarizerSlotsUsed = 8
    meta.diarizerSaturated = true
    return meta
}

@Test func saturatedRecording_hasNoAutomaticNames() {
    let (registry, _) = registryWithMatch()
    let info = SpeakerNameResolver.resolveWithColors(metadata: saturatedMeta(), registry: registry)
    #expect(info?["Speaker 1"] == nil)

    var unsaturated = saturatedMeta()
    unsaturated.diarizerSaturated = false
    #expect(SpeakerNameResolver.resolveWithColors(metadata: unsaturated, registry: registry)?["Speaker 1"]?.displayName == "Аня")
}

@Test func saturatedRecording_keepsManualNamesButGivesNoVoiceSamples() {
    let (registry, entry) = registryWithMatch()
    let pills = RecordingManagerWindow.buildPillModels(metadata: saturatedMeta(manual: entry.id), registry: registry)
    let remote = pills.filter { !$0.isHost }
    #expect(remote.count == 2)
    #expect(remote.allSatisfy { $0.embedding == nil && $0.autoMatch == nil && $0.labelsMayMixVoices })
    #expect(remote.first { $0.transcriptLabels == ["S1"] }?.displayName == "Speaker 1")
    #expect(remote.first { $0.transcriptLabels == ["S2"] }?.displayName == "Аня")

    var unsaturated = saturatedMeta(manual: entry.id)
    unsaturated.diarizerSaturated = false
    let normal = RecordingManagerWindow.buildPillModels(metadata: unsaturated, registry: registry).filter { !$0.isHost }
    #expect(normal.allSatisfy { $0.embedding != nil && !$0.labelsMayMixVoices })
    #expect(normal.first { $0.transcriptLabels == ["S1"] }?.autoMatch?.id == entry.id)
}

@Test func saturatedRecording_keepsSingleRemotePillVisible() {
    let (registry, _) = registryWithMatch()
    var metadata = saturatedMeta()
    metadata.speakers?["You"] = nil
    metadata.speakers?["S2"] = nil

    let pills = RecordingManagerWindow.buildPillModels(metadata: metadata, registry: registry)
    #expect(pills.count == 1)
    #expect(pills.first?.transcriptLabels == ["S1"])
    #expect(pills.first?.labelsMayMixVoices == true)

    metadata.diarizerSaturated = false
    let recognized = RecordingManagerWindow.buildPillModels(metadata: metadata, registry: registry)
    #expect(recognized.map(\.displayName) == ["Аня"])
}

@Test(.timeLimit(.minutes(1))) func transcriber_diarizerInferenceError_writesTranscriptAndCarriesTheFailure() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()
    extractor.stubbedTracks = [1: [Float](repeating: 0.1, count: 16000), 2: [Float](repeating: 0.1, count: 48000)]
    recognizer.callResults = [
        [TranscriptionWord(text: "Hello", startTime: 0.0, endTime: 0.5)],
        [TranscriptionWord(text: "Bye", startTime: 2.0, endTime: 2.5)]
    ]
    let diarizer = MockSpeakerDiarizer()
    diarizer.diarizeError = InferenceFailure()
    let transcriber = Transcriber(speechRecognizer: recognizer, speakerDiarizer: diarizer, trackExtractor: extractor)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("diar-fail-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let merged = dir.appendingPathComponent("2025-01-15_14-30-00_merged.m4a").path

    let result = try await transcriber.transcribe(merged)
    #expect(result.diarizationFailure != nil)
    #expect(result.segments.map(\.speaker) == ["You", "Unknown"])
    #expect(FileManager.default.fileExists(atPath: Transcriber.transcriptPath(for: merged)))
}

@Test(arguments: [false, true])
func mergedTranscriber_diarizerFailure_doesNotGiveRemoteWordsToHost(savedResult: Bool) async throws {
    let diarizer = MockSpeakerDiarizer()
    diarizer.diarizeError = InferenceFailure()
    let (pipeline, extractor) = mergedFixture(diarizer)
    let transcriber = Transcriber(pipeline: pipeline, trackExtractor: extractor)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("merged-diar-fail-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let merged = dir.appendingPathComponent("2025-01-15_14-30-00_merged.m4a").path

    let result: TranscriptionResult
    if savedResult {
        let raw = try await transcriber.runPipeline(merged)
        result = try transcriber.postProcess(raw, mergedPath: merged)
    } else {
        result = try await transcriber.transcribe(merged)
    }

    #expect(result.segments.flatMap { segment in segment.words.map { _ in segment.speaker } }
            == ["You", "Unknown", "Unknown"])
    #expect(result.segments.flatMap { $0.words.map(\.text) } == ["Hello", "Hi", "Bye"])
    #expect(result.diarizationFailure == "InferenceFailure()")
    let srt = try String(contentsOfFile: Transcriber.transcriptPath(for: merged), encoding: .utf8)
    #expect(srt.contains("[Unknown]"))
}

@Test func adaptiveRecoveryKeepsLongWindowsAndSplitsOnlySaturatedOnes() async throws {
    let diarizer = MockSpeakerDiarizer()
    diarizer.maxSpeakers = 2
    let crowded = [DiarizationSegment(speakerId: "A", startTime: 0, endTime: 100),
                   DiarizationSegment(speakerId: "B", startTime: 100, endTime: 300)]
    let single = [DiarizationSegment(speakerId: "A", startTime: 0, endTime: 320)]
    diarizer.callResults = [.success(single), .success(crowded), .success(single), .success(single)]
    let result = try #require(await WindowedDiarization.recover(
        diarizer, samples: [Float](repeating: 0.1, count: 600), sampleRate: 1, tag: "Test"
    ))
    #expect(result.segments.map(\.startTime) == [0, 300, 450])
    #expect(result.segments.map(\.endTime) == [300, 450, 600])
    #expect(result.summary.windowCount == 3)
    #expect(diarizer.diarizeCallCount == 4)
}

@Test func adaptiveRecoveryRetainsBlockedResultWhenSmallestWindowIsSaturated() async throws {
    let diarizer = MockSpeakerDiarizer()
    diarizer.maxSpeakers = 2
    diarizer.stubbedSegments = [DiarizationSegment(speakerId: "A", startTime: 0, endTime: 30),
                               DiarizationSegment(speakerId: "B", startTime: 30, endTime: 60)]
    let result = try await WindowedDiarization.recover(
        diarizer, samples: [Float](repeating: 0.1, count: 600), sampleRate: 1, tag: "Test"
    )
    #expect(result == nil)
    #expect(diarizer.diarizeCallCount == 4)
}
