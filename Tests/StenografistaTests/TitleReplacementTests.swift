import AppKit
import Foundation
@testable import Stenografista
import Testing

private let alpha = String(repeating: "the group agreed to ship the alpha version to a small set of users first ", count: 5)
private let beta = String(repeating: "the group agreed to ship the beta version to a small set of users first ", count: 5)

private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiting = 0
    var arrivals: Int { lock.withLock { waiting } }
    var hasArrivals: Bool { arrivals > 0 }
    func open() { lock.withLock { isOpen = true } }
    func pass() async {
        lock.withLock { waiting += 1 }
        while !lock.withLock({ isOpen }) { try? await Task.sleep(for: .milliseconds(5)) }
    }
}

private typealias Answer = @Sendable (_ prompt: String, _ asksForTitle: Bool) async throws -> String

private func engine(_ answer: @escaping Answer) -> MockSummaryEngine {
    let engine = MockSummaryEngine()
    engine.answer = { try await answer($0, $0.contains("Write a title")) }
    return engine
}

private final class Recording: @unchecked Sendable {
    let folder = NSTemporaryDirectory() + "title-replacement-\(UUID().uuidString)"
    let pipeline: PostRecordingPipeline
    private let transcription = MockTranscriptionPipeline(recognizers: [MockSpeechRecognizer()])
    var mergedPath: String { folder + "/2026-12-11_15-33-00_merged.m4a" }
    var metaPath: String { PathUtils.metaPath(for: mergedPath) }
    var title: String? { RecordingMetadataStore.load(from: metaPath)?.title }
    var summary: String? { text(PathUtils.summaryPath(for: mergedPath)) }
    var transcript: String? { text(PathUtils.transcriptPath(for: mergedPath)) }

    init(_ answer: Answer? = nil) throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        pipeline = PostRecordingPipeline(
            transcriber: Transcriber(pipeline: transcription),
            summarizer: answer.map { Summarizer(engine: engine($0)) }, mlxEngine: nil, errorReporter: MockErrorReporter(),
            hostVoiceprint: HostVoiceprintManager(storagePath: folder + "/host_voiceprint.json")
        )
        pipeline.memoryAdmission = { .init(pressure: .normal, availableBytes: .max, requiredBytes: $0) }
        pipeline.saveResummarizeQueue = { _ in /* no-op */ }
        pipeline.makeRetranscriber = { [transcription] _, _ in Transcriber(pipeline: transcription) }
        if let answer { pipeline.makeSummaryEngine = { _ in engine(answer) } }
        try Data().write(to: URL(fileURLWithPath: mergedPath))
        try RecordingMetadataStore.save(RecordingMetadata(), to: metaPath)
        hears(alpha)
    }

    private func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    func hears(_ words: String) {
        transcription.stubbedResult = PipelineResult(
            labeledWords: [LabeledWord(word: TranscriptionWord(text: words, startTime: 0, endTime: 3), speaker: "You")],
            speakers: ["You"], duration: 3
        )
    }

    func transcribeAgain() {
        let settings = RecordingMetadata.STTSettings(model: STTModel.allCases[0].rawValue, language: nil)
        pipeline.retranscribe(mergedPath: mergedPath, settings: settings, globalConfig: Config())
        _ = pipeline.status
    }

    func summarizeAgain(language: String?) {
        try? FileManager.default.removeItem(atPath: PathUtils.summaryPath(for: mergedPath))
        let settings = RecordingMetadata.SummarySettings(model: Config.defaultSummaryModel, language: language, customPrompt: nil)
        pipeline.resummarize(
            mergedPath: mergedPath, srtPath: PathUtils.transcriptPath(for: mergedPath), settings: settings, globalConfig: Config()
        )
        _ = pipeline.status
    }

    func until(_ condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    func untilIdle() async throws {
        try await until {
            let status = pipeline.status
            return !status.isTranscribing && !status.isSummarizing && status.queuedRetranscribePaths.isEmpty
                && status.queuedResummarizePaths.isEmpty
        }
    }

    @MainActor func openWindow(
        on pipeline: PostRecordingPipeline? = nil, summaryEnabled: Bool = false
    ) -> (app: App, window: RecordingManagerWindow, config: Config) {
        var config = Config(transcriptionEnabled: false, summaryEnabled: summaryEnabled)
        config.workdirOverride = folder
        let app = App(
            config: config, micMonitor: MockMicMonitor(), factory: MockRecordingFactory(), pipeline: pipeline ?? self.pipeline,
            errorReporter: MockErrorReporter()
        )
        let window = RecordingManagerWindow(app: app)
        window.capturesSheets = true
        window.buildWindow(tab: .recordings, present: false)
        return (app, window, config)
    }

    func remove() {
        pipeline.stop()
        try? FileManager.default.removeItem(atPath: folder)
    }
}

