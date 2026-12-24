import Foundation

public final class App: MicMonitorDelegate, @unchecked Sendable {
    public enum State: Equatable {
        case idle
        case pendingConsent
        case recording
        case stopping
    }

    // MARK: - Properties (internal — shared across extension files; must be accessed on `queue`)

    var _config: Config
    private let publishedLock = NSLock()
    private var publishedConfig: Config
    private var publishedPipeline: PostRecordingPipelining?
    var _cachedConfig: Config {
        get { publishedLock.withLock { publishedConfig } }
        set { publishedLock.withLock { publishedConfig = newValue } }
    }
    var micMonitor: MicMonitoring
    var audioCapture: AudioCapture?
    var micRecorder: MicRecording?
    var session: (AudioCaptureDelegate & SessionLifecycle)?
    var gracePeriodWorkItem: DispatchWorkItem?
    let queue: DispatchQueue
    let factory: RecordingSessionFactory
    var currentMicPath: String? {
        didSet {
            guard currentMicPath != oldValue else { return }
            callTimelineStore.setActiveRecording(mergedPath: currentMicPath.map(PathUtils.mergedPath(fromMicPath:)))
        }
    }
    public let browserBridge = BrowserBridgeServer(store: CallTimelineStore())
    public var callTimelineStore: CallTimelineStore { browserBridge.store }
    var currentSystemPath: String?

    var pendingTriggeringApp: TriggeringApp?
    var callFamilies: [String] = []
    var _extensionCallHint: BrowserExtensionOffer.CallHint?
    var pipeline: PostRecordingPipelining? {
        get { publishedLock.withLock { publishedPipeline } }
        set { publishedLock.withLock { publishedPipeline = newValue } }
    }
    var suppressRecording = false
    public var autoUpdater: AutoUpdater?
    var mcpServer: MCPServer?
    var cleanupTimer: DispatchSourceTimer?
    var consentTimeoutWorkItem: DispatchWorkItem?
    var confirmationTimeoutWorkItem: DispatchWorkItem?
    var _consentTimeout: TimeInterval { _config.consentTimeoutSeconds }
    var _recordingConfirmed = false
    var _recordingsBeingSaved = 0
    var _capturing: [String: RecordingItem.CaptureStage] = [:] {
        didSet { NotificationCenter.default.post(name: Self.pipelineDidCompleteWorkNotification, object: nil) }
    }

    public let errorReporter: ErrorReporting
    public let blacklist = AppBlacklist()

    var _state: State = .idle
    var _isMonitoring = false
    var _isMicActive = false
    var _lastDecision: AutoRecordDecision?
    var _recordingAppName: String?
    var _notice: AppNotice?
    var _isHoldingAfterMicRelease = false
    var _isRecordingUntilStopped = false
    var _endedCall: EndedCall?
    var _systemAudioTestRunning = false
    let importer = MediaImportCoordinator()
    let mediaImportJobs = MediaImportJobs()
    let processingSleepPrevention = ProcessingSleepPrevention()

    var externalAppsUsingMic: () -> [TriggeringApp] = { AudioProcessQuery.appsUsingMicInput() }

    // MARK: - Thread-safe public getters

    public var config: Config { _cachedConfig }
    public var state: State { queue.sync { _state } }
    public var isRecordingInProgress: Bool {
        queue.sync { _state == .recording || _state == .stopping || _recordingsBeingSaved > 0 }
    }
    public var isCallActive: Bool { queue.sync { _state == .recording || _state == .stopping || _isMicActive } }
    var capturing: [String: RecordingItem.CaptureStage] { queue.sync { _capturing } }
    public var isMonitoring: Bool { queue.sync { _isMonitoring } }
    public var recordingConfirmed: Bool { queue.sync { _recordingConfirmed } }
    public var consentTimeout: TimeInterval { _cachedConfig.consentTimeoutSeconds }
    public var lastDecision: AutoRecordDecision? { queue.sync { _lastDecision } }

    public var isTranscribing: Bool { pipeline?.cachedStatus.isTranscribing ?? false }
    public var isSummarizing: Bool { pipeline?.cachedStatus.isSummarizing ?? false }
    public var isMerging: Bool { pipeline?.cachedStatus.isMerging ?? false }
    public var transcriptionModelsReady: Bool { pipeline?.cachedStatus.transcriptionModelsReady ?? false }
    public var progressStatus: PipelineProgress? { pipeline?.cachedStatus.progressStatus }

    public var onStateChange: ((AppState) -> Void)?

    public var onError: ((String, String) -> Void)?

    // MARK: - Initializers

