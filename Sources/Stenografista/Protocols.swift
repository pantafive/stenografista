import Foundation

// MARK: - App State Snapshot

public struct AppState {
    public let state: App.State
    public let isMonitoring: Bool
    public let isMicActive: Bool
    public let isTranscribing: Bool
    public let isSummarizing: Bool
    public let isMerging: Bool
    public let progressStatus: PipelineProgress?
    public let recordingConfirmed: Bool
    public let transcriptionModelsReady: Bool
    public let fileQueueCurrent: Int
    public let fileQueueTotal: Int
    public let errors: [AppError]
    public let errorCount: Int
    public let config: Config
    public let retryCountdownText: String?
    public let memoryDeferredCount: Int
    public let lastDecision: AutoRecordDecision?
    public var recordingAppName: String?
    public var isHoldingAfterMicRelease = false
    public var processingPath: String?
    public var notice: AppNotice?
    public var isRecordingUntilStopped = false
    public var endedCall: EndedCall?
    public var extensionHint: BrowserExtensionOffer.CallHint?
}

/// A one-time message shown in the app until dismissed, so it is seen when system notifications are off.
public struct AppNotice: Equatable, Sendable {
    public let title: String
    public let body: String
}

// MARK: - Recording Session Factory

public protocol RecordingSessionFactory {
    func makeSession(config: Config) throws -> (session: AudioCaptureDelegate & SessionLifecycle, micPath: String, systemPath: String)
    func makeAudioCapture(config: Config) -> AudioCapture
    func makeMicRecorder(config: Config) -> MicRecording
}

public protocol SessionLifecycle {
    func stop(completion: (() -> Void)?)
    func merge(completion: @escaping (String?) -> Void)

    var onCaptureSilent: ((String) -> Void)? { get set }

    var onFarEndSilence: ((Bool) -> Void)? { get set }

    var onProblemsChange: ((Set<AppErrorKind>) -> Void)? { get set }

    var expectsCallAudio: () -> Bool { get set }

    var systemSoundHeardAt: Date? { get }
}

extension RecordingSession: SessionLifecycle {}

public struct DefaultRecordingFactory: RecordingSessionFactory {
    public init() { /* no-op */ }

    public func makeSession(config: Config) throws -> (session: AudioCaptureDelegate & SessionLifecycle, micPath: String, systemPath: String) {
        let session = try RecordingSession(config: config)
        return (session, session.micPath, session.systemPath)
    }

    public func makeAudioCapture(config: Config) -> AudioCapture {
        return CoreAudioTapCapture(config: config)
    }

    public func makeMicRecorder(config: Config) -> MicRecording {
        return MicRecorder(config: config)
    }
}

// MARK: - Post-Recording Pipeline

public protocol PostRecordingPipelining: AnyObject {
    // MARK: Status

    var status: PostRecordingPipeline.Status { get }

    var isBusy: Bool { get }

    /// Latest published status. Readable from any thread without waiting for the pipeline queue.
    var cachedStatus: PostRecordingPipeline.Status { get }

    // MARK: Callbacks (set by App)

    var onStatusChange: (() -> Void)? { get set }
    var onWorkComplete: (() -> Void)? { get set }
    var onSessionPipelineComplete: ((String) -> Void)? { get set }
    var onTranscriptionSucceeded: ((String) -> Void)? { get set }
    var onError: ((String, String) -> Void)? { get set }
    var isCallActive: (() -> Bool)? { get set }

    // MARK: Lifecycle

    func start(config: Config)
    func stop()
    func waitForCompletion(timeout: TimeInterval)

    // MARK: Processing

    func transcribe(mergedPath: String)
    func resummarize(mergedPath: String, srtPath: String, settings: RecordingMetadata.SummarySettings, globalConfig: Config)
    func retranscribe(mergedPath: String, settings: RecordingMetadata.STTSettings, globalConfig: Config)
    func cancelProcessing(mergedPath: String)
    func forgetRecording(mergedPath: String)
    func processRecording(mergedPath: String)
    func queueRebuild(mergedPath: String)
    func triggerScan()