@Suite("A title belongs to the transcript and language it was made from", .timeLimit(.minutes(1)))
struct TitleReplacementTests {
    private static let describe: Answer = { prompt, asksForTitle in
        let topic = prompt.contains("beta") ? "beta" : "alpha"
        return asksForTitle ? "Shipping the \(topic) version" : "The group agreed to ship the \(topic) version first."
    }

    @Test func summaryIsWrittenWhenItsTitleFails() async throws {
        let recording = try Recording { prompt, asksForTitle in
            if asksForTitle { throw MockSummaryError.summarizeFailed }
            return try await Self.describe(prompt, asksForTitle)
        }
        defer { recording.remove() }

        recording.pipeline.transcribe(mergedPath: recording.mergedPath)
        try await recording.until { recording.transcript != nil }
        try await recording.untilIdle()

        #expect(recording.summary?.contains("alpha") == true)
        #expect(recording.title == nil)
    }

    @Test func transcribeAgainDuringTheFirstSummaryReplacesItsTitle() async throws {
        let gate = Gate()
        let recording = try Recording { prompt, asksForTitle in
            await gate.pass()
            return try await Self.describe(prompt, asksForTitle)
        }
        defer { recording.remove() }
        recording.pipeline.transcribe(mergedPath: recording.mergedPath)
        try await recording.until { gate.hasArrivals }

        recording.hears(beta)
        recording.transcribeAgain()
        gate.open()
        try await recording.untilIdle()

        #expect(recording.summary?.contains("beta") == true)
        #expect(recording.title == "Shipping the beta version")
    }

    @Test func transcribeAgainWhileTheOtherModelWritesReplacesItsTitle() async throws {
        let gate = Gate()
        let recording = try Recording()
        defer { recording.remove() }
        let finished = Gate()
        recording.pipeline.askTitleModel = { _, prompt in
            guard prompt.contains("alpha") else { return "Shipping the beta version" }
            await gate.pass()
            Task.detached {
                try? await Task.sleep(for: .milliseconds(200))
                finished.open()
            }
            return "Shipping the alpha version"
        }
        recording.pipeline.transcribe(mergedPath: recording.mergedPath)
        try await recording.until { gate.hasArrivals }

        recording.hears(beta)
        recording.transcribeAgain()
        gate.open()
        await finished.pass()
        try await recording.untilIdle()
        try await recording.until { recording.title != nil }

        #expect(recording.title == "Shipping the beta version")
    }

    @Test func summarizeAgainInAnotherLanguageReplacesTheTitleAndShowsItFirst() async throws {
        let gate = Gate()
        let recording = try Recording { prompt, asksForTitle in
            await gate.pass()
            guard prompt.contains("Polish") else { return try await Self.describe(prompt, asksForTitle) }
            return asksForTitle ? "Wydanie wersji testowej" : "Grupa zgodziła się najpierw wydać wersję testową."
        }
        defer { recording.remove() }
        let shown = Gate()
        recording.pipeline.onWorkComplete = {
            if recording.title == "Wydanie wersji testowej", recording.pipeline.cachedStatus.isSummarizing { shown.open() }
        }
        recording.pipeline.transcribe(mergedPath: recording.mergedPath)
        try await recording.until { gate.hasArrivals }

        RecordingMetadataStore.clearPipelineTitleIfNotUserEdited(at: recording.metaPath)
        recording.summarizeAgain(language: "pl")
        gate.open()
        await shown.pass()
        try await recording.untilIdle()

        #expect(recording.summary?.contains("Grupa") == true)
        #expect(recording.title == "Wydanie wersji testowej")
    }

    @Test(arguments: [("pl", "Grupa", "Wydanie wersji testowej"), ("de", "Gruppe", "Die Testversion kommt")])
    func summarizeAgainWhileItAlreadyRunsIsNotLost(second language: String, summary: String, title: String) async throws {
        let gate = Gate()
        let recording = try Recording { prompt, asksForTitle in
            if prompt.contains("German") {
                if !asksForTitle { await gate.pass() }
                return asksForTitle ? "Die Testversion kommt" : "Die Gruppe will die Testversion zuerst ausliefern."
            }
            guard prompt.contains("Polish") else { return try await Self.describe(prompt, asksForTitle) }
            return asksForTitle ? "Wydanie wersji testowej" : "Grupa zgodziła się najpierw wydać wersję testową."
        }
        defer { recording.remove() }
        recording.pipeline.transcribe(mergedPath: recording.mergedPath)
        try await recording.until { recording.summary != nil }
        try await recording.untilIdle()

        recording.summarizeAgain(language: "de")
        try await recording.until { gate.hasArrivals }
        RecordingMetadataStore.clearPipelineTitleIfNotUserEdited(at: recording.metaPath)
        recording.summarizeAgain(language: language)
        gate.open()
        try await recording.untilIdle()

        #expect(recording.summary?.contains(summary) == true)
        #expect(recording.title == title)
    }

