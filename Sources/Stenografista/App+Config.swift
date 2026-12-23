import Foundation

// MARK: - Configuration & Runtime Settings

extension App {
    public func setPreventSleepWhileProcessing(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self._config.preventSleepWhileProcessing = enabled
            self._cachedConfig = self._config
            ConfigStore.save(self._config)
            self.notifyStateChange()
        }
    }

    public func setOutputDirectory(_ path: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self._config.outputDirectory = path
            self._cachedConfig = self._config
            ConfigStore.save(self._config)
            let resolved = self._config.resolvedOutputDirectory
            try? FileManager.default.createDirectory(atPath: resolved, withIntermediateDirectories: true)
            self.pipeline?.restartDirectoryWatcher(config: self._config)
            self.notifyStateChange()
        }
    }

    public func setSTTModel(_ model: STTModel) {
        queue.async { [weak self] in
            guard let self else { return }
            self._config.sttModel = model
            self._cachedConfig = self._config
            ConfigStore.save(self._config)
            self.ensurePipeline()
            self.pipeline?.rebuildTranscriber(config: self._config)
            self.notifyStateChange()
        }
    }

    public func setSTTLanguage(_ language: String?) {
        queue.async { [weak self] in
            guard let self else { return }
            self._config.sttLanguage = language
            self._cachedConfig = self._config
            ConfigStore.save(self._config)
            self.ensurePipeline()
            self.pipeline?.rebuildTranscriber(config: self._config)
            self.notifyStateChange()
        }
    }

    public func setPreciseWordTiming(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self._config.preciseWordTiming = enabled
            self._cachedConfig = self._config
            ConfigStore.save(self._config)
            self.ensurePipeline()
            self.pipeline?.rebuildTranscriber(config: self._config)
            self.notifyStateChange()
        }
    }

    public func setSummaryEnabled(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self._config.summaryEnabled = enabled
            self._cachedConfig = self._config
            ConfigStore.save(self._config)
            self.ensurePipeline()
            self.pipeline?.rebuildSummarizer(config: self._config)
            self.notifyStateChange()
        }
    }

    public func setSummaryPrompt(_ preset: SummaryPrompt) {
        queue.async { [weak self] in
            guard let self else { return }
            self._config.summaryPrompt = preset
            self._cachedConfig = self._config
            ConfigStore.save(self._config)
            self.pipeline?.setSummaryPrompt(preset)
            self.notifyStateChange()
        }
    }

    public func setSummaryModel(_ modelID: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self._config.summaryModel = modelID
            self._cachedConfig = self._config
            ConfigStore.save(self._config)
            self.ensurePipeline()
            self.pipeline?.rebuildSummarizer(config: self._config)
            self.notifyStateChange()
        }
    }

    public func setSummaryLanguage(_ language: String?) {
        queue.async { [weak self] in
            guard let self else { return }
            self._config.summaryLanguage = language
            self._cachedConfig = self._config
            ConfigStore.save(self._config)
            self.pipeline?.setSummaryLanguage(language)
            self.notifyStateChange()
        }
    }

    func setHostName(_ name: String?, whenSaved: @escaping () -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self._config.hostName = name
            self._cachedConfig = self._config
            ConfigStore.save(self._config)
            self.pipeline?.setHostName(name)
            self.notifyStateChange()
            DispatchQueue.main.async(execute: whenSaved)
        }
    }

    public func setAutoCleanAudioDays(_ days: Int) {
        queue.async { [weak self] in
            guard let self else { return }
            self._config.autoCleanAudioDays = days
            self._cachedConfig = self._config
            ConfigStore.save(self._config)
            self.notifyStateChange()
        }
    }

    public func setKeepWAVFiles(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self._config.keepWAVFiles = enabled
            self._cachedConfig = self._config
            ConfigStore.save(self._config)
            self.notifyStateChange()
        }
    }

    public func setSaveDebugFiles(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self._config.saveDebugFiles = enabled
            self._cachedConfig = self._config
            ConfigStore.save(self._config)
            self.pipeline?.setSaveDebugFiles(enabled)
            self.notifyStateChange()
        }
    }

    public func setSummaryCustomPrompt(_ prompt: String?) {
        queue.async { [weak self] in
            guard let self else { return }
            self._config.summaryCustomPrompt = prompt
            self._cachedConfig = self._config
            ConfigStore.save(self._config)
            self.pipeline?.setSummaryCustomPrompt(prompt)
        }
    }

    // MARK: - App Blacklist

    public func addToBlacklist(bundleID: String, name: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.blacklist.add(bundleID: bundleID, name: name)
            self.notifyStateChange()
        }
    }

    public func removeFromBlacklist(bundleID: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.blacklist.remove(bundleID: bundleID)
            self.notifyStateChange()
        }
    }

    public func blacklistAndDiscard(bundleID: String, name: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.blacklist.add(bundleID: bundleID, name: name)
            guard self._state == .pendingConsent
                    || self._state == .recording
                    || self._state == .stopping else { return }
            self.noteDecision(AutoRecordDecision.excludedAndDiscarded(name))
            self.handle(.blacklistAndDiscard)
        }
    }

    // MARK: - Pipeline Delegation

    public func triggerPipelineScan() {
        queue.async { [weak self] in
            self?.pipeline?.triggerScan()
        }
    }

    public func queueRebuild(mergedPath: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.ensurePipeline()
            self.pipeline?.queueRebuild(mergedPath: mergedPath)
        }
    }

    public func resummarizeRecording(mergedPath: String, srtPath: String, settings: RecordingMetadata.SummarySettings) {
        queue.async { [weak self] in
            guard let self else { return }
            self.ensurePipeline()
            self.pipeline?.resummarize(mergedPath: mergedPath, srtPath: srtPath, settings: settings, globalConfig: self._config)
        }
    }

    public func retranscribeRecording(mergedPath: String, settings: RecordingMetadata.STTSettings) {
        queue.async { [weak self] in
            guard let self else { return }
            self.ensurePipeline()
            self.pipeline?.retranscribe(mergedPath: mergedPath, settings: settings, globalConfig: self._config)
        }
    }

    public func cancelProcessing(mergedPath: String) {
        queue.async { [weak self] in
            self?.pipeline?.cancelProcessing(mergedPath: mergedPath)
        }
    }

    public func processRecording(mergedPath: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.ensurePipeline()
            self.pipeline?.processRecording(mergedPath: mergedPath)
        }
    }

    public func rebuildRecording() {
        triggerPipelineScan()
    }

    // MARK: - Pipeline Lifecycle

    func ensurePipeline() {
        guard pipeline == nil,
              _config.transcriptionEnabled || _config.summaryEnabled else { return }
        let p = PostRecordingPipeline.make(config: _config, errorReporter: errorReporter)
        wirePipelineCallbacks(p)
        self.pipeline = p
        p.start(config: _config)
    }
}