    public convenience init(config: Config) {
        let errorReporter = ErrorReporter()
        let monitor = MicMonitor(config: config)
        let appQueue = DispatchQueue(label: "com.pantafive.stenografista.app")
        let pipeline: PostRecordingPipelining?
        if config.transcriptionEnabled || config.summaryEnabled {
            pipeline = PostRecordingPipeline.make(config: config, errorReporter: errorReporter)
        } else {
            pipeline = nil
        }
        self.init(
            config: config,
            micMonitor: monitor,
            factory: DefaultRecordingFactory(),
            pipeline: pipeline,
            errorReporter: errorReporter,
            queue: appQueue
        )
    }

    public init(
        config: Config,
        micMonitor: MicMonitoring,
        factory: RecordingSessionFactory,
        pipeline: PostRecordingPipelining? = nil,
        errorReporter: ErrorReporting? = nil,
        queue: DispatchQueue? = nil
    ) {
        self._config = config
        self.publishedConfig = config
        self.micMonitor = micMonitor
        self.factory = factory
        self.queue = queue ?? DispatchQueue(label: "com.pantafive.stenografista.app")
        self.errorReporter = errorReporter ?? ErrorReporter()
        self.publishedPipeline = pipeline
        self.micMonitor.delegate = self

        wirePipelineCallbacks(self.pipeline)

        let reporter = self.errorReporter
        let q = self.queue
        reporter.onChange = { [weak self] in
            guard let self else { return }
            q.async {
                self.notifyStateChange()
            }
        }
    }

    // MARK: - State Snapshot

    /// Must be called on the internal `queue`.
    func buildStateSnapshot() -> AppState {
        let pipelineStatus = pipeline?.cachedStatus
        let errors = errorReporter.activeErrors
        return AppState(
            state: _state,
            isMonitoring: _isMonitoring,
            isMicActive: _isMicActive,
            isTranscribing: pipelineStatus?.isTranscribing ?? false,
            isSummarizing: pipelineStatus?.isSummarizing ?? false,
            isMerging: pipelineStatus?.isMerging ?? false,
            progressStatus: pipelineStatus?.progressStatus,
            recordingConfirmed: _recordingConfirmed,
            transcriptionModelsReady: pipelineStatus?.transcriptionModelsReady ?? false,
            fileQueueCurrent: pipelineStatus?.fileQueueCurrent ?? 0,
            fileQueueTotal: pipelineStatus?.fileQueueTotal ?? 0,
            errors: errors,
            errorCount: errors.count,
            config: _config,
            retryCountdownText: pipelineStatus?.retryCountdownText,
            memoryDeferredCount: pipelineStatus?.memoryDeferredCount ?? 0,
            lastDecision: _lastDecision,
            recordingAppName: _state == .recording || _state == .stopping ? _recordingAppName : nil,
            isHoldingAfterMicRelease: _state == .recording && _isHoldingAfterMicRelease,
            processingPath: pipelineStatus?.isBusy == true ? pipelineStatus?.currentMergedPath : nil,
            notice: _notice,
            isRecordingUntilStopped: _isRecordingUntilStopped,
            endedCall: _state == .recording ? _endedCall : nil,
            extensionHint: _state == .recording ? BrowserExtensionOffer.liveHint(
                _extensionCallHint, connected: browserBridge.connectedExtensions.keys,
                bridgeListening: browserBridge.isListening
            ) : nil
        )
    }

    public static let pipelineDidCompleteWorkNotification = Notification.Name("StenografistaPipelineDidCompleteWork")

    public static let pipelineDidChangeStatusNotification = Notification.Name("StenografistaPipelineDidChangeStatus")

    func notifyStateChange() {  // must be called on `queue`
        let snapshot = buildStateSnapshot()
        processingSleepPrevention.update(
            enabled: _isMonitoring && _config.preventSleepWhileProcessing,
            hasPendingWork: pipeline?.cachedStatus.hasPendingWork ?? false
        )
        // Update crash handler with current app state (signal-safe static buffer)
        let pipelineStatus = snapshot.isTranscribing ? ", transcribing"
            : snapshot.isSummarizing ? ", summarizing"
            : snapshot.isMerging ? ", merging" : ""
        CrashReporter.updateAppState("state=\(snapshot.state)\(pipelineStatus)")
        onStateChange?(snapshot)
    }

    // MARK: - Consent / Confirmation

    public func approveRecording(triggeringApp: TriggeringApp? = nil) {
        queue.async { [weak self] in
            guard let self, self._state == .pendingConsent else { return }
            self.log("User approved recording")
            self.handle(.userApproved(triggeringApp))
        }
    }

    public func dismissNotice() {
        queue.async { [weak self] in
            guard let self, self._notice != nil else { return }
            ConfigStore.dismissSTTModelMigrationNotice()
            self._notice = nil
            self.notifyStateChange()
        }
    }

    public func dismissExtensionHint() {
        queue.async { [weak self] in
            BrowserExtensionOffer.dismissHint()
            self?.notifyStateChange()
            DispatchQueue.main.async { NotificationCenter.default.post(name: BrowserExtensionOffer.changed, object: nil) }
        }
    }

