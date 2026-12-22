import Foundation
@testable import Stenografista
import Testing

private func makeLibrary() throws -> URL {
    let library = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
    return library
}

private func files(in library: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: library.path).sorted()
}

private func makeTranscriber(recognizers: [SpeechRecognizer] = [], savesDebugFiles: Bool = false) -> Transcriber {
    let pipeline = MockTranscriptionPipeline(recognizers: recognizers)
    pipeline.stubbedResult = PipelineResult(
        labeledWords: [
            LabeledWord(word: TranscriptionWord(text: "I think we", startTime: 0, endTime: 1), speaker: "S1"),
            LabeledWord(word: TranscriptionWord(text: "right", startTime: 1.1, endTime: 1.5), speaker: "S2"),
            LabeledWord(word: TranscriptionWord(text: "should ship it.", startTime: 1.6, endTime: 3), speaker: "S1")
        ],
        speakers: ["S1", "S2"],
        duration: 3,
        attributionDebug: AttributionDebugReport(
            noiseFloor: 0, micEnergyThreshold: 0, wordAttributions: [], diarizeRemappings: [], echoFilterDecisions: []
        )
    )
    return Transcriber(pipeline: pipeline, savesDebugFiles: savesDebugFiles)
}

private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
    let suite = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { try? FileManager.default.removeItem(atPath: suite + ".plist") }
    try body(defaults)
}

@Suite("Debug files")
struct DebugFilesTests {
    @Test(.timeLimit(.minutes(1))) func bug_transcriptionLeavesOnlyTheTranscript() async throws {
        let library = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: library) }
        let recording = library.appendingPathComponent("2026-01-06_10-00-00_merged.m4a").path

        _ = try await makeTranscriber().transcribe(recording)

        #expect(try files(in: library) == ["2026-01-06_10-00-00_transcript.srt"])
    }

    @Test(.timeLimit(.minutes(1))) func transcriptionSavesDebugFilesWhenTheSwitchIsOn() async throws {
        let library = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: library) }
        let transcriber = makeTranscriber()
        transcriber.savesDebugFiles = true

        _ = try await transcriber.transcribe(library.appendingPathComponent("2026-01-06_10-00-00_merged.m4a").path)

        #expect(try files(in: library) == [
            "2026-01-06_10-00-00_attribution_debug.json",
            "2026-01-06_10-00-00_reconstruction_debug.json",
            "2026-01-06_10-00-00_transcript.srt"
        ])
    }

    @Test(.timeLimit(.minutes(1))) func bug_switchingOffCoversTheRunningAndTheQueuedJob() async throws {
        let library = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: library) }
        let config = Config(
            outputDirectory: library.path, transcriptionEnabled: false, summaryEnabled: false, saveDebugFiles: true
        )
        let pipeline = PostRecordingPipeline(
            transcriber: nil, summarizer: nil, mlxEngine: nil, errorReporter: MockErrorReporter(),
            hostVoiceprint: HostVoiceprintManager(storagePath: library.path + "/host_voiceprint.json")
        )
        let (switchedOff, switchOff) = AsyncStream<Void>.makeStream()
        let recognizer = MockSpeechRecognizer()
        recognizer.loadGate = { _ in _ = await switchedOff.first { _ in true } }
        pipeline.makeRetranscriber = { config, _ in
            makeTranscriber(recognizers: [recognizer], savesDebugFiles: config.saveDebugFiles)
        }
        pipeline.memoryAdmission = { MemoryPressureGuard.Admission(pressure: .normal, availableBytes: .max, requiredBytes: $0) }
        let (jobs, finished) = AsyncStream<Void>.makeStream()
        pipeline.onWorkComplete = { finished.yield() }
        var completed = jobs.makeAsyncIterator()
        pipeline.rebuildTranscriber(config: config)

        for name in ["2026-01-06_10-00-00_merged.m4a", "2026-01-06_11-00-00_merged.m4a"] {
            pipeline.retranscribe(
                mergedPath: library.appendingPathComponent(name).path,
                settings: RecordingMetadata.STTSettings(model: "parakeet", language: nil), globalConfig: config
            )
        }
        pipeline.setSaveDebugFiles(false)
        #expect(pipeline.status.queuedRetranscribePaths.count == 1)
        switchOff.finish()
        await completed.next()
        await completed.next()

        #expect(try files(in: library).filter { !$0.hasSuffix("_meta.yaml") } == [
            "2026-01-06_10-00-00_transcript.srt",
            "2026-01-06_11-00-00_transcript.srt"
        ])
    }

    @Test func bug_deletingTheAudioDeletesTheDebugCopiesOfTheCall() throws {
        let library = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: library) }
        for name in ["merged.m4a", "transcript.srt", "attribution_debug.json", "reconstruction_debug.json"] {
            try Data().write(to: library.appendingPathComponent("2026-01-06_10-00-00_\(name)"))
        }

        AudioCleanup.deleteAudio(mergedPath: library.appendingPathComponent("2026-01-06_10-00-00_merged.m4a").path)

        #expect(try files(in: library) == ["2026-01-06_10-00-00_transcript.srt"])
    }

    @Test func updateRemovesOnlyTheDebugFilesSavedByDefault() throws {
        let library = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: library) }
        let kept = ["call.json", "merged.m4a", "meta.yaml", "mic.wav", "summary.md", "summary_debug.md", "transcript.srt"]
        for name in kept + ["attribution_debug.json", "reconstruction_debug.json"] {
            try Data().write(to: library.appendingPathComponent("2026-01-06_10-00-00_\(name)"))
        }

        try withDefaults { defaults in
            DataMigrator.removeDefaultDebugFiles(config: Config(outputDirectory: library.path), defaults: defaults)
        }

        #expect(try files(in: library) == kept.map { "2026-01-06_10-00-00_\($0)" })
    }

    @Test func debugFilesTheUserAskedForStayAfterTheSwitchGoesOff() throws {
        let library = try makeLibrary()
        defer { try? FileManager.default.removeItem(at: library) }
        try Data().write(to: library.appendingPathComponent("2026-01-06_10-00-00_attribution_debug.json"))
        var config = Config(outputDirectory: library.path, saveDebugFiles: true)

        try withDefaults { defaults in
            DataMigrator.removeDefaultDebugFiles(config: config, defaults: defaults)
            config.saveDebugFiles = false
            DataMigrator.removeDefaultDebugFiles(config: config, defaults: defaults)
        }

        #expect(try files(in: library) == ["2026-01-06_10-00-00_attribution_debug.json"])
    }
}
