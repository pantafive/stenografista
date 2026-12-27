import Foundation
@testable import Stenografista
import Testing

private final class Library: @unchecked Sendable {
    let recognizer = MockSpeechRecognizer()
    let engine = MockSummaryEngine()
    let transcription: MockTranscriptionPipeline
    let pipeline: PostRecordingPipeline
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let reporter = MockErrorReporter()
    private var errors: [String] = []
    private var deletions: [ReversibleChange] = []

    private var calls: String { root.appendingPathComponent("calls").path }

    init(debugFiles: Bool = false) throws {
        transcription = MockTranscriptionPipeline(recognizers: [recognizer])
        transcription.stubbedResult = PipelineResult(
            labeledWords: [
                LabeledWord(word: TranscriptionWord(text: "I think that after the review we", startTime: 0, endTime: 1), speaker: "S1"),
                LabeledWord(word: TranscriptionWord(text: "right", startTime: 1.1, endTime: 1.5), speaker: "S2"),
                LabeledWord(word: TranscriptionWord(text: "should ship the beta.", startTime: 1.6, endTime: 3), speaker: "S1")
            ],
            speakers: ["S1", "S2"], duration: 3,
            attributionDebug: .init(noiseFloor: 0, micEnergyThreshold: 0, wordAttributions: [], diarizeRemappings: [], echoFilterDecisions: [])
        )
        engine.stubbedSummary = "The group agreed to ship the beta after the review."
        pipeline = PostRecordingPipeline(
            transcriber: Transcriber(pipeline: transcription, savesDebugFiles: debugFiles),
            summarizer: Summarizer(engine: engine, saveSummaryDebug: debugFiles), mlxEngine: nil, errorReporter: reporter,
            hostVoiceprint: HostVoiceprintManager(storagePath: root.path + "/host_voiceprint.json")
        )
        try FileManager.default.createDirectory(atPath: calls, withIntermediateDirectories: true)
        pipeline.memoryAdmission = { .init(pressure: .normal, availableBytes: .max, requiredBytes: $0) }
        pipeline.makeRetranscriber = { [transcription] _, _ in Transcriber(pipeline: transcription) }
        pipeline.saveResummarizeQueue = { _ in /* no-op */ }
        pipeline.onError = { [weak self] title, _ in self?.errors.append(title) }
    }

    var files: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: calls)) ?? []).sorted()
    }

    var messages: [String] {
        pipeline.queue.sync { errors + reporter.reportedErrors.map(\.1) + reporter.notifications.map(\.title) }
    }

    var hasPendingWork: Bool { pipeline.queue.sync { pipeline.cachedStatus.hasPendingWork } }

    func recording(_ stamp: String = "2026-12-01_10-00-00", title: String? = nil) throws -> String {
        let mergedPath = calls + "/\(stamp)_merged.m4a"
        try Data("sound".utf8).write(to: URL(fileURLWithPath: mergedPath))
        RecordingMetadataStore.saveUserTitle(title, to: PathUtils.metaPath(for: mergedPath))
        return mergedPath
    }

    func tracks() throws -> (mic: String, system: String, mergedPath: String) {
        let paths = ["mic.wav", "system.wav", "merged.m4a"].map { calls + "/2026-12-01_10-00-00_" + $0 }
        let minute = Data(count: 60 * 48_000 * 2)
        for path in paths.prefix(2) {
            let writer = WAVWriter()
            try writer.start(at: path, sampleRate: 48_000, channels: 1, bitsPerSample: 16)
            try writer.write(minute)
            try writer.stop()
        }
        return (paths[0], paths[1], paths[2])
    }

    func title(of mergedPath: String) -> String? {
        RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))?.title
    }

    func delete(_ mergedPath: String, pipelineHears: Bool = true) {
        deletions.append(ReversibleChange.record(registry: nil) {
            $0.deleteRecording(mergedPath, pipeline: pipelineHears ? pipeline : nil)
        })
        if pipelineHears { _ = pipeline.status }
    }

    func deleteAudio(of mergedPath: String) {
        deletions.append(ReversibleChange.record(registry: nil) { $0.deleteAudio(mergedPath) })
    }

    func undo() {
        _ = deletions.removeLast().revert(registry: nil)
    }

    func finish(_ jobs: Int = 1, _ start: () -> Void) async {
        let (done, finished) = AsyncStream<Void>.makeStream()
        pipeline.onWorkComplete = { finished.yield() }
        start()
        for await _ in done.prefix(jobs) { /* no-op */ }
    }

    func transcribe(_ mergedPath: String) async {
        await finish { pipeline.transcribe(mergedPath: mergedPath) }
    }

    func transcribeAndSummarize(_ mergedPath: String) async {
        await finish(2) { pipeline.transcribe(mergedPath: mergedPath) }
    }

    func transcribeAgain(_ mergedPath: String) {
        let settings = RecordingMetadata.STTSettings(model: STTModel.allCases[0].rawValue, language: nil)
        pipeline.retranscribe(mergedPath: mergedPath, settings: settings, globalConfig: Config())
    }

    func remove() {
        transcription.whileRunning = nil
        recognizer.loadGate = nil
        engine.whileRunning = nil
        try? FileManager.default.removeItem(atPath: calls)
        try? FileManager.default.createDirectory(atPath: calls, withIntermediateDirectories: true)
        deletions.forEach { _ = $0.revert(registry: nil) }
        try? FileManager.default.removeItem(at: root)
    }
}