    @Test func titleOfAJobThatFailedGivesWayToTheNextOne() async throws {
        let gate = Gate()
        let recording = try Recording { prompt, asksForTitle in
            if prompt.contains("German") {
                guard asksForTitle else { throw MockSummaryError.summarizeFailed }
                await gate.pass()
                return "Die Testversion kommt"
            }
            guard prompt.contains("Polish") else { return try await Self.describe(prompt, asksForTitle) }
            return asksForTitle ? "Wydanie wersji testowej" : "Grupa zgodziła się najpierw wydać wersję testową."
        }
        defer { recording.remove() }
        recording.pipeline.transcribe(mergedPath: recording.mergedPath)
        try await recording.until { recording.summary != nil }
        try await recording.untilIdle()

        RecordingMetadataStore.clearPipelineTitleIfNotUserEdited(at: recording.metaPath)
        recording.summarizeAgain(language: "de")
        try await recording.until { gate.hasArrivals }
        RecordingMetadataStore.clearPipelineTitleIfNotUserEdited(at: recording.metaPath)
        recording.summarizeAgain(language: "pl")
        gate.open()
        try await recording.untilIdle()

        #expect(recording.summary?.contains("Grupa") == true)
        #expect(recording.title == "Wydanie wersji testowej")
    }

    @Test(arguments: [false, true])
    func emptiedTitleFieldBringsTheWrittenTitleBack(namedBeforeTheTranscript: Bool) async throws {
        let recording = try Recording(Self.describe)
        defer { recording.remove() }
        if namedBeforeTheTranscript { RecordingMetadataStore.saveUserTitle("Typed by hand", to: recording.metaPath) }
        recording.pipeline.transcribe(mergedPath: recording.mergedPath)
        try await recording.until { recording.summary != nil }
        try await recording.untilIdle()
        if !namedBeforeTheTranscript { RecordingMetadataStore.saveUserTitle("Typed by hand", to: recording.metaPath) }
        #expect(recording.title == "Typed by hand")

        RecordingMetadataStore.saveUserTitle(nil, to: recording.metaPath)

        #expect(recording.title == "Shipping the alpha version")
    }

    @MainActor @Test func emptiedTitleFieldBringsTheShownNameBack() async throws {
        let recording = try Recording()
        defer { recording.remove() }
        try RecordingMetadataStore.save(.init(sourceApp: .init(bundleID: "com.example.Slack", name: "Slack")), to: recording.metaPath)
        let (app, window, _) = recording.openWindow()
        try await recording.until { window.headerLabel.stringValue == "Slack call" }
        window.saveTitleNow("Typed by hand", for: recording.mergedPath)
        try await recording.until { recording.title == "Typed by hand" }
        window.refreshList()
        try await recording.until { window.allItems.first?.title == "Typed by hand" && window.allItems.first?.placeholderTitle == nil }

        window.saveTitleNow("", for: recording.mergedPath)
        try await recording.until { window.allItems.first?.title == nil }
        try await Task.sleep(for: .milliseconds(500))

        #expect(window.headerLabel.stringValue == "Slack call")
        #expect(window.allItems.first.map(RecordingCellView.title(for:)) == "Slack call")
        withExtendedLifetime(app) { /* no-op */ }
    }

    @MainActor @Test func openWindowFollowsThePeople() async throws {
        let recording = try Recording()
        defer { recording.remove() }
        let registry = SpeakerRegistry(
            storagePath: recording.folder + "/speaker_registry.json", hostVoiceprintPath: recording.folder + "/none.json"
        )
        let anna = registry.addSpeaker(embedding: [], label: "Anna", isHost: false)
        var metadata = RecordingMetadata()
        metadata.speakers = ["S1": .init(registryId: anna)]
        try RecordingMetadataStore.save(metadata, to: recording.metaPath)
        let pipeline = PostRecordingPipeline(
            transcriber: nil, summarizer: nil, mlxEngine: nil, errorReporter: MockErrorReporter(),
            hostVoiceprint: HostVoiceprintManager(storagePath: recording.folder + "/host.json"), speakerRegistry: registry
        )
        let (app, window, _) = recording.openWindow(on: pipeline)
        try await recording.until { window.headerLabel.stringValue == "Call with Anna" }

        registry.setLabel(id: anna, label: "Boris")
        try await recording.until { window.headerLabel.stringValue == "Call with Boris" }

        registry.removeSpeaker(id: anna)
        try await recording.until { window.headerLabel.stringValue == "Untitled Recording" }
        withExtendedLifetime(app) { /* no-op */ }
    }
}
