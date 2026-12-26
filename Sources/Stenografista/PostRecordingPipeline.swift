import Foundation

public final class PostRecordingPipeline: PostRecordingPipelining, @unchecked Sendable {
    public struct Status {
        public let isTranscribing: Bool
        public let isSummarizing: Bool
        public let isMerging: Bool
        public let progressStatus: PipelineProgress?
        public let transcriptionModelsReady: Bool
        public let fileQueueCurrent: Int
        public let fileQueueTotal: Int
        public let currentMergedPath: String?
        public let retryCountdownText: String?
        public let memoryDeferredCount: Int
        public let memoryDeferredPaths: Set<String>
        public let failedPaths: Set<String>
        public let queuedResummarizePaths: [String]
        public let queuedRetranscribePaths: [String]
        public let cancelledPaths: Set<String>
        public let summaryMemoryAvailable: Bool
        public let transcriptionMemoryAvailable: Bool

        public var isBusy: Bool { isTranscribing || isSummarizing || isMerging }

        public var hasPendingWork: Bool {
            isBusy || fileQueueCurrent < fileQueueTotal || memoryDeferredCount > 0
                || !queuedRetranscribePaths.isEmpty || !queuedResummarizePaths.isEmpty
                || retryCountdownText != nil
        }
    }

    // MARK: - Callbacks

    public var onStatusChange: (() -> Void)?

    public var onWorkComplete: (() -> Void)?

    public var onSessionPipelineComplete: ((String) -> Void)?

    public var onTranscriptionSucceeded: ((String) -> Void)?

    public var onError: ((String, String) -> Void)?

    public var isCallActive: (() -> Bool)?

    let errorReporter: ErrorReporting

    // MARK: - Internal state (protected by queue)

    let queue: DispatchQueue
    private var transcriber: Transcriber?
    private var summarizer: Summarizer?
    private var mlxEngine: MLXSummarizer?
    private var directoryWatcher: OutputDirectoryWatcher?

    private var _activeSummarizer: Summarizer?

    let hostVoiceprint: HostVoiceprintManager

    public let speakerRegistry: SpeakerRegistering?

    private var _isTranscribing = false
    private var _isSummarizing = false
    private var _isMerging = false
    private var _progressStatus: PipelineProgress?
    private var _transcriptionModelsReady = false
    private var _fileQueueCurrent: Int = 0
    private var _fileQueueTotal: Int = 0
    private var _currentMergedPath: String?
    var _retryCountdownText: String?

    private var _pendingSummaryRetryPaths: [String] = []

    private var _modelFailurePaths: Set<String> = Set()

    private lazy var retryScheduler: ModelRetryScheduler = ModelRetryScheduler(queue: self.queue)

    private var _cancelledPaths: Set<String> = []

    private var _terminalPaths: Set<String> = []

    private static let maxSummaryAttempts = 3

    private var _memoryDeferredPaths: [String: UInt64] = [:]
    private var _readyPaths: Set<String> = []
    private var _transcriptionTrack: (track: Int, total: Int)?
    private var _pendingResummarize: [PendingResummarize] = []

    private var _pendingRetranscribe: [String: RecordingMetadata.STTSettings] = [:]

    private var _activeRetranscriber: Transcriber?
    private var _config: Config?
    private var _memoryPollTimer: DispatchSourceTimer?
    var memoryAdmission: (UInt64) -> MemoryPressureGuard.Admission = MemoryPressureGuard.admission(requiredBytes:)
    var makeRetranscriber: (Config, HostVoiceprintManager?) -> Transcriber = PostRecordingPipeline.makeTranscriber(config:hostVoiceprint:)
    var saveResummarizeQueue: ([PendingResummarize]) -> Void = ResummarizeQueueStore.save
    private static let memoryPollInterval: TimeInterval = 30

    /// Add/replace a queued re-summarize request and persist it. Must be called on `queue`.
    private func enqueueResummarize(_ request: PendingResummarize) {
        _pendingResummarize.removeAll { $0.mergedPath == request.mergedPath }
        _pendingResummarize.append(request)
        saveResummarizeQueue(_pendingResummarize)
    }

    private func removePendingResummarize(mergedPath: String) {
        let before = _pendingResummarize.count
        _pendingResummarize.removeAll { $0.mergedPath == mergedPath }
        if _pendingResummarize.count != before { saveResummarizeQueue(_pendingResummarize) }
    }

    private var failedPaths: [String: Date] = [:]
    private let failureCooldown: TimeInterval = 300

    private var _rebuildQueue: [String] = []
    private var _isProcessingRebuildBatch = false

    // MARK: - Progress throttling

    private var lastProgressNotifyTime: UInt64 = 0
    private let progressNotifyIntervalNs: UInt64 = UInt64(1_000_000_000 / 15)

    // MARK: - Status access

    private func currentMemoryAdmission() -> (summary: Bool, transcription: Bool) {
        let model = summarizer?.readSummaryModel() ?? Config.defaultSummaryModel
        let summary = MemoryPressureGuard.isSufficient(
            for: "summary admission",
            minimumBytes: MemoryPressureGuard.summarizationMinimumBytes(forModel: model),
            quiet: true)
        let transcription = MemoryPressureGuard.isSufficient(
            for: "transcription admission",
            minimumBytes: transcriptionMinimumBytes,
            quiet: true)
        return (summary, transcription)
    }

    public var status: Status {
        queue.sync {
            let mem = currentMemoryAdmission()
            return Status(
                isTranscribing: _isTranscribing,
                isSummarizing: _isSummarizing,
                isMerging: _isMerging,
                progressStatus: _progressStatus,
                transcriptionModelsReady: _transcriptionModelsReady,
                fileQueueCurrent: _fileQueueCurrent,
                fileQueueTotal: _fileQueueTotal,
                currentMergedPath: _currentMergedPath,
                retryCountdownText: _retryCountdownText,
                memoryDeferredCount: _memoryDeferredPaths.count + _pendingResummarize.count,
                memoryDeferredPaths: Set(_memoryDeferredPaths.keys),
                failedPaths: Set(failedPaths.keys),
                queuedResummarizePaths: _pendingResummarize.map(\.mergedPath),
                queuedRetranscribePaths: Array(_pendingRetranscribe.keys),
                cancelledPaths: _cancelledPaths,
                summaryMemoryAvailable: mem.summary,
                transcriptionMemoryAvailable: mem.transcription
            )
        }
    }

    public var isBusy: Bool {
        queue.sync { _isTranscribing || _isSummarizing || _isMerging }
    }

    public var cachedStatus: Status { statusSnapshotLock.withLock { _statusSnapshot } }

    private let statusSnapshotLock = NSLock()
    private var _statusSnapshot = Status(
        isTranscribing: false, isSummarizing: false, isMerging: false,
        progressStatus: nil, transcriptionModelsReady: false,
        fileQueueCurrent: 0, fileQueueTotal: 0, currentMergedPath: nil,
        retryCountdownText: nil, memoryDeferredCount: 0, memoryDeferredPaths: [],
        failedPaths: [], queuedResummarizePaths: [], queuedRetranscribePaths: [],
        cancelledPaths: [],
        summaryMemoryAvailable: true, transcriptionMemoryAvailable: true
    )

    private var _isNotifyingStatusChange = false

    private func notifyStatusChange() {
        guard !_isNotifyingStatusChange else {
            Log.info("notifyStatusChange() reentrancy detected — skipping", tag: "Pipeline")
            return
        }
        _isNotifyingStatusChange = true
        defer { _isNotifyingStatusChange = false }
        releaseModelsIfIdle()
        let mem = currentMemoryAdmission()
        let snapshot = Status(
            isTranscribing: _isTranscribing,
            isSummarizing: _isSummarizing,
            isMerging: _isMerging,
            progressStatus: _progressStatus,
            transcriptionModelsReady: _transcriptionModelsReady,
            fileQueueCurrent: _fileQueueCurrent,
            fileQueueTotal: _fileQueueTotal,
            currentMergedPath: _currentMergedPath,
            retryCountdownText: _retryCountdownText,
            memoryDeferredCount: _memoryDeferredPaths.count + _pendingResummarize.count,
            memoryDeferredPaths: Set(_memoryDeferredPaths.keys),
            failedPaths: Set(failedPaths.keys),
            queuedResummarizePaths: _pendingResummarize.map(\.mergedPath),
            queuedRetranscribePaths: Array(_pendingRetranscribe.keys),
            cancelledPaths: _cancelledPaths,
            summaryMemoryAvailable: mem.summary,
            transcriptionMemoryAvailable: mem.transcription
        )
        statusSnapshotLock.withLock { _statusSnapshot = snapshot }
        onStatusChange?()
    }

