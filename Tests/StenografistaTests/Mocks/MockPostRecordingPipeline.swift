import Foundation
@testable import Stenografista

final class MockPostRecordingPipeline: PostRecordingPipelining {
    // MARK: - Tracked calls

    var startCallCount = 0
    var stopCallCount = 0
    var transcribeCallCount = 0
    var transcribedPaths: [String] = []
    var triggerScanCallCount = 0
    var whileReadingStatus: (() -> Void)?

    // MARK: - Callbacks

    var onStatusChange: (() -> Void)?
    var onWorkComplete: (() -> Void)?
    var onSessionPipelineComplete: ((String) -> Void)?
    var onTranscriptionSucceeded: ((String) -> Void)?
    var onError: ((String, String) -> Void)?
    var isCallActive: (() -> Bool)?

    // MARK: - Status

    var status = statusOf()

    static func statusOf(
        _ path: String? = nil, isTranscribing: Bool = false, isSummarizing: Bool = false, isMerging: Bool = false,
        waitingForMemory: Set<String> = [], failed: Set<String> = [], cancelled: Set<String> = []
    ) -> PostRecordingPipeline.Status {
        PostRecordingPipeline.Status(
            isTranscribing: isTranscribing,
            isSummarizing: isSummarizing,
            isMerging: isMerging,
            progressStatus: nil,
            transcriptionModelsReady: false,
            fileQueueCurrent: 0,
            fileQueueTotal: 0,
            currentMergedPath: path,
            retryCountdownText: nil,
            memoryDeferredCount: 0,
            memoryDeferredPaths: waitingForMemory,
            failedPaths: failed,
            queuedResummarizePaths: [],
            queuedRetranscribePaths: [],
            cancelledPaths: cancelled,
            summaryMemoryAvailable: true,
            transcriptionMemoryAvailable: true
        )
    }

    var speakerRegistry: SpeakerRegistering?
    var isBusy: Bool { false }
    var cachedStatus: PostRecordingPipeline.Status {
        whileReadingStatus?()
        return status
    }

    // MARK: - Lifecycle

    func start(config _: Config) { startCallCount += 1 }
    func stop() { stopCallCount += 1 }
    func waitForCompletion(timeout _: TimeInterval) { /* no-op */ }

    // MARK: - Processing

    func transcribe(mergedPath: String) {
        transcribeCallCount += 1
        transcribedPaths.append(mergedPath)
    }

    func resummarize(mergedPath _: String, srtPath _: String, settings _: RecordingMetadata.SummarySettings, globalConfig _: Config) { /* no-op */ }

    private(set) var retranscribeCalls: [(mergedPath: String, settings: RecordingMetadata.STTSettings)] = []
    func retranscribe(mergedPath: String, settings: RecordingMetadata.STTSettings, globalConfig _: Config) {
        retranscribeCalls.append((mergedPath, settings))
    }

    func cancelProcessing(mergedPath _: String) { /* no-op */ }
    func forgetRecording(mergedPath _: String) { /* no-op */ }
    func processRecording(mergedPath _: String) { /* no-op */ }
    func queueRebuild(mergedPath _: String) { /* no-op */ }
    func triggerScan() { triggerScanCallCount += 1 }

    // MARK: - Config Changes

    func restartDirectoryWatcher(config _: Config) { /* no-op */ }
    func rebuildTranscriber(config _: Config) { /* no-op */ }
    func rebuildSummarizer(config _: Config) { /* no-op */ }
    func setSummaryPrompt(_: SummaryPrompt) { /* no-op */ }
    func setSummaryCustomPrompt(_: String?) { /* no-op */ }
    func setSummaryLanguage(_: String?) { /* no-op */ }
    func setSaveDebugFiles(_: Bool) { /* no-op */ }
    func setHostName(_: String?) { /* no-op */ }
}
