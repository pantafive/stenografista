import AppKit
@testable import Stenografista
import Testing

private let oldSummary = "The team agreed to ship the beta after the review."
private let newSummary = "Everyone gets the beta on Monday, once the review is done."
private let newTitle = "Shipping the beta on Monday"
private let oldTranscript = """
    1
    00:00:00,000 --> 00:00:03,000
    [You] I think that we should ship the beta to everyone on Monday.

    2
    00:00:03,500 --> 00:00:05,000
    [S2] Yes, but only after the review.

    """

@MainActor
private final class Library {
    let mergedPath: String
    let config: Config
    let transcription = MockTranscriptionPipeline(recognizers: [MockSpeechRecognizer()])
    let pipeline: PostRecordingPipeline
    let window: RecordingManagerWindow
    private let app: App
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kept-summary-\(UUID().uuidString)")

    init(summaryEnabled: Bool, autoSummary: Bool = true, titleModel: Bool = false) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        mergedPath = folder.path + "/2026-12-01_10-00-00_merged.m4a"
        config = Config(outputDirectory: folder.path, summaryEnabled: summaryEnabled)
        let words = String(repeating: "I think that after the review we should ship the beta to everyone on Monday. ", count: 3)
        transcription.stubbedResult = PipelineResult(
            labeledWords: [LabeledWord(word: TranscriptionWord(text: words, startTime: 0, endTime: 5), speaker: "S1")],
            speakers: ["S1"], duration: 5
        )
        let engine = MockSummaryEngine()
        engine.stubbedSummary = newSummary
        pipeline = PostRecordingPipeline(
            transcriber: Transcriber(pipeline: transcription),
            summarizer: summaryEnabled ? Summarizer(engine: engine) : nil, mlxEngine: nil, errorReporter: MockErrorReporter(),
            hostVoiceprint: HostVoiceprintManager(storagePath: folder.path + "/host_voiceprint.json")
        )
        pipeline.memoryAdmission = { .init(pressure: .normal, availableBytes: .max, requiredBytes: $0) }
        pipeline.makeRetranscriber = { [transcription] _, _ in Transcriber(pipeline: transcription) }
        pipeline.isTitleModelAvailable = { titleModel }
        pipeline.askTitleModel = { _, _ in
            guard titleModel else { throw CancellationError() }
            return newTitle
        }
        pipeline.saveResummarizeQueue = { _ in /* no-op */ }
        app = App(
            config: config, micMonitor: MockMicMonitor(), factory: MockRecordingFactory(), pipeline: pipeline,
            errorReporter: MockErrorReporter()
        )
        window = RecordingManagerWindow(app: app)
        window.isTitleModelAvailable = { titleModel }
        try Data("sound".utf8).write(to: URL(fileURLWithPath: mergedPath))
        try oldTranscript.write(toFile: PathUtils.transcriptPath(for: mergedPath), atomically: true, encoding: .utf8)
        try oldSummary.write(toFile: PathUtils.summaryPath(for: mergedPath), atomically: true, encoding: .utf8)
        var details = RecordingMetadata(createdAt: Date(timeIntervalSince1970: 1_782_000_000))
        details.title = "Old title"
        details.autoSummary = autoSummary
        details.speakers = ["You": .init(), "S2": .init()]
        try RecordingMetadataStore.save(details, to: PathUtils.metaPath(for: mergedPath))
        window.buildWindow(tab: .recordings, present: false)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    var summary: String? { try? String(contentsOfFile: PathUtils.summaryPath(for: mergedPath), encoding: .utf8) }
    var transcript: String? { try? String(contentsOfFile: PathUtils.transcriptPath(for: mergedPath), encoding: .utf8) }
    var title: String? { RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))?.title }

    func transcribeAgain() async {
        let (done, finished) = AsyncStream<Void>.makeStream()
        pipeline.onWorkComplete = { finished.yield() }
        pipeline.retranscribe(
            mergedPath: mergedPath, settings: .init(model: STTModel.allCases[0].rawValue, language: nil), globalConfig: config)
        for await _ in done.prefix(1) { /* no-op */ }
    }

    func transcribeAgainMessage() async throws -> String {
        try await wait { !self.window.filteredItems.isEmpty }
        window.updateSelection(itemIndex: 0)
        window.capturesSheets = true
        window.retranscribe()
        func texts(in view: NSView) -> [String] {
            ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts)
        }
        let content = try #require(window.capturedSheet?.contentView)
        return texts(in: content).joined(separator: "\n")
    }

    func wait(until isDone: () -> Bool) async throws {
        while !isDone() { try await Task.sleep(for: .milliseconds(5)) }
    }
}

@MainActor @Suite("A summary is deleted only when a new one follows", .timeLimit(.minutes(1)))
struct KeptSummaryTests {
    @Test(arguments: [false, true])
    func bug_assignAsHostAndItsUndoLeaveTheSummaryAlone(summaryEnabled: Bool) async throws {
        let library = try Library(summaryEnabled: summaryEnabled)

        library.window.makeHost(labels: ["S2"], mergedPath: library.mergedPath, speakerName: "Speaker 2")
        try await library.wait { library.window.changeUndoManager.canUndo }
        #expect(library.transcript?.contains("[S2] I think") == true)
        #expect(library.transcript?.contains("[You] Yes") == true)
        #expect(library.summary == oldSummary)

        library.window.changeUndoManager.undo()
        try await library.wait { library.transcript == oldTranscript }
        library.window.changeQueue.sync { /* the rest of the undo */ }
        #expect(library.summary == oldSummary)
        #expect(library.title == "Old title")
    }

    @Test(arguments: [(false, true), (true, false)])
    func bug_transcribeAgainKeepsTheSummaryAndTitleWhenNoNewOnesFollow(summaryEnabled: Bool, autoSummary: Bool) async throws {
        let library = try Library(summaryEnabled: summaryEnabled, autoSummary: autoSummary)
        #expect(try await library.transcribeAgainMessage().contains("The summary and title stay as they are."))

        await library.transcribeAgain()

        #expect(library.transcript?.contains("after the review we should ship") == true)
        #expect(library.summary == oldSummary)
        #expect(library.title == "Old title")
    }

    @Test(arguments: [(false, true), (true, false)])
    func transcribeAgainKeepsTheSummaryAndWritesANewTitleWhenOnlyATitleFollows(summaryEnabled: Bool, autoSummary: Bool) async throws {
        let library = try Library(summaryEnabled: summaryEnabled, autoSummary: autoSummary, titleModel: true)
        #expect(try await library.transcribeAgainMessage()
            .contains("The transcript is replaced and the title is written again. The summary stays as it is."))

        await library.transcribeAgain()
        try await library.wait { library.title == newTitle }

        #expect(library.summary == oldSummary)
    }

    @Test func transcribeAgainWithSummariesOnDropsTheOldSummaryAndTitleAndWritesANewSummary() async throws {
        let library = try Library(summaryEnabled: true)
        #expect(try await library.transcribeAgainMessage().contains("The summary and title are written again."))
        let summaryPath = PathUtils.summaryPath(for: library.mergedPath)
        var summaryWasThere = true
        library.transcription.whileRunning = { summaryWasThere = FileManager.default.fileExists(atPath: summaryPath) }

        await library.transcribeAgain()
        try await library.wait { library.summary != nil }

        #expect(!summaryWasThere)
        #expect(library.summary == newSummary)
        #expect(library.title != "Old title")
    }
}