    private func releaseModelsIfIdle() {
        guard !_isTranscribing, !_isSummarizing, !_isMerging, _activeRetranscriber == nil else { return }
        if let transcriber, transcriber.modelsReady {
            transcriber.unloadModels()
            _transcriptionModelsReady = false
        }
        if let mlxEngine, mlxEngine.isLoaded {
            mlxEngine.unload()
        }
    }

    // MARK: - Init

    public init(
        transcriber: Transcriber?,
        summarizer: Summarizer?,
        mlxEngine: MLXSummarizer?,
        errorReporter: ErrorReporting,
        hostVoiceprint: HostVoiceprintManager? = nil,
        speakerRegistry: SpeakerRegistering? = nil
    ) {
        self.transcriber = transcriber
        self.summarizer = summarizer
        self.mlxEngine = mlxEngine
        self.errorReporter = errorReporter
        self.queue = DispatchQueue(label: "com.pantafive.stenografista.pipeline")
        self.hostVoiceprint = hostVoiceprint ?? HostVoiceprintManager()
        self.speakerRegistry = speakerRegistry

        wireTranscriberCallbacks(transcriber)
        wireSummarizerCallbacks(summarizer, mlxEngine: mlxEngine)
        wireModelsReadyCallback(transcriber)
        wireRetrySchedulerCallbacks()
    }

    // MARK: - Lifecycle

    public func start(config: Config) {
        queue.async { self.startDirectoryWatcher(config: config) }
    }

    public func stop() {
        queue.async {
            self.directoryWatcher?.stop()
            self.directoryWatcher = nil
            self.stopMemoryPoll()
            self.speakerRegistry?.flushPendingSaves()
        }
    }

    public func waitForCompletion(timeout: TimeInterval = 600) {
        let (transcriber, summarizer, isTranscribing, isSummarizing) = queue.sync {
            (self.transcriber, self.summarizer, _isTranscribing, _isSummarizing)
        }
        if let transcriber, isTranscribing {
            log("Waiting for transcription to complete...")
            let completed = transcriber.waitForCompletion(timeout: timeout)
            if !completed {
                log("Transcription timed out after \(Int(timeout / 60)) minutes")
            }
        }
        if let summarizer, isSummarizing {
            log("Waiting for summarization to complete...")
            let completed = summarizer.waitForCompletion(timeout: timeout)
            if !completed {
                log("Summarization timed out after \(Int(timeout / 60)) minutes")
            }
        }
    }

    // MARK: - Memory Deferral