@Suite("Deleted recording", .timeLimit(.minutes(1)))
struct DeletedRecordingTests {
    @Test(arguments: [true, false]) func aRecordingDeletedDuringItsTranscriptionStaysDeleted(pipelineHears: Bool) async throws {
        let library = try Library(debugFiles: true)
        defer { library.remove() }
        let mergedPath = try library.recording()
        library.transcription.whileRunning = { library.delete(mergedPath, pipelineHears: pipelineHears) }

        await library.transcribe(mergedPath)

        #expect(library.files.isEmpty)
        #expect(library.messages.isEmpty)
        #expect(library.engine.summarizeCallCount == 0)
    }

    @Test(arguments: [true, false]) func aRecordingDeletedWhileTheModelLoadsFailsWithoutAMessage(pipelineHears: Bool) async throws {
        let library = try Library()
        defer { library.remove() }
        let mergedPath = try library.recording()
        library.recognizer.loadGate = { _ in library.delete(mergedPath, pipelineHears: pipelineHears) }
        library.transcription.shouldThrow = true

        await library.transcribe(mergedPath)

        #expect(library.files.isEmpty)
        #expect(library.messages.isEmpty)
    }

    @Test(arguments: [true, false]) func aRecordingDeletedDuringItsSummaryStaysDeleted(pipelineHears: Bool) async throws {
        let library = try Library(debugFiles: true)
        defer { library.remove() }
        let mergedPath = try library.recording()
        library.engine.whileRunning = { library.delete(mergedPath, pipelineHears: pipelineHears) }

        await library.transcribeAndSummarize(mergedPath)

        #expect(library.files.isEmpty)
        #expect(library.messages == ["Transcription Complete"])
    }

    @Test func aRecordingDeletedWhileItsTracksAreJoinedStaysDeletedWithoutAnError() async throws {
        let library = try Library()
        defer { library.remove() }
        let (mic, system, mergedPath) = try library.tracks()
        let join = Task.detached { try await AudioMerger().merge(micPath: mic, systemPath: system, outputPath: mergedPath) }
        while !FileManager.default.fileExists(atPath: mergedPath) { try await Task.sleep(for: .milliseconds(1)) }

        library.delete(mergedPath)
        try await join.value

        #expect(library.files.isEmpty)
    }

    @Test func undoBringsBackTheRecordingWithTheTitleOfTheUser() async throws {
        let library = try Library()
        defer { library.remove() }
        let mergedPath = try library.recording(title: "Planning")
        library.engine.whileRunning = { library.delete(mergedPath) }
        await library.transcribeAndSummarize(mergedPath)

        library.undo()

        #expect(library.files == ["merged.m4a", "meta.yaml", "transcript.srt"].map { "2026-12-01_10-00-00_" + $0 })
        #expect(library.title(of: mergedPath) == "Planning")
    }

