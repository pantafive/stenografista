import BrowserBridgeKit
import Foundation

// MARK: - App Lifecycle

extension App {
    public func start() throws {
        log("App starting, entering idle state")

        importer.cleanUpBeforeImports(in: _config.resolvedOutputDirectory)

        pipeline?.start(config: _config)

        if let notice = ConfigStore.sttModelMigrationNotice() {
            queue.async { [weak self] in
                self?._notice = notice
                self?.notifyStateChange()
            }
            if ConfigStore.markSTTModelMigrationNotified() {
                errorReporter.notify(title: notice.title, body: notice.body)
            }
        }

        if !UserDefaults.standard.bool(forKey: "didCleanOrphanedModelCachesV2") {
            let summaryModelIDs = Config.summaryModelChoices.map { $0.id }
                + Config.retiredSummaryModelReplacements.keys.sorted()
            DispatchQueue.global(qos: .utility).async {
                MLXSummarizer.cleanUpOrphanedModelCaches(modelIDs: summaryModelIDs)
                UserDefaults.standard.set(true, forKey: "didCleanOrphanedModelCachesV2")
            }
        }

        // Initialize Sparkle auto-updater (main thread required by Sparkle)
        let updater = AutoUpdater()
        updater.isIdle = { [weak self] in
            guard let self else { return true }
            let s = self._state
            return s == .idle
        }
        updater.isRecording = { [weak self] in self?.isRecordingInProgress ?? false }
        updater.stopRecording = { [weak self] in self?.stopRecording() }
        self.autoUpdater = updater
        updater.startUpdater()

        try micMonitor.startMonitoring()
        queue.async { [weak self] in
            self?._isMonitoring = true
            self?.startMCPServerIfNeeded()
            self?.startBrowserBridge()
            self?.notifyStateChange()
        }

        guard pipeline != nil else { return }

        startMergeRecoveryThenCleanup()
    }

    public func stop(waitForTranscription: Bool = true, completion: (() -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self else { completion?(); return }
            self.stopOnQueue(waitForTranscription: waitForTranscription, completion: completion)
        }
    }

    /// Implements stop logic; must be called on `queue`.
    private func stopOnQueue(waitForTranscription: Bool, completion: (() -> Void)?) {
        guard _isMonitoring || _state != .idle else {
            log("App already stopped")
            completion?()
            return
        }

        cleanupTimer?.cancel()
        cleanupTimer = nil

        mcpServer?.stop()
        mcpServer = nil
        browserBridge.stop()

        pipeline?.stop()

        micMonitor.stopDeactivationPolling()
        micRecorder?.stop()

        let captureToStop = audioCapture
        let sessionToStop = session
        let micPath = currentMicPath
        let pipeline = pipeline

        session = nil
        audioCapture = nil
        micRecorder = nil
        currentMicPath = nil
        currentSystemPath = nil
        micMonitor.stopMonitoring()
        _isMonitoring = false
        log("App stopped")
        handle(.shutdown)

        if let capture = captureToStop {
            Task {
                do { try await capture.stop() } catch {
                    self.log("Error stopping audio capture: \(error.localizedDescription)")
                }
            }
        }

        let finalize: () -> Void = {
            self.queue.async { self.notifyStateChange() }
            if waitForTranscription, let pipeline, pipeline.cachedStatus.isBusy {
                DispatchQueue.global(qos: .utility).async {
                    pipeline.waitForCompletion(timeout: 600)
                    completion?()
                }
            } else {
                completion?()
            }
        }

        if let session = sessionToStop, let micPath {
            let capturedPath = PathUtils.mergedPath(fromMicPath: micPath)
            _capturing[capturedPath] = .merging
            session.stop {
                session.merge { [weak self] mergedPath in
                    if let self {
                        self.queue.async {
                            self._capturing[capturedPath] = nil
                            if mergedPath != nil { self.pipeline?.transcribe(mergedPath: capturedPath) }
                        }
                    }
                    finalize()
                }
            }
        } else {
            finalize()
        }
    }

    public func stopAndWait(waitForTranscription: Bool = true) {
        let semaphore = DispatchSemaphore(value: 0)
        stop(waitForTranscription: waitForTranscription) {
            semaphore.signal()
        }
        semaphore.wait()
    }