    // MARK: Speaker Registry

    var speakerRegistry: SpeakerRegistering? { get }

    // MARK: Config Changes

    func restartDirectoryWatcher(config: Config)
    func rebuildTranscriber(config: Config)
    func rebuildSummarizer(config: Config)
    func setSummaryPrompt(_ preset: SummaryPrompt)
    func setSummaryCustomPrompt(_ prompt: String?)
    func setSummaryLanguage(_ language: String?)
    func setSaveDebugFiles(_ enabled: Bool)
    func setHostName(_ name: String?)
}

// MARK: - Error Reporting

public protocol ErrorReporting: AnyObject {
    var activeErrors: [AppError] { get }

    var errorCount: Int { get }

    var onChange: (() -> Void)? { get set }

    func report(_ kind: AppErrorKind, message: String, hint: String?)

    func resolve(_ kind: AppErrorKind)

    func resolveAll()

    func notify(title: String, body: String, identifier: String)
}

public extension ErrorReporting {
    func report(_ kind: AppErrorKind, message: String) {
        report(kind, message: message, hint: nil)
    }

    func notify(title: String, body: String) {
        notify(title: title, body: body, identifier: UUID().uuidString)
    }
}

// MARK: - Triggering App

public struct TriggeringApp: Sendable {
    public let bundleID: String
    public let name: String
    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

// MARK: - Audio Source Type

public enum AudioSourceType {
    case microphone
    case system
}

// MARK: - Audio Sample Info

public struct AudioSampleInfo {
    public let sampleRate: Int
    public let channels: Int
    public init(sampleRate: Int, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = channels
    }
}

// MARK: - Audio Capture Delegate

public protocol AudioCaptureDelegate: AnyObject {
    func audioCaptureDidReceiveSamples(_ samples: Data, source: AudioSourceType, info: AudioSampleInfo)
    func audioCaptureDidFail(error: Error)
}

// MARK: - Audio Capture

public protocol AudioCapture {
    var delegate: AudioCaptureDelegate? { get set }
    var excludedBundleIDs: Set<String> { get set }
    var callAppFamilies: [String] { get set }
    var expectsAudio: Bool { get }
    func start() async throws
    func stop() async throws
    func followCallApps(_ bundleIDs: Set<String>)
}

// MARK: - Mic Recording

public protocol MicRecording: AnyObject {
    var delegate: AudioCaptureDelegate? { get set }
    var onRestart: ((MicRestart) -> Void)? { get set }
    func start() throws
    func stop()
}

// MARK: - Audio Writer

public protocol AudioWriter {
    func start(sampleRate: Int, channels: Int, bitsPerSample: Int) throws
    func write(_ data: Data) throws
    func stop() throws
    var bytesWritten: Int64 { get }
}

// MARK: - Mic Monitor Delegate

public protocol MicMonitorDelegate: AnyObject {
    func micMonitorDidDetectActivation()
    func micMonitorDidDetectDeactivation()
    func micMonitorDidHoldRecording(playingApps: [String])
    func micMonitorDidPoll(callApps: Set<String>)
    func micMonitorDidChangeEndedCall(_ call: EndedCall?)
}

public extension MicMonitorDelegate {
    func micMonitorDidHoldRecording(playingApps _: [String]) { /* no-op */ }
    func micMonitorDidPoll(callApps _: Set<String>) { /* no-op */ }
}

// MARK: - Mic Monitoring

public protocol MicMonitoring {
    var delegate: MicMonitorDelegate? { get set }

    func startMonitoring() throws

    func stopMonitoring()
    func startDeactivationPolling(callFamilies: [String], callAudioHeardAt: @escaping () -> Date?)
    func startCallWatch(excluding excludedApps: Set<String>, callAudioHeardAt: @escaping () -> Date?)
    func stopDeactivationPolling()
}