    private func startMemoryPollIfNeeded() {
        guard _memoryPollTimer == nil,
              !(_memoryDeferredPaths.isEmpty && _pendingResummarize.isEmpty && _pendingRetranscribe.isEmpty)
        else { return }
        log("Memory poll started — \(_memoryDeferredPaths.count) deferred, " +
            "\(_pendingResummarize.count + _pendingRetranscribe.count) queued")
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.memoryPollInterval,
                       repeating: Self.memoryPollInterval,
                       leeway: .seconds(2))
        timer.setEventHandler { [weak self] in
            self?.checkMemoryAndRetryDeferred()
        }
        _memoryPollTimer = timer
        timer.resume()
    }

    /// Cancel the memory poll timer. Must be called on `queue`.
    private func stopMemoryPoll() {
        _memoryPollTimer?.cancel()
        _memoryPollTimer = nil
    }

    private func freeMemoryBeforeSummaryPhase() {
        if let transcriber, !_isTranscribing {
            transcriber.unloadModels()
            _transcriptionModelsReady = false
        }
        MLXSummarizer.clearMemoryCache()
    }

    private func deferIfInsufficientMemoryForSummary(mergedPath: String, label: String) -> Bool {
        let model = summarizer?.readSummaryModel() ?? Config.defaultSummaryModel
        let needed = MemoryPressureGuard.summarizationMinimumBytes(forModel: model)
        let admission = memoryAdmission(needed)
        guard !admission.admitted else { return false }
        let reason = admission.shortfall
        Log.throttled("Deferring \(label) for \(mergedPath) — \(reason) for \(model) " +
                      "[\(MemoryPressureGuard.memoryBreakdown())]",
                      tag: "Pipeline", key: "defer:\(mergedPath)", minInterval: 300)
        _currentMergedPath = nil
        _memoryDeferredPaths[mergedPath] = needed
        startMemoryPollIfNeeded()
        onError?("\(label.capitalized) Deferred", "\(reason). Will retry automatically.")
        notifyStatusChange()
        return true
    }

    static func resumablePaths(_ deferred: [String: UInt64], pressure: MemoryPressureGuard.PressureLevel?,
                               availableBytes: UInt64) -> Set<String> {
        Set(deferred.filter {
            MemoryPressureGuard.admits(pressure: pressure, availableBytes: availableBytes, requiredBytes: $0.value)
        }.keys)
    }

    private func smallestDeferredRequirement() -> UInt64 {
        var requirements = Array(_memoryDeferredPaths.values)
        if let next = _pendingResummarize.first {
            requirements.append(MemoryPressureGuard.summarizationMinimumBytes(forModel: next.settings.model))
        }
        requirements += _pendingRetranscribe.values.map { transcriptionMinimumBytes(storedModel: $0.model) }
        return requirements.min() ?? MemoryPressureGuard.summarizationMinimumBytes
    }

    private func checkMemoryAndRetryDeferred() {
        guard !_memoryDeferredPaths.isEmpty || !_pendingResummarize.isEmpty || !_pendingRetranscribe.isEmpty else {
            stopMemoryPoll()
            return
        }

        let pressure = MemoryPressureGuard.pressureLevel()
        let available = MemoryPressureGuard.availableMemoryBytes()
        let required = smallestDeferredRequirement()
        guard MemoryPressureGuard.admits(pressure: pressure, availableBytes: available, requiredBytes: required) else {
            let reason = MemoryPressureGuard.shortfall(pressure: pressure, availableBytes: available,
                                                       requiredBytes: required)
            Log.throttled("Memory poll: \(reason) [\(MemoryPressureGuard.memoryBreakdown())] — " +
                          "\(_memoryDeferredPaths.count) deferred, \(_pendingResummarize.count) queued — " +
                          "nothing can run until memory frees",
                          tag: "Pipeline", key: "mem-poll-low", minInterval: 300)
            notifyStatusChange()
            return
        }

        let resumable = Self.resumablePaths(_memoryDeferredPaths, pressure: pressure, availableBytes: available)
        if !resumable.isEmpty {
            let count = resumable.count
            let availMB = MemoryPressureGuard.availableMemoryMB().map { "\($0)" } ?? "?"
            log("Memory available (\(availMB) MB) — resuming \(count) deferred path(s)")
            for path in resumable {
                failedPaths.removeValue(forKey: path)
                _memoryDeferredPaths.removeValue(forKey: path)
            }
            onError?("Memory Available", "Resuming deferred pipeline work (\(count) recording\(count == 1 ? "" : "s")).")
            directoryWatcher?.triggerScan()
        }

        drainNextPendingRetranscribe()
        drainNextPendingResummarize()

        if _memoryDeferredPaths.isEmpty, _pendingResummarize.isEmpty, _pendingRetranscribe.isEmpty {
            stopMemoryPoll()
        }
        notifyStatusChange()
    }

    // MARK: - Processing

    public func transcribe(mergedPath: String) {
        queue.async {
            guard let transcriber = self.transcriber else { return }
            self._readyPaths.insert(mergedPath)
            guard !self._isTranscribing, !self._isSummarizing, !self._isMerging else {
                self.log("Deferring transcription for \(mergedPath): another heavy op in progress")
                return
            }
            guard !(self.isCallActive?() ?? false) else {
                self.log("Deferring transcription for \(mergedPath): call in progress")
                return
            }
            guard !self.deferTranscriptionIfLowMemory(mergedPath) else { return }
            if !transcriber.modelsReady, transcriber.modelLoadingError == nil {
                transcriber.startLoadingModels()
            }
            self._isTranscribing = true
            self._readyPaths.remove(mergedPath)
            self._currentMergedPath = mergedPath
            self._progressStatus = transcriber.modelsReady ? .extractingAudio : .loadingModels
            self.log("Starting transcription for \(mergedPath)")
            transcriber.transcribeAsync(mergedPath)
            self.notifyStatusChange()
        }
    }

    private var transcriptionMinimumBytes: UInt64 {
        MemoryPressureGuard.transcriptionMinimumBytes(for: (_config ?? Config()).sttModel)
    }

    private func transcriptionMinimumBytes(storedModel: String) -> UInt64 {
        STTModel(storedValue: storedModel).map(MemoryPressureGuard.transcriptionMinimumBytes(for:))
            ?? transcriptionMinimumBytes
    }

    private func deferTranscriptionIfLowMemory(_ mergedPath: String) -> Bool {
        let admission = memoryAdmission(transcriptionMinimumBytes)
        guard !admission.admitted else { return false }
        let reason = admission.shortfall
        log("Deferring transcription for \(mergedPath) — \(reason)")
        _memoryDeferredPaths[mergedPath] = admission.requiredBytes
        startMemoryPollIfNeeded()
        onError?("Transcription Deferred", "\(reason). Will retry automatically.")
        notifyStatusChange()
        return true
    }

    // MARK: - Directory Watcher

    /// Private helper — must be called on `queue` (callers use self-dispatching public API).
    func startDirectoryWatcher(config: Config) {
        guard config.transcriptionEnabled || config.summaryEnabled || config.keepWAVFiles else { return }

        _config = config

        _cancelledPaths = Self.scanCancelledPaths(in: config.resolvedOutputDirectory)
        if !_cancelledPaths.isEmpty {
            log("Restored \(_cancelledPaths.count) cancelled recording(s)")
            notifyStatusChange()
        }

        _terminalPaths = Self.scanTerminalPaths(in: config.resolvedOutputDirectory)
        if !_terminalPaths.isEmpty {
            log("Restored \(_terminalPaths.count) recording(s) in a terminal state (noSpeech/failed)")
        }

        let (restored, migratedTasks) = ModelMaintenance.migrate(
            queue: ResummarizeQueueStore.load(), to: config.summaryModel)
        if migratedTasks > 0 {
            log("Migrated \(migratedTasks) queued re-summarize task(s) off retired models → \(config.summaryModel)")
            ResummarizeQueueStore.save(restored)
        }
        _pendingResummarize = restored
        if !_pendingResummarize.isEmpty {
            log("Restored \(_pendingResummarize.count) queued re-summarize request(s)")
            startMemoryPollIfNeeded()
            drainNextPendingResummarize()
        }

        let watcher = OutputDirectoryWatcher(outputDirectory: config.resolvedOutputDirectory)
        self.directoryWatcher = watcher

        watcher.start { [weak self] in
            guard let self else { return }
            self.queue.async { self.handleWatcherTick(watcher: watcher, config: self._config ?? config) }
        }
    }

    private static func scanCancelledPaths(in directory: String) -> Set<String> {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: directory) else { return [] }
        var result: Set<String> = []
        for name in entries where name.hasSuffix("_meta.yaml") {
            let metaPath = URL(fileURLWithPath: directory).appendingPathComponent(name).path
            guard let meta = RecordingMetadataStore.load(from: metaPath), meta.pipelineCancelled else { continue }
            let prefix = String(name.dropLast("_meta.yaml".count))
            let mergedPath = URL(fileURLWithPath: directory)
                .appendingPathComponent("\(prefix)_merged.m4a").path
            result.insert(mergedPath)
        }
        return result
    }

    static func scanTerminalPaths(in directory: String) -> Set<String> {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: directory) else { return [] }
        var result: Set<String> = []
        for name in entries where name.hasSuffix("_meta.yaml") {
            let metaPath = URL(fileURLWithPath: directory).appendingPathComponent(name).path
            guard let meta = RecordingMetadataStore.load(from: metaPath),
                  meta.processing?.terminal != nil else { continue }
            let prefix = String(name.dropLast("_meta.yaml".count))
            let mergedPath = URL(fileURLWithPath: directory)
                .appendingPathComponent("\(prefix)_merged.m4a").path
            result.insert(mergedPath)
        }
        return result
    }

    // MARK: - Persistent Processing Status (crash-loop breaker)

    private func updateProcessing(_ mergedPath: String,
                                  _ mutate: (inout RecordingMetadata.ProcessingStatus) -> Void) {
        RecordingFiles.lock.lock()
        defer { RecordingFiles.lock.unlock() }
        let mp = PathUtils.metaPath(for: mergedPath)
        var meta = RecordingMetadataStore.loadOrCreate(at: mp)
        var status = meta.processing ?? RecordingMetadata.ProcessingStatus()
        mutate(&status)
        meta.processing = status
        try? RecordingMetadataStore.save(meta, to: mp)
    }

    private func parkIfCrashLooping(_ mergedPath: String, model: String) -> Int? {
        RecordingFiles.lock.lock()
        defer { RecordingFiles.lock.unlock() }
        let mp = PathUtils.metaPath(for: mergedPath)
        var meta = RecordingMetadataStore.loadOrCreate(at: mp)
        var status = meta.processing ?? RecordingMetadata.ProcessingStatus()
        if status.summaryAttempts >= Self.maxSummaryAttempts {
            status.terminal = .failed
            status.lastReason = "Summarization crashed \(status.summaryAttempts)× — the model " +
                "(\(MemoryPressureGuard.summarizationMinimumBytes(forModel: model) / 1_073_741_824) GB+) " +
                "is likely too large for this Mac's memory. Re-summarize to retry, or pick a smaller model."
            meta.processing = status
            try? RecordingMetadataStore.save(meta, to: mp)
            _terminalPaths.insert(mergedPath)
            log("Parked \(mergedPath) as failed after \(status.summaryAttempts) crashed attempts")
            errorReporter.report(.summarizationFailed,
                                 message: "\(URL(fileURLWithPath: mergedPath).lastPathComponent): " +
                                          "parked after \(status.summaryAttempts) crashes")
            return nil
        }
        let retryLevel = status.summaryAttempts
        status.summaryAttempts += 1
        meta.processing = status
        try? RecordingMetadataStore.save(meta, to: mp)
        return retryLevel
    }

    private func resetSummaryAttempts(_ mergedPath: String, clearTerminal: Bool) {
        updateProcessing(mergedPath) { status in
            status.summaryAttempts = 0
            if clearTerminal { status.terminal = nil; status.lastReason = nil }
        }
        if clearTerminal { _terminalPaths.remove(mergedPath) }
    }

    private func markNoSpeech(_ mergedPath: String) {
        updateProcessing(mergedPath) { status in
            status.terminal = .noSpeech
            status.lastReason = "No speech detected"
        }
        _terminalPaths.insert(mergedPath)
    }

    private func clearTerminalState(_ mergedPath: String) {
        guard _terminalPaths.remove(mergedPath) != nil
            || RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))?.processing != nil
        else { return }
        updateProcessing(mergedPath) { status in
            status.terminal = nil
            status.lastReason = nil
            status.summaryAttempts = 0
        }
    }

    private func drainNextPendingResummarize() {
        guard _config?.summaryEnabled != false,
              !_isSummarizing, !_isTranscribing, let next = _pendingResummarize.first else { return }
        let config = _config ?? Config()
        resummarizeOnQueue(mergedPath: next.mergedPath, srtPath: next.srtPath,
                           settings: next.settings, globalConfig: config, fromQueue: true)
    }

    private func handleWatcherTick(watcher: OutputDirectoryWatcher, config: Config) {
        guard !_isTranscribing, !_isSummarizing, !_isMerging else { return }
        let callActive = isCallActive?() ?? false
        let now = Date()
        let cooldown = failureCooldown
        failedPaths = failedPaths.filter { now.timeIntervalSince($0.value) < cooldown }
        let excludePaths = Set(failedPaths.keys).union(_memoryDeferredPaths.keys)
            .union(_cancelledPaths).union(_terminalPaths)
            .union(_pendingRetranscribe.keys)
        let work = watcher.scanOnce(
            transcriptionEnabled: callActive ? false : config.transcriptionEnabled,
            summaryEnabled: callActive ? false : config.summaryEnabled,
            excludePaths: excludePaths,
            readyPaths: _readyPaths
        )
        if let work {
            let pendingCount = watcher.countPendingFiles(
                transcriptionEnabled: callActive ? false : config.transcriptionEnabled,
                summaryEnabled: callActive ? false : config.summaryEnabled,
                excludePaths: excludePaths,
                readyPaths: _readyPaths
            )
            if _fileQueueTotal == 0 {
                _fileQueueTotal = pendingCount
                _fileQueueCurrent = 1
            } else {
                _fileQueueCurrent = _fileQueueTotal - pendingCount + 1
                if pendingCount > _fileQueueTotal {
                    _fileQueueTotal = pendingCount
                }
            }
            processWatcherResult(work)
        } else if !_rebuildQueue.isEmpty, !callActive {
            processRebuildBatch(config: config)
        } else {
            if _fileQueueTotal > 0 || _isProcessingRebuildBatch {
                _fileQueueTotal = 0
                _fileQueueCurrent = 0
                _isProcessingRebuildBatch = false
                notifyStatusChange()
            }
        }
    }

    public func triggerScan() {
        queue.async { self.directoryWatcher?.triggerScan() }
    }

    public func restartDirectoryWatcher(config: Config) {
        queue.async {
            self.directoryWatcher?.stop()
            self.directoryWatcher = nil
            self.startDirectoryWatcher(config: config)
        }
    }

    // MARK: - Rebuild Queue

    public func queueRebuild(mergedPath: String) {
        queue.async {
            let fm = FileManager.default
            try? fm.removeItem(atPath: PathUtils.transcriptPath(for: mergedPath))
            try? fm.removeItem(atPath: PathUtils.summaryPath(for: mergedPath))
            try? fm.removeItem(atPath: PathUtils.summaryDebugPath(for: mergedPath))
            let metaPath = PathUtils.metaPath(for: mergedPath)
            RecordingMetadataStore.resetTitle(at: metaPath)
            self.clearCancelled(mergedPath: mergedPath)

            guard !self._rebuildQueue.contains(mergedPath) else { return }
            self._rebuildQueue.append(mergedPath)
            self.log("Rebuild queued: \(mergedPath) (queue size: \(self._rebuildQueue.count))")
            self.notifyStatusChange()

            self.directoryWatcher?.triggerScan()
        }
    }

    private func processRebuildBatch(config: Config) {
        guard !_rebuildQueue.isEmpty else {
            _isProcessingRebuildBatch = false
            return
        }
        _isProcessingRebuildBatch = true

        let mergedPath = _rebuildQueue.removeFirst()
        let fm = FileManager.default
        let srtPath = PathUtils.transcriptPath(for: mergedPath)
        let summaryPath = PathUtils.summaryPath(for: mergedPath)

        if config.transcriptionEnabled, !fm.fileExists(atPath: srtPath) {
            log("Rebuild batch: transcribing \(mergedPath) (\(_rebuildQueue.count) remaining)")
            transcribe(mergedPath: mergedPath)
        } else if config.summaryEnabled, fm.fileExists(atPath: srtPath), !fm.fileExists(atPath: summaryPath),
                  OutputDirectoryWatcher.allowsAutoSummary(mergedPath) {
            log("Rebuild batch: summarizing \(mergedPath) (\(_rebuildQueue.count) remaining)")
            executeSummarizationPhase(for: mergedPath, srtPath: srtPath)
        } else {
            log("Rebuild batch: skipping \(mergedPath) (already processed)")
            processRebuildBatch(config: config)
        }
    }

    // MARK: - Unified Summarization Phase

    private func executeSummarizationPhase(
        for mergedPath: String,
        transcript: TranscriptionResult? = nil,
        srtPath: String? = nil,
        titleOnly: Bool = false,
        summaryPath: String? = nil
    ) {
        guard let summarizer, OutputDirectoryWatcher.allowsAutoSummary(mergedPath) else {
            _currentMergedPath = nil
            onSessionPipelineComplete?(mergedPath)
            return
        }

        if isCallActive?() ?? false {
            log("Deferring summarization for \(mergedPath): call in progress")
            _currentMergedPath = nil
            notifyStatusChange()
            return
        }

        if titleOnly {
            guard let summaryPath else {
                log("executeSummarizationPhase: titleOnly but no summaryPath for \(mergedPath)")
                _currentMergedPath = nil
                return
            }
            freeMemoryBeforeSummaryPhase()
            if deferIfInsufficientMemoryForSummary(mergedPath: mergedPath, label: "title generation") {
                return
            }
            do {
                let summaryContent = try String(contentsOfFile: summaryPath, encoding: .utf8)
                _isSummarizing = true
                _currentMergedPath = mergedPath
                log("Generating title for \(mergedPath)")
                summarizer.generateTitleAsync(summaryContent, for: mergedPath)
                notifyStatusChange()
            } catch {
                log("Failed to read summary \(summaryPath): \(error)")
                _currentMergedPath = nil
            }
            return
        }

        let result: TranscriptionResult
        if let transcript {
            result = transcript
        } else if let srtPath {
            do {
                let parsed = try SRTParser.parse(contentsOf: srtPath)
                guard !parsed.segments.isEmpty else {
                    log("Empty transcript at \(srtPath) — marking noSpeech (no summary needed)")
                    markNoSpeech(mergedPath)
                    _currentMergedPath = nil
                    notifyStatusChange()
                    return
                }
                result = parsed
            } catch {
                log("Failed to parse SRT \(srtPath): \(error)")
                _currentMergedPath = nil
                return
            }
        } else {
            log("executeSummarizationPhase: no transcript source for \(mergedPath)")
            _currentMergedPath = nil
            return
        }

        let metaForNames = RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))
        summarizer.speakerNames = SpeakerNameResolver.resolve(
            metadata: metaForNames,
            registry: self.speakerRegistry
        )

        freeMemoryBeforeSummaryPhase()
        if deferIfInsufficientMemoryForSummary(mergedPath: mergedPath, label: "summarization") {
            return
        }

        let model = _config?.summaryModel ?? Config.defaultSummaryModel
        guard let retryLevel = parkIfCrashLooping(mergedPath, model: model) else {
            _currentMergedPath = nil
            notifyStatusChange()
            return
        }
        summarizer.memoryRetryLevel = retryLevel

        _isSummarizing = true
        _currentMergedPath = mergedPath
        _activeSummarizer = summarizer
        CrashReporter.updateOperation(summarizeBreadcrumb(mergedPath, result, model: model))
        log("Starting summarization for \(mergedPath)")
        summarizer.summarizeAsync(result, for: mergedPath)
        notifyStatusChange()
    }

    private func summarizeBreadcrumb(_ mergedPath: String, _ result: TranscriptionResult, model: String) -> String {
        let file = URL(fileURLWithPath: mergedPath).lastPathComponent
        let words = result.segments.reduce(0) { $0 + $1.text.split(separator: " ").count }
        let avail = MemoryPressureGuard.availableMemoryMB().map { "\($0)" } ?? "?"
        return "summarize file=\(file) model=\(model) words=\(words) availMB=\(avail)"
    }

    /// Act on a watcher scan result. Must be called on the internal queue.
    private func processWatcherResult(_ work: OutputDirectoryWatcher.PendingWork) {
        switch work {
        case .merge(let micPath, let systemPath, let outputPath):
            _isMerging = true
            _currentMergedPath = outputPath
            log("Watcher: starting re-merge for \(outputPath)")
            notifyStatusChange()
            let merger = AudioMerger()
            Task.detached(priority: .utility) { [weak self] in
                do {
                    try await merger.merge(micPath: micPath, systemPath: systemPath, outputPath: outputPath)
                    guard let self else { return }
                    self.queue.async {
                        self._isMerging = false
                        self.onWorkComplete?()
                        self.failedPaths.removeValue(forKey: outputPath)
                        self.log("Watcher: re-merge complete: \(outputPath)")
                        let recording = self.isCallActive?() ?? false
                        if self.transcriber != nil, !recording, !self._cancelledPaths.contains(outputPath) {
                            self.transcribe(mergedPath: outputPath)
                        } else {
                            self._currentMergedPath = nil
                            self.notifyStatusChange()
                        }
                    }
                } catch {
                    guard let self else { return }
                    self.queue.async {
                        self._isMerging = false
                        self._currentMergedPath = nil
                        self.failedPaths[outputPath] = Date()
                        self.log("Watcher: re-merge failed for \(outputPath): \(error)")
                        self.errorReporter.report(.mergeFailed, message: "\(error)")
                        self.writeDiagnosticReport(stage: .merge, error: "\(error)", mergedPath: outputPath)
                        self.notifyStatusChange()
                    }
                }
            }

        case .transcribe(let mergedPath):
            guard transcriber != nil else { return }
            self.transcribe(mergedPath: mergedPath)

        case .summarize(let mergedPath, let srtPath):
            executeSummarizationPhase(for: mergedPath, srtPath: srtPath)

        case .generateTitle(let mergedPath, let summaryPath):
            executeSummarizationPhase(for: mergedPath, titleOnly: true, summaryPath: summaryPath)
        }
    }

    // MARK: - Config Changes

    public func rebuildTranscriber(config: Config) {
        queue.async {
            self._config = config
            guard config.transcriptionEnabled else { return }
            self.transcriber?.onTranscriptionComplete = nil
            self.transcriber?.onProgress = nil
            self.transcriber?.onModelsReady = nil
            self.transcriber?.cancel()
            self.transcriber?.unloadModels()
            self._isTranscribing = false
            self._currentMergedPath = nil
            self._progressStatus = nil

            self._modelFailurePaths.removeAll()
            self.retryScheduler.cancel(kind: .stt)
            let t = Self.makeTranscriber(config: config, hostVoiceprint: self.hostVoiceprint)
            self.transcriber = t
            self.wireTranscriberCallbacks(t)
            self.wireModelsReadyCallback(t)
            t.startLoadingModels()
            self.errorReporter.resolve(.transcriptionFailed)
            self.errorReporter.resolve(.modelDownloadFailed)
            self._transcriptionModelsReady = false
            self.log("Switched STT: model=\(config.sttModel.rawValue), language=\(config.sttLanguage ?? "auto")")
            self.notifyStatusChange()
        }
    }

    public func rebuildSummarizer(config: Config) {
        queue.async {
            self._config = config
            if !config.summaryEnabled { self._activeSummarizer?.cancel() }
            self.tearDownSummarizer()
            guard let built = Self.makeSummarizerIfEnabled(config: config) else {
                if !self._pendingResummarize.isEmpty {
                    self._pendingResummarize.removeAll()
                    ResummarizeQueueStore.save([])
                }
                self.log("Summaries turned off")
                self.notifyStatusChange()
                return
            }
            self.summarizer = built.0
            self.mlxEngine = built.1
            self.wireSummarizerCallbacks(built.0, mlxEngine: built.1)
            self.log("Rebuilt summarizer: model=\(config.summaryModel)")
            self.notifyStatusChange()
            self.drainNextPendingResummarize()
        }
    }

    private func tearDownSummarizer() {
        summarizer?.onSummaryComplete = nil
        summarizer?.onTitleComplete = nil
        summarizer?.cancel()
        _activeSummarizer = nil
        CrashReporter.updateOperation(nil)
        mlxEngine?.unload()
        summarizer = nil
        mlxEngine = nil
        if _isSummarizing {
            _currentMergedPath = nil
            _progressStatus = nil
        }
        _isSummarizing = false
        retryScheduler.cancel(kind: .summary)
        _pendingSummaryRetryPaths.removeAll()
        errorReporter.resolve(.summarizationFailed)
    }

    public func disableTranscription() {
        queue.async {
            self.transcriber?.onTranscriptionComplete = nil
            self.transcriber?.onProgress = nil
            self.transcriber?.onModelsReady = nil
            self.transcriber?.cancel()
            self.transcriber?.unloadModels()
            self.transcriber = nil
            self._isTranscribing = false
            self._currentMergedPath = nil
            self._transcriptionModelsReady = false

            self._modelFailurePaths.removeAll()
            self.retryScheduler.cancel(kind: .stt)
            self.errorReporter.resolve(.transcriptionFailed)
            self.errorReporter.resolve(.modelDownloadFailed)
        }
    }

    public func disableSummarization() {
        queue.async {
            self.tearDownSummarizer()
            self.notifyStatusChange()
        }
    }

    // MARK: - Per-Recording Re-summarization

    public func resummarize(mergedPath: String, srtPath: String, settings: RecordingMetadata.SummarySettings, globalConfig: Config) {
        let offered = RecordingMetadata.SummarySettings(
            model: Config.offeredSummaryModel(for: settings.model, fallback: globalConfig.summaryModel),
            language: settings.language, customPrompt: settings.customPrompt)
        queue.async { self.resummarizeOnQueue(mergedPath: mergedPath, srtPath: srtPath, settings: offered, globalConfig: globalConfig) }
    }

    public func retranscribe(mergedPath: String, settings: RecordingMetadata.STTSettings, globalConfig: Config) {
        queue.async { self.retranscribeOnQueue(mergedPath: mergedPath, settings: settings, globalConfig: globalConfig) }
    }

    public func cancelProcessing(mergedPath: String) {
        queue.async {
            self._cancelledPaths.insert(mergedPath)
            RecordingMetadataStore.setPipelineCancelled(true, at: PathUtils.metaPath(for: mergedPath))

            if self._currentMergedPath == mergedPath, self._isTranscribing {
                self.log("Cancelling in-flight transcription for \(mergedPath)")
                (self._activeRetranscriber ?? self.transcriber)?.cancel()
                self.notifyStatusChange()
                return
            }
            if self._currentMergedPath == mergedPath, self._isSummarizing {
                self.log("Cancelling in-flight summarization for \(mergedPath)")
                self._activeSummarizer?.cancel()
                self.notifyStatusChange()
                return
            }
            self.removePendingResummarize(mergedPath: mergedPath)
            self._pendingRetranscribe.removeValue(forKey: mergedPath)
            self.notifyStatusChange()
        }
    }

    public func forgetRecording(mergedPath: String) {
        queue.async {
            self.removePendingResummarize(mergedPath: mergedPath)
            self._pendingRetranscribe.removeValue(forKey: mergedPath)
            self._memoryDeferredPaths.removeValue(forKey: mergedPath)
            self.failedPaths.removeValue(forKey: mergedPath)
            if self._currentMergedPath == mergedPath {
                if self._isTranscribing { (self._activeRetranscriber ?? self.transcriber)?.cancel() }
                self._activeSummarizer?.cancel()
            }
            self.notifyStatusChange()
        }
    }

    public func processRecording(mergedPath: String) {
        queue.async {
            self.clearCancelled(mergedPath: mergedPath)
            self.notifyStatusChange()
            self.directoryWatcher?.triggerScan()
        }
    }

    private func clearCancelled(mergedPath: String) {
        guard _cancelledPaths.remove(mergedPath) != nil else { return }
        RecordingMetadataStore.setPipelineCancelled(false, at: PathUtils.metaPath(for: mergedPath))
    }

    private func resummarizeOnQueue(
        mergedPath: String, srtPath: String, settings: RecordingMetadata.SummarySettings,
        globalConfig: Config, fromQueue: Bool = false
    ) {
        guard _config?.summaryEnabled != false else {
            log("Re-summarize skipped for \(mergedPath): summaries are turned off")
            onError?("Summaries Are Off", "Turn on Summaries in Settings \u{2192} Recognition to summarize recordings.")
            return
        }
        clearCancelled(mergedPath: mergedPath)
        if !fromQueue { clearTerminalState(mergedPath) }
        let request = PendingResummarize(mergedPath: mergedPath, srtPath: srtPath, settings: settings)

        func deferRequest(_ title: String, _ body: String) {
            enqueueResummarize(request)
            startMemoryPollIfNeeded()
            if !fromQueue { onError?(title, body) }
            notifyStatusChange()
        }

        guard !_isSummarizing else {
            deferRequest("Re-summarize Queued", "Another summary is in progress — this one is queued and will run next.")
            return
        }
        guard !_isTranscribing else {
            deferRequest("Re-summarize Queued", "Transcription is in progress — queued; it will run when transcription finishes.")
            return
        }
        freeMemoryBeforeSummaryPhase()
        let neededBytes = MemoryPressureGuard.summarizationMinimumBytes(forModel: settings.model)
        let admission = memoryAdmission(neededBytes)
        guard admission.admitted else {
            let reason = admission.shortfall
            Log.throttled("Resummarize deferred for \(mergedPath) — \(reason) for \(settings.model) " +
                          "[\(MemoryPressureGuard.memoryBreakdown())]",
                          tag: "Pipeline", key: "resummarize-defer:\(mergedPath)", minInterval: 300)
            deferRequest("Re-summarize Queued",
                         "\(reason). Queued — it runs automatically later, and survives restarting the app.")
            return
        }
        enqueueResummarize(request)
        do {
            let result = try SRTParser.parse(contentsOf: srtPath)
            guard !result.segments.isEmpty else {
                log("Resummarize: empty transcript at \(srtPath), skipping")
                removePendingResummarize(mergedPath: mergedPath)
                return
            }

            let storedCustom = settings.customPrompt.flatMap { $0.isEmpty ? nil : $0 }
            let promptTemplate: SummaryPrompt = storedCustom != nil ? .custom : .meetingSummary
            let mlx = MLXSummarizer(modelID: settings.model)
            let engine: SummaryEngine = mlx
            let tempSummarizer = Summarizer(
                engine: engine,
                promptTemplate: promptTemplate,
                customPrompt: storedCustom,
                summaryLanguage: settings.language,
                summaryModel: settings.model,
                saveSummaryDebug: globalConfig.saveDebugFiles
            )

            let metaForNames = RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))
            tempSummarizer.speakerNames = SpeakerNameResolver.resolve(
                metadata: metaForNames,
                registry: self.speakerRegistry,
                hostName: globalConfig.hostName
            )

            tempSummarizer.onProgress = { [weak self] progress in
                guard let self else { return }
                self.queue.async {
                    self._progressStatus = progress
                    self.notifyStatusChangeThrottled()
                }
            }
            mlx.onDownloadProgress = { [weak self] progress in
                guard let self else { return }
                self.queue.async {
                    self._progressStatus = progress
                    self.notifyStatusChangeThrottled()
                }
            }
            tempSummarizer.onSummaryComplete = { [weak self] path, completionResult in
                guard let self else { return }
                self.queue.async { self.handleResummarizeComplete(path: path, result: completionResult, settings: settings, mlx: mlx) }
            }

            guard let retryLevel = parkIfCrashLooping(mergedPath, model: settings.model) else {
                removePendingResummarize(mergedPath: mergedPath)
                _currentMergedPath = nil
                notifyStatusChange()
                drainNextPendingResummarize()
                return
            }
            tempSummarizer.memoryRetryLevel = retryLevel

            _isSummarizing = true
            _currentMergedPath = mergedPath
            _activeSummarizer = tempSummarizer
            CrashReporter.updateOperation(summarizeBreadcrumb(mergedPath, result, model: settings.model))
            log("Re-summarize: starting for \(mergedPath) with model=\(settings.model)")
            tempSummarizer.summarizeAsync(result, for: mergedPath)
            notifyStatusChange()
        } catch {
            log("Re-summarize: failed to parse SRT \(srtPath): \(error)")
            removePendingResummarize(mergedPath: mergedPath)
            if !RecordingFiles.isDeleted(mergedPath) { onError?("Re-summarize Failed", "Could not read the transcript for this recording.") }
            drainNextPendingResummarize()
        }
    }

    private func retranscribeOnQueue(
        mergedPath: String, settings: RecordingMetadata.STTSettings,
        globalConfig: Config, fromDrain: Bool = false
    ) {
        clearCancelled(mergedPath: mergedPath)
        if !fromDrain { clearTerminalState(mergedPath) }

        if !fromDrain {
            let fm = FileManager.default
            try? fm.removeItem(atPath: PathUtils.transcriptPath(for: mergedPath))
            let metaPath = PathUtils.metaPath(for: mergedPath)
            RecordingMetadataStore.clearSpeakers(at: metaPath)
            if globalConfig.summaryEnabled, OutputDirectoryWatcher.allowsAutoSummary(mergedPath) {
                try? fm.removeItem(atPath: PathUtils.summaryPath(for: mergedPath))
                try? fm.removeItem(atPath: PathUtils.summaryDebugPath(for: mergedPath))
                RecordingMetadataStore.clearPipelineTitleIfNotUserEdited(at: metaPath)
            }
        }

        func deferRequest(_ body: String) {
            _pendingRetranscribe[mergedPath] = settings
            startMemoryPollIfNeeded()
            if !fromDrain { onError?("Re-transcribe Queued", body) }
            notifyStatusChange()
        }
        guard !_isTranscribing, !_isSummarizing, !_isMerging else {
            deferRequest("Another recording is being processed — this one is queued and will run next.")
            return
        }
        let admission = memoryAdmission(transcriptionMinimumBytes(storedModel: settings.model))
        guard admission.admitted else {
            deferRequest("\(admission.shortfall). Queued — runs automatically later.")
            return
        }

        _pendingRetranscribe.removeValue(forKey: mergedPath)

        var jobConfig = globalConfig
        if let model = STTModel(storedValue: settings.model) { jobConfig.sttModel = model }
        jobConfig.sttLanguage = settings.language
        let temp = makeRetranscriber(jobConfig, hostVoiceprint)
        temp.onProgress = { [weak self] progress in
            guard let self else { return }
            self.queue.async {
                self._progressStatus = progress
                self.notifyStatusChangeThrottled()
            }
        }
        temp.onTranscriptionComplete = { [weak self] path, result in
            guard let self else { return }
            self.queue.async {
                self.handleRetranscribeComplete(mergedPath: path, result: result, settings: settings, worker: temp)
            }
        }

        _isTranscribing = true
        _currentMergedPath = mergedPath
        _activeRetranscriber = temp
        _progressStatus = .loadingModels
        temp.startLoadingModels()
        log("Re-transcribe: starting for \(mergedPath) with model=\(settings.model), language=\(settings.language ?? "auto")")
        temp.transcribeAsync(mergedPath)
        notifyStatusChange()
    }

    private func handleRetranscribeComplete(
        mergedPath: String, result: Result<TranscriptionResult, Error>,
        settings: RecordingMetadata.STTSettings, worker: Transcriber
    ) {
        worker.unloadModels()
        _activeRetranscriber = nil
        if case .success = result {
            RecordingMetadataStore.setSTTSettings(settings, at: PathUtils.metaPath(for: mergedPath))
        }
        handleTranscriptionComplete(mergedPath: mergedPath, result: result)
        drainNextPendingRetranscribe()
    }

    private func drainNextPendingRetranscribe() {
        guard !_isTranscribing, !_isSummarizing, !_isMerging,
              let next = _pendingRetranscribe.first else { return }
        let config = _config ?? Config()
        retranscribeOnQueue(mergedPath: next.key, settings: next.value,
                            globalConfig: config, fromDrain: true)
    }

    private func handleResummarizeComplete(
        path: String, result: Result<String, Error>,
        settings: RecordingMetadata.SummarySettings, mlx: MLXSummarizer
    ) {
        _isSummarizing = false
        _progressStatus = nil
        _currentMergedPath = nil
        _activeSummarizer = nil
        CrashReporter.updateOperation(nil)
        switch result {
        case .success:
            failedPaths.removeValue(forKey: path)
            clearCancelled(mergedPath: path)
            errorReporter.resolve(.summarizationFailed)
            let metaPath = PathUtils.metaPath(for: path)
            RecordingMetadataStore.setSummarySettings(settings, at: metaPath)
            let summaryPath = Summarizer.summaryPath(for: path)
            log("Re-summarize complete: \(summaryPath)")
            let mergedFilename = URL(fileURLWithPath: path).lastPathComponent
            let filename = PathUtils.timestampPrefix(fromMergedFilename: mergedFilename)
            errorReporter.notify(title: "Summary Complete", body: filename)
        case .failure(let error) where error is CancellationError:
            log("Re-summarize cancelled for \(path)")
        case .failure(let error):
            failedPaths[path] = Date()
            log("Re-summarize failed: \(error)")
            onError?("Summarization Failed", "\(error)")
            let mergedFilename = URL(fileURLWithPath: path).lastPathComponent
            let filename = PathUtils.timestampPrefix(fromMergedFilename: mergedFilename)
            errorReporter.report(.summarizationFailed, message: "\(filename): \(error)")
            writeDiagnosticReport(stage: .summary, error: "\(error)", mergedPath: path)
        }
        let succeeded: Bool = { if case .success = result { return true }; return false }()
        resetSummaryAttempts(path, clearTerminal: succeeded)
        mlx.unload()
        removePendingResummarize(mergedPath: path)
        onWorkComplete?()
        notifyStatusChange()
        drainNextPendingRetranscribe()
        drainNextPendingResummarize()
    }

    public func setSummaryPrompt(_ preset: SummaryPrompt) {
        queue.async { self.summarizer?.setPromptTemplate(preset) }
    }

    public func setSummaryCustomPrompt(_ prompt: String?) {
        queue.async { self.summarizer?.setCustomPrompt(prompt) }
    }

    public func setSummaryLanguage(_ language: String?) {
        queue.async { self.summarizer?.setSummaryLanguage(language) }
    }

    public func setSaveDebugFiles(_ enabled: Bool) {
        queue.async {
            self._config?.saveDebugFiles = enabled
            self.transcriber?.savesDebugFiles = enabled
            self._activeRetranscriber?.savesDebugFiles = enabled
            self.summarizer?.setSaveSummaryDebug(enabled)
            self._activeSummarizer?.setSaveSummaryDebug(enabled)
        }
    }

    public func setHostName(_ name: String?) {
        queue.async { self.summarizer?.setHostName(name) }
    }

    // MARK: - Callback Wiring

    private func wireTranscriberCallbacks(_ transcriber: Transcriber?) {
        transcriber?.onProgress = { [weak self] progress in
            guard let self else { return }
            Log.info("Transcription progress: \(progress.compactText)", tag: "Pipeline")
            self.queue.async {
                self._progressStatus = Self.overallProgress(progress, track: &self._transcriptionTrack)
                self.notifyStatusChangeThrottled()
            }
        }
        transcriber?.onTranscriptionComplete = { [weak self] mergedPath, result in
            guard let self else { return }
            self.queue.async { self.handleTranscriptionComplete(mergedPath: mergedPath, result: result) }
        }
    }

    /// Tracks are transcribed one after another and each reports its own chunks; fold them into one percentage.
    static func overallProgress(
        _ progress: PipelineProgress, track: inout (track: Int, total: Int)?
    ) -> PipelineProgress {
        switch progress {
        case let .transcribing(current, total):
            track = (current, total)
            return total > 1 ? .transcribingPercent((current - 1) * 100 / total) : progress
        case let .transcribingChunk(chunk, chunks):
            guard let track, track.total > 1, chunks > 0 else { return progress }
            return .transcribingPercent(((track.track - 1) * chunks + chunk - 1) * 100 / (chunks * track.total))
        case let .transcribingPercent(percent):
            guard let track, track.total > 1 else { return progress }
            return .transcribingPercent(((track.track - 1) * 100 + percent) / track.total)
        default:
            track = nil
            return progress
        }
    }

    private func handleTranscriptionComplete(mergedPath: String, result: Result<TranscriptionResult, Error>) {
        _isTranscribing = false
        _progressStatus = nil
        _transcriptionModelsReady = transcriber?.modelsReady ?? false
        switch RecordingFiles.isDeleted(mergedPath) ? .failure(CancellationError()) : result {
        case .success(let transcript):
            failedPaths.removeValue(forKey: mergedPath)
            clearCancelled(mergedPath: mergedPath)
            errorReporter.resolve(.transcriptionFailed)
            log("Transcription complete: \(transcript.segments.count) segments, \(transcript.speakers.count) speakers")
            if let failure = transcript.diarizationFailure {
                writeDiagnosticReport(stage: .diarize, error: failure, mergedPath: mergedPath)
            }
            let mergedFilename = URL(fileURLWithPath: mergedPath).lastPathComponent
            let filename = PathUtils.timestampPrefix(fromMergedFilename: mergedFilename)
            errorReporter.notify(title: "Transcription Complete", body: filename)
            onTranscriptionSucceeded?(mergedPath)
            let voiceprintManager = hostVoiceprint
            Task.detached(priority: .utility) {
                await Self.updateHostVoiceprint(mergedPath: mergedPath, manager: voiceprintManager)
            }
            Self.storeSpeakerEmbeddings(
                mergedPath: mergedPath, allSpeakers: transcript.speakers,
                embeddings: transcript.speakerEmbeddings ?? [:]
            )
            CallIdentityMatcher.apply(mergedPath: mergedPath)
            if let speakerRegistry { CallVoiceEnrollment.enroll(mergedPath: mergedPath, registry: speakerRegistry) }
            executeSummarizationPhase(for: mergedPath, transcript: transcript)
        case .failure(let error) where error is CancellationError:
            _currentMergedPath = nil
            transcriber?.unloadModels()
            _transcriptionModelsReady = false
            log("Transcription cancelled for \(mergedPath)")
            onWorkComplete?()
            notifyStatusChange()
            return
        case .failure(let error):
            _currentMergedPath = nil
            failedPaths[mergedPath] = Date()
            log("Transcription failed: \(error)")
            if !_transcriptionModelsReady {
                _modelFailurePaths.insert(mergedPath)
            } else {
                onError?("Transcription Failed", "\(error)")
                let mergedFilename = URL(fileURLWithPath: mergedPath).lastPathComponent
                let filename = PathUtils.timestampPrefix(fromMergedFilename: mergedFilename)
                errorReporter.report(.transcriptionFailed, message: "\(filename): \(error)")
                writeDiagnosticReport(stage: .stt, error: "\(error)", mergedPath: mergedPath)
            }
        }
        onWorkComplete?()
        notifyStatusChange()
    }

    private func wireSummarizerCallbacks(_ summarizer: Summarizer?, mlxEngine: MLXSummarizer? = nil) {
        summarizer?.onProgress = { [weak self] progress in
            guard let self else { return }
            self.queue.async {
                self._progressStatus = progress
                self.notifyStatusChangeThrottled()
            }
        }
        mlxEngine?.onDownloadProgress = { [weak self] progress in
            guard let self else { return }
            self.queue.async {
                self._progressStatus = progress
                self.notifyStatusChangeThrottled()
            }
        }
        summarizer?.onSummaryComplete = { [weak self] mergedPath, result in
            guard let self else { return }
            self.queue.async { self.handleSummaryComplete(mergedPath: mergedPath, result: result) }
        }
        summarizer?.onTitleComplete = { [weak self] mergedPath, result in
            guard let self else { return }
            self.queue.async {
                self._isSummarizing = false
                self._progressStatus = nil
                self._currentMergedPath = nil
                switch result {
                case .success:
                    self.clearCancelled(mergedPath: mergedPath)
                    self.log("Title generated for \(mergedPath)")
                case .failure(let error):
                    self.failedPaths[mergedPath] = Date()
                    self.log("Title generation failed: \(error)")
                }
                self.mlxEngine?.unload()
                self.onWorkComplete?()
                self.notifyStatusChange()
                self.drainNextPendingRetranscribe()
                self.drainNextPendingResummarize()
            }
        }
    }

    private func handleSummaryComplete(mergedPath: String, result: Result<String, Error>) {
        _isSummarizing = false
        _progressStatus = nil
        _currentMergedPath = nil
        _activeSummarizer = nil
        CrashReporter.updateOperation(nil)
        switch result {
        case .success:
            failedPaths.removeValue(forKey: mergedPath)
            resetSummaryAttempts(mergedPath, clearTerminal: true)
            clearCancelled(mergedPath: mergedPath)
            _pendingSummaryRetryPaths.removeAll()
            errorReporter.resolve(.summarizationFailed)
            retryScheduler.recordSuccess(kind: .summary)
            let summaryPath = Summarizer.summaryPath(for: mergedPath)
            log("Summary complete: \(summaryPath)")
            let mergedFilename = URL(fileURLWithPath: mergedPath).lastPathComponent
            let filename = PathUtils.timestampPrefix(fromMergedFilename: mergedFilename)
            errorReporter.notify(title: "Summary Complete", body: filename)
            onSessionPipelineComplete?(mergedPath)
        case .failure(let error) where error is CancellationError:
            resetSummaryAttempts(mergedPath, clearTerminal: true)
            log("Summarization cancelled for \(mergedPath)")
            mlxEngine?.unload()
            onWorkComplete?()
            notifyStatusChange()
            drainNextPendingResummarize()
            return
        case .failure(let error):
            failedPaths[mergedPath] = Date()
            resetSummaryAttempts(mergedPath, clearTerminal: false)
            log("Summarization failed: \(error)")
            let retryable = Self.isSummaryRetryableError(error)
            retryScheduler.recordFailure(kind: .summary, error: error, retryable: retryable)
            if retryable {
                if !_pendingSummaryRetryPaths.contains(mergedPath) {
                    _pendingSummaryRetryPaths.append(mergedPath)
                }
                log("Summary model load failed (retryable) — scheduler will retry for \(mergedPath)")
            } else {
                onError?("Summarization Failed", "\(error)")
                let mergedFilename = URL(fileURLWithPath: mergedPath).lastPathComponent
                let filename = PathUtils.timestampPrefix(fromMergedFilename: mergedFilename)
                errorReporter.report(.summarizationFailed, message: "\(filename): \(error)")
                writeDiagnosticReport(stage: .summary, error: "\(error)", mergedPath: mergedPath)
            }
        }
        mlxEngine?.unload()
        onWorkComplete?()
        notifyStatusChange()
        drainNextPendingRetranscribe()
        drainNextPendingResummarize()
    }

    private func wireModelsReadyCallback(_ transcriber: Transcriber?) {
        transcriber?.onModelsReady = { [weak self] (result: Result<Void, Error>) in
            guard let self else { return }
            self.queue.async {
                switch result {
                case .success:
                    self._transcriptionModelsReady = true
                    self.errorReporter.resolve(.modelDownloadFailed)
                    self.retryScheduler.recordSuccess(kind: .stt)
                    self.log("Transcription models ready")
                    self.requeueFailedPathsIfNeeded()
                case .failure(let error):
                    self.log("Transcription model loading failed: \(error)")
                    let retryable = Self.isRetryableError(error)
                    self.retryScheduler.recordFailure(kind: .stt, error: error, retryable: retryable)
                    if retryable {
                        self.log("STT model load failed (retryable) — scheduler will retry")
                    } else {
                        self.onError?("Model Download Failed", "\(error)")
                        let hint = "Check your internet connection and try restarting."
                        self.errorReporter.report(.modelDownloadFailed, message: "\(error)", hint: hint)
                        self.writeDiagnosticReport(stage: .stt, error: "Model loading failed: \(error)", mergedPath: nil)
                    }
                }
                self.notifyStatusChange()
            }
        }
    }

    private func wireRetrySchedulerCallbacks() {
        retryScheduler.onCountdownTick = { [weak self] text in
            guard let self else { return }
            self._retryCountdownText = text
            self.notifyStatusChange()
        }

        retryScheduler.onRetryNeeded = { [weak self] kind in
            guard let self else { return }
            switch kind {
            case .stt:
                self.performSttRetry()
            case .summary:
                self.performSummaryRetry()
            }
        }
    }

    /// Attempt to reload STT models. Must be called on the pipeline queue.
    private func performSttRetry() {
        guard let transcriber else {
            log("STT retry triggered but transcriber is nil — ignoring")
            return
        }
        _progressStatus = .retryingModelDownload
        log("Retrying STT model load (backoff elapsed)")
        transcriber.resetModelLoadingError()
        transcriber.startLoadingModels()
        notifyStatusChange()
    }

    private func performSummaryRetry() {
        guard !_pendingSummaryRetryPaths.isEmpty else {
            log("Summary retry triggered but no pending paths — ignoring")
            return
        }
        guard summarizer != nil else {
            log("Summary retry triggered but summarizer is nil — ignoring")
            return
        }
        log("Retrying summarization for \(_pendingSummaryRetryPaths.count) path(s) (backoff elapsed)")
        _progressStatus = .retryingModelDownload
        for path in _pendingSummaryRetryPaths {
            failedPaths.removeValue(forKey: path)
        }
        _pendingSummaryRetryPaths.removeAll()
        directoryWatcher?.triggerScan()
        notifyStatusChange()
    }

    private static func isSummaryRetryableError(_ error: Error) -> Bool {
        if let mlxError = error as? MLXSummarizerError {
            switch mlxError {
            case .modelDownloadFailed: return true
            case .modelLoadFailed:     return false
            }
        }
        return isRetryableError(error)
    }

    private func requeueFailedPathsIfNeeded() {
        guard !_modelFailurePaths.isEmpty else { return }
        log("STT models ready — clearing cooldown for \(_modelFailurePaths.count) model-failure path(s) and triggering scan")
        for path in _modelFailurePaths {
            failedPaths.removeValue(forKey: path)
        }
        _modelFailurePaths.removeAll()
        directoryWatcher?.triggerScan()
    }

    static func isRetryableError(_ error: Error) -> Bool {
        var underlying = error
        if case let ModelLoadCoordinator.LoadError.failed(_, _, cause) = error { underlying = cause }
        if !GigaAMMLXSpeechRecognizer.isRetryable(underlying) { return false }
        let description = "\(error)".lowercased()
        let nonRetryableKeywords = ["filenotfound", "404", "not found", "no space", "out of memory"]
        for keyword in nonRetryableKeywords where description.contains(keyword) { return false }
        let networkKeywords = ["network", "connection", "timeout", "unreachable", "offline",
                               "dns", "tls", "ssl", "socket", "download", "urlsession",
                               "nsurlerrordomain", "cfnetwork"]
        for keyword in networkKeywords where description.contains(keyword) { return true }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut,
                 .cannotConnectToHost, .dnsLookupFailed, .cannotFindHost:
                return true
            default:
                break
            }
        }
        return true
    }

    private func notifyStatusChangeThrottled() {
        let now = DispatchTime.now().uptimeNanoseconds
        guard now - lastProgressNotifyTime >= progressNotifyIntervalNs else { return }
        lastProgressNotifyTime = now
        notifyStatusChange()
    }

    private func log(_ message: String) { Log.info(message, tag: "Pipeline") }

    // MARK: - Diagnostic Reports

    func writeDiagnosticReport(stage: PipelineStage, error: String, mergedPath: String?) {
        var context: [String: String] = [:]
        if let path = mergedPath {
            context["Merged path"] = path
            let fm = FileManager.default
            if let attrs = try? fm.attributesOfItem(atPath: path),
               let size = attrs[.size] as? Int64 {
                context["File size"] = DiagnosticReporter.formatBytes(size)
            }
        }
        DiagnosticReporter.shared.writePipelineError(
            stage: stage,
            error: error,
            context: context,
            appState: _isTranscribing ? "transcribing"
                : _isSummarizing ? "summarizing"
                : _isMerging ? "merging" : "idle"
        )
    }

    // MARK: - Speaker Embeddings

    static func storeSpeakerEmbeddings(
        mergedPath: String,
        allSpeakers: [String],
        embeddings: [String: [Float]]
    ) {
        let metaPath = PathUtils.derivedPath(from: mergedPath, suffix: "meta", ext: "yaml")
        RecordingMetadataStore.mutateSpeakers(at: metaPath) { speakersMeta in
            for label in allSpeakers {
                if let embedding = embeddings[label] {
                    var speakerMeta = speakersMeta[label] ?? RecordingMetadata.SpeakerMeta()
                    speakerMeta.embedding = embedding
                    speakersMeta[label] = speakerMeta
                } else if speakersMeta[label] == nil {
                    speakersMeta[label] = RecordingMetadata.SpeakerMeta()
                }
            }
        }
        Log.info(
            "Stored speaker embeddings for \(allSpeakers.count) speakers (\(embeddings.count) with embeddings)",
            tag: "SpeakerRegistry"
        )
    }
}
