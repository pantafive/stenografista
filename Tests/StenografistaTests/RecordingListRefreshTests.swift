import Foundation
@testable import Stenografista
import Testing

private final class LibraryRefreshes: @unchecked Sendable {
    private static let source = DispatchSpecificKey<UUID>()
    private let lock = NSLock()
    private var posted = 0
    private var observer: NSObjectProtocol?

    init(of app: App) {
        let id = UUID()
        app.queue.setSpecific(key: Self.source, value: id)
        observer = NotificationCenter.default.addObserver(
            forName: App.pipelineDidCompleteWorkNotification, object: nil, queue: nil
        ) { [weak self] _ in
            guard let self, DispatchQueue.getSpecific(key: Self.source) == id else { return }
            self.lock.withLock { self.posted += 1 }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    var total: Int { lock.withLock { posted } }
}

private func notEnoughMemory(_ requiredBytes: UInt64) -> MemoryPressureGuard.Admission {
    MemoryPressureGuard.Admission(pressure: .critical, availableBytes: 0, requiredBytes: requiredBytes)
}

@Suite("The open library is told about every step of a recording", .serialized)
struct RecordingListRefreshTests {
    @Test(arguments: [true, false])
    func listIsRefreshedAtEveryStepWithoutWaitingForTranscription(transcriptionOn: Bool) throws {
        let recognizer = MockSpeechRecognizer()
        let pipeline = PostRecordingPipeline(
            transcriber: Transcriber(pipeline: MockTranscriptionPipeline(recognizers: [recognizer])),
            summarizer: nil, mlxEngine: nil, errorReporter: MockErrorReporter()
        )
        pipeline.memoryAdmission = notEnoughMemory
        defer { pipeline.stop() }
        let factory = MockRecordingFactory()
        let app = App(
            config: Config(transcriptionEnabled: transcriptionOn, summaryEnabled: false),
            micMonitor: MockMicMonitor(), factory: factory,
            pipeline: transcriptionOn ? pipeline : nil, errorReporter: MockErrorReporter()
        )
        let refreshes = LibraryRefreshes(of: app)

        app.queue.sync { app.startRecording(autoStop: false) }
        #expect(refreshes.total == 1)
        let session = try #require(factory.lastSession)
        session.holdsMerge = true
        app.queue.sync { app.stopRecordingAsync() }
        #expect(refreshes.total == 2)

        let finishMerge = try #require(session.heldMerge)
        finishMerge("/tmp/test_merged.m4a")
        #expect(app.queue.sync { app._recordingsBeingSaved } == 0)
        #expect(refreshes.total == 3)
        #expect(pipeline.status.memoryDeferredPaths == (transcriptionOn ? ["/tmp/test_merged.m4a"] : []))
        #expect(recognizer.loadModelsCallCount == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func listIsRefreshedWhenALaterAttemptJoinsTheTwoSides() async throws {
        let library = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("list-refresh-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: library) }
        for side in ["mic", "system"] {
            let path = library + "/2026-12-23_19-17-23_\(side).wav"
            let writer = WAVWriter()
            try writer.start(at: path, sampleRate: 48000, channels: 1, bitsPerSample: 16)
            try writer.write(Data(repeating: 1, count: 96000))
            try writer.stop()
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: path)
        }

        let pipeline = PostRecordingPipeline(
            transcriber: Transcriber(pipeline: MockTranscriptionPipeline(recognizers: [MockSpeechRecognizer()])),
            summarizer: nil, mlxEngine: nil, errorReporter: MockErrorReporter()
        )
        pipeline.memoryAdmission = notEnoughMemory
        let (deferrals, deferred) = AsyncStream<Void>.makeStream()
        var refreshes = 0
        pipeline.onWorkComplete = { refreshes += 1 }
        pipeline.onError = { _, _ in deferred.yield() }
        pipeline.start(config: Config(outputDirectory: library, summaryEnabled: false))
        defer { pipeline.stop() }
        var waiting = deferrals.makeAsyncIterator()
        await waiting.next()

        #expect(pipeline.queue.sync { refreshes } == 1)
        #expect(RecordingItem.scanDirectoryFast(library).map(\.timestampString) == ["2026-12-23_19-17-23"])
    }
}
