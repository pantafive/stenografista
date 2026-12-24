import Foundation
@testable import Stenografista
import Testing

private struct FolderFactory: RecordingSessionFactory {
    let recordingPrefix: String
    let session = MockSession()

    func makeSession(config _: Config) -> (session: AudioCaptureDelegate & SessionLifecycle, micPath: String, systemPath: String) {
        (session, recordingPrefix + "_mic.wav", recordingPrefix + "_system.wav")
    }

    func makeAudioCapture(config _: Config) -> AudioCapture { MockAudioCapture() }
    func makeMicRecorder(config _: Config) -> MicRecording { MockMicRecorder() }
}

@MainActor
private final class Library {
    let folder = NSTemporaryDirectory() + "row-life-\(UUID().uuidString)"
    let recording: String
    let earlier: String
    let factory: FolderFactory
    let pipeline: MockPostRecordingPipeline
    let app: App
    let window: RecordingManagerWindow

    init(realPipeline: PostRecordingPipeline? = nil, transcriptionEnabled: Bool = true) throws {
        pipeline = MockPostRecordingPipeline()
        recording = folder + "/2026-12-23_19-17-23_merged.m4a"
        earlier = folder + "/2026-12-22_10-00-00_merged.m4a"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        factory = FolderFactory(recordingPrefix: folder + "/2026-12-23_19-17-23")
        app = App(
            config: Config(outputDirectory: folder, transcriptionEnabled: transcriptionEnabled),
            micMonitor: MockMicMonitor(), factory: factory,
            pipeline: realPipeline ?? pipeline, errorReporter: MockErrorReporter()
        )
        window = RecordingManagerWindow(app: app)
        try Data().write(to: URL(fileURLWithPath: earlier))
        try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_782_000_000)], ofItemAtPath: earlier)
    }

    deinit { try? FileManager.default.removeItem(atPath: folder) }

    func write(_ suffixes: String...) throws {
        for suffix in suffixes { try Data().write(to: URL(fileURLWithPath: factory.recordingPrefix + suffix)) }
    }

    func start() -> MockSession {
        app.queue.sync { app.startRecording(autoStop: false) }
        factory.session.holdsMerge = true
        return factory.session
    }

    func finishMerge(of session: MockSession, saved: Bool) throws {
        let finish = try #require(session.heldMerge)
        finish(saved ? recording : nil)
        app.queue.sync { #expect(app._recordingsBeingSaved == 0) }
    }

    func expectRow(_ text: String?, playable: Bool) throws {
        let items = RecordingItem.scanLibrary(folder, capturing: app.capturing)
        #expect(items.map(\.mergedPath) == [recording, earlier])
        let row = try #require(items.first)
        #expect(RecordingCellView.statusText(for: window.pipelineState(for: row)) == text)
        #expect(row.hasAudio == playable)
    }
}

@MainActor @Suite("The row of a recording never leaves the list")
struct RecordingRowLifeTests {
    @Test func rowIsThereFromTheStartToTheFinishedSummary() throws {
        let library = try Library()
        let session = library.start()
        try library.expectRow("Recording\u{2026}", playable: false)
        try library.write("_mic.wav", "_system.wav")
        try library.expectRow("Recording\u{2026}", playable: false)

        library.app.queue.sync { library.app.stopRecordingAsync() }
        try library.expectRow("Merging audio\u{2026}", playable: false)
        try library.write("_merged.m4a")
        try library.expectRow("Merging audio\u{2026}", playable: false)

        try library.finishMerge(of: session, saved: true)
        try library.expectRow("Waiting to transcribe", playable: true)
        library.pipeline.status = MockPostRecordingPipeline.statusOf(waitingForMemory: [library.recording])
        try library.expectRow("Waiting for memory", playable: true)
        library.pipeline.status = MockPostRecordingPipeline.statusOf(library.recording, isTranscribing: true)
        try library.expectRow("Transcribing\u{2026}", playable: true)
        try library.write("_transcript.srt")
        library.pipeline.status = MockPostRecordingPipeline.statusOf(library.recording, isSummarizing: true)
        try library.expectRow("Summarizing\u{2026}", playable: true)
        try library.write("_summary.md")
        library.pipeline.status = MockPostRecordingPipeline.statusOf()
        try library.expectRow(nil, playable: true)
    }