    func startAutoCleanupTimer() {
        let config = _cachedConfig
        let days = config.autoCleanAudioDays
        guard days > 0 else { return }
        let dir = config.resolvedOutputDirectory

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let deleted = AudioCleanup.cleanOldAudio(directory: dir, olderThanDays: days)
            if deleted > 0 {
                self.log("Auto-cleanup on startup: removed audio from \(deleted) session(s)")
            }
        }

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        let oneDayInNanoseconds = UInt64(86400) * NSEC_PER_SEC
        timer.schedule(deadline: .now() + .seconds(86400), repeating: .nanoseconds(Int(oneDayInNanoseconds)))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let snapshot = self._cachedConfig
            let currentDays = snapshot.autoCleanAudioDays
            let currentDir = snapshot.resolvedOutputDirectory
            guard currentDays > 0 else { return }
            let deleted = AudioCleanup.cleanOldAudio(directory: currentDir, olderThanDays: currentDays)
            if deleted > 0 {
                self.log("Daily auto-cleanup: removed audio from \(deleted) session(s)")
            }
        }
        timer.resume()

        queue.async { [weak self] in
            self?.cleanupTimer = timer
        }
    }

    func startMergeRecoveryThenCleanup() {
        let dir = _cachedConfig.resolvedOutputDirectory
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            let recovered = await MergeRecovery.recoverCorruptMerges(directory: dir)
            if recovered > 0 {
                self.log("Startup merge recovery: recovered \(recovered) session(s)")
            }
            let deletedModels = ModelMaintenance.deleteOrphanedSummaryModels()
            if !deletedModels.isEmpty {
                self.log("Startup housekeeping: deleted \(deletedModels.count) retired summary model(s)")
            }
            self.startAutoCleanupTimer()
        }
    }

    func wirePipelineCallbacks(_ pipeline: PostRecordingPipelining?) {
        pipeline?.onStatusChange = { [weak self] in
            guard let self else { return }
            self.queue.async { self.notifyStateChange() }
            let mergedPath = pipeline?.cachedStatus.currentMergedPath
            NotificationCenter.default.post(
                name: Self.pipelineDidChangeStatusNotification, object: nil,
                userInfo: mergedPath.map { ["currentMergedPath": $0] }
            )
        }
        pipeline?.onWorkComplete = {
            NotificationCenter.default.post(
                name: Self.pipelineDidCompleteWorkNotification, object: nil
            )
        }
        pipeline?.onError = { [weak self] title, body in
            self?.onError?(title, body)
        }
        pipeline?.onSessionPipelineComplete = { [weak self] mergedPath in
            guard let self else { return }
            let days = self._cachedConfig.autoCleanAudioDays
            guard days == -1 else { return }
            let deleted = AudioCleanup.cleanImmediately(mergedPath: mergedPath)
            if deleted {
                self.log("Immediate audio cleanup: deleted audio for \(URL(fileURLWithPath: mergedPath).lastPathComponent)")
                NotificationCenter.default.post(name: Self.pipelineDidCompleteWorkNotification, object: nil)
            }
        }
        pipeline?.onTranscriptionSucceeded = { [weak self] mergedPath in
            guard let self else { return }
            guard !self._cachedConfig.keepWAVFiles else { return }
            Task {
                let deleted = await AudioCleanup.deleteWAVs(mergedPath: mergedPath)
                if deleted > 0 {
                    self.log("Dropped \(deleted) source WAV file(s) after successful transcription")
                }
            }
        }
        pipeline?.isCallActive = { [weak self] in
            guard let self else { return false }
            let s = self._state
            return s == .recording || s == .stopping || self._isMicActive
        }
    }
}

extension App {
    func startBrowserBridge() {
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return }
        let host = Bundle.main.bundlePath + "/Contents/MacOS/" + BrowserBridge.helperName
        do {
            try BrowserBridge.installHostManifests(hostPath: host)
        } catch {
            Log.info("Browser bridge manifest not written: \(error)", tag: "CallIdentity")
        }
        let bridge = browserBridge
        browserBridge.onConnectionChange = { [weak self] _ in
            for name in bridge.connectedExtensions.keys {
                if let browser = BrowserExtensionOffer.Browser(rawValue: name) { BrowserExtensionOffer.markSeen(browser) }
            }
            DispatchQueue.main.async { NotificationCenter.default.post(name: BrowserExtensionOffer.changed, object: nil) }
            self?.queue.async {
                guard let self else { return }
                self._extensionCallHint?.since = Date()
                self.notifyStateChange()
            }
        }
        browserBridge.start()
    }
}