    public func cancelPendingConsent() {
        queue.async { [weak self] in
            guard let self, self._state == .pendingConsent else { return }
            self.log("User declined recording consent")
            self.noteDecision(AutoRecordDecision.consentDeclined)
            self.handle(.userDeclined)
        }
    }

    public func skipExcludedApp(_ triggeringApp: TriggeringApp) {
        queue.async { [weak self] in
            guard let self, self._state == .pendingConsent else { return }
            self.log("Excluded app on the mic (\(triggeringApp.name)), not recording")
            self.noteDecision(AutoRecordDecision.excludedApp(triggeringApp.name))
            self.handle(.userDeclined)
        }
    }

    func noteDecision(_ text: String) {
        _lastDecision = AutoRecordDecision(text: text)
        log("Auto-record decision: \(text)")
    }

    public func confirmRecording() {
        queue.async { [weak self] in
            guard let self, self._state == .recording || self._state == .stopping else { return }
            self.log("Recording confirmed by user")
            self.handle(.confirmRecording)
        }
    }

    // MARK: - State Machine Shell

    /// Drive the state machine from an event. Must be called on the internal `queue`.
    func handle(_ event: StateMachine.Event) {
        let ctx = StateMachine.Context(
            isMonitoring: _isMonitoring,
            suppressRecording: suppressRecording,
            recordingConfirmed: _recordingConfirmed,
            isRecordingUntilStopped: _isRecordingUntilStopped,
            consentTimeoutSeconds: _consentTimeout,
            gracePeriodSeconds: _config.gracePeriodSeconds
        )
        let (newState, actions) = StateMachine.transition(from: _state, on: event, context: ctx)
        _state = newState
        if newState == .idle {
            _recordingAppName = nil
            _isHoldingAfterMicRelease = false
            _isRecordingUntilStopped = false
            _endedCall = nil
        }
        for action in actions { execute(action) }
    }

    // swiftlint:disable cyclomatic_complexity - exhaustive action dispatch; each case maps one action to one side effect
    func execute(_ action: StateMachine.Action) {
        switch action {
        case .setMicActive(let active):
            _isMicActive = active
        case .notifyStateChange:
            notifyStateChange()
        case .startConsentTimer(let timeout):
            scheduleConsentTimeout(timeout)
        case .cancelConsentTimer:
            consentTimeoutWorkItem?.cancel()
            consentTimeoutWorkItem = nil
        case .startGracePeriod(let seconds):
            scheduleGracePeriod(seconds)
        case .cancelGracePeriod:
            gracePeriodWorkItem?.cancel()
            gracePeriodWorkItem = nil
        case .cancelConfirmationTimer:
            confirmationTimeoutWorkItem?.cancel()
            confirmationTimeoutWorkItem = nil
        case .startRecording(let app):
            pendingTriggeringApp = app
            startRecording()
        case .startManualRecording:
            pendingTriggeringApp = nil
            let onCall = CallApps.families(triggering: nil, holders: externalAppsUsingMic(), excluding: blacklist.blacklistedBundleIDs)
            startRecording(autoStop: !onCall.isEmpty)
        case .stopRecording:
            stopRecordingAsync()
        case .discardRecording:
            discardRecordingInternal()
        case .markConfirmed:
            _recordingConfirmed = true
        case .suppress:
            suppressRecording = true
        case .clearSuppression:
            suppressRecording = false
        case .setTriggeringApp(let app):
            pendingTriggeringApp = app
        case .clearTriggeringApp:
            pendingTriggeringApp = nil
        }
    }
    // swiftlint:enable cyclomatic_complexity

    // MARK: - Timer Helpers

    /// Schedule the consent timeout. Must be called on `queue`.
    func scheduleConsentTimeout(_ timeout: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.queue.async {
                guard self._state == .pendingConsent else { return }
                self.log("Consent timeout expired, staying idle")
                self.noteDecision(AutoRecordDecision.consentTimedOut(after: self._consentTimeout))
                self.handle(.consentTimeout)
            }
        }
        consentTimeoutWorkItem = item
        queue.asyncAfter(deadline: .now() + timeout, execute: item)
    }

    /// Schedule the grace period timer. Must be called on `queue`.
    func scheduleGracePeriod(_ seconds: TimeInterval) {
        log("Mic deactivated, starting grace period (\(seconds)s)")
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.queue.async {
                guard self._state == .stopping else { return }
                if !CallApps.holding(self.externalAppsUsingMic(), families: self.callFamilies).isEmpty {
                    self.noteDecision(AutoRecordDecision.graceCancelled)
                    self.handle(.micActivated)
                    return
                }
                self.log("Grace period expired, stopping recording")
                self.handle(.gracePeriodExpired)
            }
        }
        gracePeriodWorkItem = item
        queue.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    // MARK: - Logging

    func log(_ message: String) { Log.info(message, tag: "App") }
}