    @Test(arguments: [(4, 0), (2, .max), (1, 0)] as [(Int32, UInt64)])
    func rowWaitsForMemoryOnAMacThatIsShortOfIt(pressure: Int32, availableBytes: UInt64) throws {
        let pipeline = PostRecordingPipeline(
            transcriber: Transcriber(pipeline: MockTranscriptionPipeline(recognizers: [MockSpeechRecognizer()])),
            summarizer: nil, mlxEngine: nil, errorReporter: MockErrorReporter()
        )
        pipeline.memoryAdmission = {
            MemoryPressureGuard.Admission(
                pressure: MemoryPressureGuard.PressureLevel(rawValue: pressure), availableBytes: availableBytes, requiredBytes: $0
            )
        }
        defer { pipeline.stop() }
        let library = try Library(realPipeline: pipeline)
        let session = library.start()
        try library.write("_mic.wav", "_system.wav")
        try library.expectRow("Recording\u{2026}", playable: false)
        library.app.queue.sync { library.app.stopRecordingAsync() }
        try library.expectRow("Merging audio\u{2026}", playable: false)
        try library.write("_merged.m4a")
        try library.finishMerge(of: session, saved: true)
        #expect(pipeline.status.memoryDeferredPaths == [library.recording])
        try library.expectRow("Waiting for memory", playable: true)
    }

    @Test func rowStaysWhenTheTwoSidesCannotBeJoined() throws {
        let library = try Library()
        let session = library.start()
        try library.write("_mic.wav", "_system.wav")
        library.app.queue.sync { library.app.stopRecordingAsync() }
        try library.finishMerge(of: session, saved: false)
        try library.expectRow("Waiting to transcribe", playable: false)
        library.pipeline.status = MockPostRecordingPipeline.statusOf(library.recording, isMerging: true)
        try library.expectRow("Merging audio\u{2026}", playable: false)
        library.pipeline.status = MockPostRecordingPipeline.statusOf(failed: [library.recording])
        try library.expectRow("Failed", playable: false)
    }

    @Test func rowShowsTheMergeWhileTheAppQuits() throws {
        let library = try Library()
        let session = library.start()
        try library.write("_mic.wav", "_system.wav")
        library.app.queue.sync { library.app._isMonitoring = true }
        library.app.stop(waitForTranscription: false)
        #expect(!library.app.isMonitoring)
        try library.expectRow("Merging audio\u{2026}", playable: false)
        try library.write("_merged.m4a")
        try library.expectRow("Merging audio\u{2026}", playable: false)
        try library.finishMerge(of: session, saved: true)
        try library.expectRow("Waiting to transcribe", playable: true)
        #expect(library.pipeline.transcribedPaths == [library.recording])
    }

    @Test func rowWaitsForNothingWhenTranscriptionIsOff() throws {
        let library = try Library(transcriptionEnabled: false)
        try library.write("_merged.m4a")
        try library.expectRow(nil, playable: true)
        library.pipeline.status = MockPostRecordingPipeline.statusOf(library.recording, isTranscribing: true)
        try library.expectRow("Transcribing\u{2026}", playable: true)
    }

    @Test(arguments: [["_merged.m4a"], ["_merged.m4a", "_transcript.srt"]])
    func rowStaysAfterAFailedOrSkippedStep(files: [String]) throws {
        let library = try Library()
        for file in files { try library.write(file) }
        library.pipeline.status = MockPostRecordingPipeline.statusOf(failed: [library.recording])
        try library.expectRow("Failed", playable: true)
        library.pipeline.status = MockPostRecordingPipeline.statusOf(cancelled: [library.recording])
        try library.expectRow("Skipped", playable: true)
    }

    @Test func discardedRecordingLeavesNoRow() throws {
        let library = try Library()
        _ = library.start()
        try library.write("_mic.wav", "_system.wav")
        library.app.queue.sync { library.app.discardRecordingInternal() }
        let items = RecordingItem.scanLibrary(library.folder, capturing: library.app.capturing)
        #expect(items.map(\.mergedPath) == [library.earlier])
    }

    @Test func unfinishedRecordingIsShownOnlyInTheLibrary() throws {
        let library = try Library()
        _ = library.start()
        try library.write("_mic.wav", "_system.wav")
        #expect(RecordingItem.scanDirectoryFast(library.folder).map(\.mergedPath) == [library.earlier])
    }
}