    @Test func aRestoredRecordingIsProcessedAgain() async throws {
        let library = try Library()
        defer { library.remove() }
        let mergedPath = try library.recording()
        library.transcription.whileRunning = { library.delete(mergedPath) }
        await library.transcribe(mergedPath)
        library.transcription.whileRunning = nil
        library.undo()

        await library.transcribeAndSummarize(mergedPath)

        #expect(library.files == ["merged.m4a", "meta.yaml", "summary.md", "transcript.srt"].map { "2026-12-01_10-00-00_" + $0 })
        #expect(library.messages == ["Transcription Complete", "Summary Complete"])
    }

    @Test func aTranscriptionStoppedByADeletionWritesNothingAfterUndoEither() async throws {
        let library = try Library()
        defer { library.remove() }
        let mergedPath = try library.recording()
        library.transcription.whileRunning = {
            library.delete(mergedPath)
            library.undo()
        }

        await library.transcribe(mergedPath)

        #expect(library.files == ["merged.m4a", "meta.yaml"].map { "2026-12-01_10-00-00_" + $0 })
        #expect(library.messages.isEmpty)
    }

    @Test func aRepeatedTranscriptionStoppedByADeletionWritesNothingAfterUndoEither() async throws {
        let library = try Library()
        defer { library.remove() }
        let mergedPath = try library.recording()
        library.transcription.whileRunning = {
            library.delete(mergedPath)
            library.undo()
        }

        await library.finish { library.transcribeAgain(mergedPath) }

        #expect(library.files == ["merged.m4a", "meta.yaml"].map { "2026-12-01_10-00-00_" + $0 })
        #expect(library.messages.isEmpty)
    }

    @Test func aSummaryStoppedByADeletionWritesNothingAfterUndoEither() async throws {
        let library = try Library()
        defer { library.remove() }
        let mergedPath = try library.recording()
        library.engine.whileRunning = {
            library.delete(mergedPath)
            library.undo()
        }

        await library.transcribeAndSummarize(mergedPath)

        #expect(library.files == ["merged.m4a", "meta.yaml", "transcript.srt"].map { "2026-12-01_10-00-00_" + $0 })
        #expect(library.messages == ["Transcription Complete"])
    }

