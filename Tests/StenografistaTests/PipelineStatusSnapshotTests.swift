import Foundation
@testable import Stenografista
import Testing

@Test(.timeLimit(.minutes(1))) @MainActor
func mainThreadSeesARecordingEitherQueuedOrSkippedWhileThePipelineSwitchesIt() {
    let mergedPath = "/nonexistent/2026-12-22_10-00-00_merged.m4a"
    let settings = RecordingMetadata.STTSettings(model: STTModel.parakeet.rawValue, language: nil)
    let pipeline = PostRecordingPipeline(
        transcriber: nil, summarizer: nil, mlxEngine: nil, errorReporter: MockErrorReporter(),
        hostVoiceprint: HostVoiceprintManager(storagePath: "/nonexistent/host_voiceprint.json")
    )
    pipeline.memoryAdmission = { MemoryPressureGuard.Admission(pressure: .critical, availableBytes: 0, requiredBytes: $0) }
    pipeline.cancelProcessing(mergedPath: mergedPath)
    #expect(pipeline.status.cancelledPaths == [mergedPath])

    var inconsistentReads = 0
    func readUntil(queued: Bool) {
        while true {
            let status = pipeline.cachedStatus
            let isQueued = !status.queuedRetranscribePaths.isEmpty
            let isSkipped = !status.cancelledPaths.isEmpty
            if isQueued == isSkipped { inconsistentReads += 1 } else if isQueued == queued { return }
        }
    }
    for _ in 0..<100 {
        pipeline.retranscribe(mergedPath: mergedPath, settings: settings, globalConfig: Config())
        readUntil(queued: true)
        pipeline.cancelProcessing(mergedPath: mergedPath)
        readUntil(queued: false)
    }
    pipeline.stop()

    #expect(inconsistentReads == 0)
}
