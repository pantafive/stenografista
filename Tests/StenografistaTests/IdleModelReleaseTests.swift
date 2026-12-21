import Foundation
@testable import Stenografista
import Testing

@Test(.timeLimit(.minutes(1))) func pipelineReleasesModelsWhenIdleAndReloadsThemForTheNextJob() async throws {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("idle-release-\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let recognizer = MockSpeechRecognizer()
    let transcriber = Transcriber(pipeline: MockTranscriptionPipeline(recognizers: [recognizer]))
    let pipeline = PostRecordingPipeline(
        transcriber: transcriber, summarizer: nil, mlxEngine: nil, errorReporter: MockErrorReporter(),
        hostVoiceprint: HostVoiceprintManager(storagePath: dir + "/host_voiceprint.json")
    )
    pipeline.memoryAdmission = { MemoryPressureGuard.Admission(pressure: .normal, availableBytes: .max, requiredBytes: $0) }
    let (jobs, finished) = AsyncStream<Void>.makeStream()
    pipeline.onWorkComplete = { finished.yield() }
    var completed = jobs.makeAsyncIterator()

    for (job, name) in ["2026-12-21_10-00-00_merged.m4a", "2026-12-21_11-00-00_merged.m4a"].enumerated() {
        let mergedPath = dir + "/" + name
        pipeline.transcribe(mergedPath: mergedPath)
        await completed.next()

        #expect(!pipeline.status.isBusy)
        #expect(FileManager.default.fileExists(atPath: Transcriber.transcriptPath(for: mergedPath)))
        #expect(recognizer.loadModelsCallCount == job + 1)
        #expect(!recognizer.isLoaded)
        #expect(!transcriber.modelsReady)
    }
}

@Test(.timeLimit(.minutes(1))) func modelLoadCancelledByUnloadKeepsNothingAndTheNextLoadSucceeds() async throws {
    let recognizer = MockSpeechRecognizer()
    recognizer.loadGate = { call in
        if call == 1 { try? await Task.sleep(for: .seconds(30)) }
    }
    let transcriber = Transcriber(pipeline: MockTranscriptionPipeline(recognizers: [recognizer]))

    transcriber.startLoadingModels()
    transcriber.unloadModels()
    transcriber.startLoadingModels()
    try await transcriber.waitForModels()

    #expect(recognizer.loadModelsCallCount == 2)
    #expect(recognizer.unloadModelsCallCount == 2)
    #expect(recognizer.isLoaded)
    #expect(transcriber.modelsReady)
}