    @Test func aSummaryStoppedByADeletionDoesNotCountAsACrash() async throws {
        let library = try Library()
        defer { library.remove() }
        let mergedPath = try library.recording()
        library.engine.whileRunning = { library.delete(mergedPath) }
        await library.transcribeAndSummarize(mergedPath)

        library.undo()

        let details = RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))
        #expect((details?.processing?.summaryAttempts ?? 0) == 0)
    }

    @Test func deletingAWaitingRecordingLeavesTheRunningOneAndTheRestOfTheQueue() async throws {
        let library = try Library()
        defer { library.remove() }
        let running = try library.recording("2026-12-01_10-00-00")
        let deleted = try library.recording("2026-12-01_11-00-00")
        let waiting = try library.recording("2026-12-01_12-00-00")
        library.pipeline.disableSummarization()
        library.transcription.whileRunning = { library.delete(deleted) }

        await library.finish(2) {
            library.pipeline.queue.suspend()
            [running, deleted, waiting].forEach(library.transcribeAgain)
            library.pipeline.queue.resume()
        }

        #expect(library.files == [
            "2026-12-01_10-00-00_merged.m4a", "2026-12-01_10-00-00_meta.yaml", "2026-12-01_10-00-00_transcript.srt",
            "2026-12-01_12-00-00_merged.m4a", "2026-12-01_12-00-00_meta.yaml", "2026-12-01_12-00-00_transcript.srt"
        ])
        #expect(!library.hasPendingWork)
    }

    @Test func aDeletedRecordingWaitsForMemoryNoLonger() throws {
        let library = try Library()
        defer { library.remove() }
        let mergedPath = try library.recording()
        library.pipeline.memoryAdmission = { .init(pressure: .critical, availableBytes: 0, requiredBytes: $0) }
        library.pipeline.transcribe(mergedPath: mergedPath)
        #expect(library.pipeline.status.memoryDeferredPaths == [mergedPath])

        library.delete(mergedPath)

        #expect(!library.hasPendingWork)
    }

    @Test func aDeletedRecordingLeavesTheQueueOfSummaries() throws {
        let library = try Library()
        defer { library.remove() }
        let mergedPath = try library.recording()
        library.pipeline.memoryAdmission = { .init(pressure: .critical, availableBytes: 0, requiredBytes: $0) }
        library.pipeline.resummarize(
            mergedPath: mergedPath, srtPath: PathUtils.transcriptPath(for: mergedPath),
            settings: .init(model: Config.defaultSummaryModel, language: nil, customPrompt: nil), globalConfig: Config()
        )
        #expect(library.pipeline.status.queuedResummarizePaths == [mergedPath])

        library.delete(mergedPath)

        #expect(!library.hasPendingWork)
    }

    @Test func aSummaryGivesNoMessageWhenItsRecordingIsDeletedBeforeTheTranscriptIsRead() throws {
        let library = try Library()
        defer { library.remove() }
        let mergedPath = try library.recording()
        library.pipeline.saveResummarizeQueue = { _ in library.delete(mergedPath, pipelineHears: false) }

        library.pipeline.resummarize(
            mergedPath: mergedPath, srtPath: PathUtils.transcriptPath(for: mergedPath),
            settings: .init(model: Config.defaultSummaryModel, language: nil, customPrompt: nil), globalConfig: Config()
        )

        #expect(library.messages.isEmpty)
    }

    @Test func aRestoredRecordingIsNoLongerMarkedAsFailed() async throws {
        let library = try Library()
        defer { library.remove() }
        let mergedPath = try library.recording()
        library.recognizer.shouldThrow = true
        await library.transcribe(mergedPath)
        library.delete(mergedPath)

        library.undo()

        #expect(library.pipeline.status.failedPaths.isEmpty)
    }

    @Test func deletingOnlyTheAudioKeepsTheTranscriptionGoing() async throws {
        let library = try Library()
        defer { library.remove() }
        let mergedPath = try library.recording()
        library.transcription.whileRunning = { library.deleteAudio(of: mergedPath) }

        await library.transcribeAndSummarize(mergedPath)

        #expect(library.files == ["meta.yaml", "summary.md", "transcript.srt"].map { "2026-12-01_10-00-00_" + $0 })
    }

    @Test func aLockedRecordingIsTranscribedAndSummarizedAgainAndStaysLocked() async throws {
        let library = try Library()
        defer { library.remove() }
        let mergedPath = try library.recording()
        try RecordingFiles.setLocked(true, mergedPath)
        library.transcription.whileRunning = { library.delete(mergedPath) }

        await library.finish(2) { library.transcribeAgain(mergedPath) }

        #expect(library.files == ["locked", "merged.m4a", "meta.yaml", "summary.md", "transcript.srt"].map { "2026-12-01_10-00-00_" + $0 })
        #expect(!library.hasPendingWork)
    }

    @Test func aTitleSavedAfterTheDeletionCreatesNoFile() throws {
        let library = try Library()
        defer { library.remove() }
        let mergedPath = try library.recording()
        library.delete(mergedPath)

        RecordingMetadataStore.saveUserTitle("Late", to: PathUtils.metaPath(for: mergedPath))

        #expect(library.files.isEmpty)
    }

    @Test func aLateMessageOfTheBrowserExtensionCreatesNoFile() throws {
        let library = try Library()
        defer { library.remove() }
        let mergedPath = try library.recording()
        let timeline = CallTimelineStore()
        timeline.setActiveRecording(mergedPath: mergedPath)
        timeline.setActiveRecording(mergedPath: nil)
        library.delete(mergedPath)

        timeline.ingest(["payload": ["host": "meet.google.com"]], from: "test")

        #expect(library.files.isEmpty)
    }
}
