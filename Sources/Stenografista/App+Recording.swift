import Foundation

// MARK: - Recording Lifecycle & MicMonitorDelegate

extension App {
    public func stopRecording() {
        queue.async { [weak self] in
            guard let self else { return }
            if self._state == .pendingConsent {
                self.log("Manual cancel of pending consent")
                self.handle(.manualStop)
                return
            }
            guard self._state == .recording || self._state == .stopping else { return }
            self.log("Manual stop recording")
            self.handle(.manualStop)
        }
    }

    public func manualStartRecording() {
        queue.async { [weak self] in
            guard let self else { return }
            switch self._state {
            case .idle:
                guard self._isMonitoring else { return }
                self.log("Manual start recording from idle")
                self.handle(.manualStart)
            case .pendingConsent:
                self.log("Manual start recording from pendingConsent")
                self.handle(.manualStart)
            default:
                return
            }
        }
    }

    public func discardRecording() {
        queue.async { [weak self] in
            guard let self, self._state == .recording || self._state == .stopping else { return }
            self.handle(.discardRecording)
        }
    }

    /// Internal discard — must be called on the internal queue.
    func discardRecordingInternal() {
        gracePeriodWorkItem?.cancel()
        gracePeriodWorkItem = nil
        confirmationTimeoutWorkItem?.cancel()
        confirmationTimeoutWorkItem = nil
        log("Discarding recording")

        micMonitor.stopDeactivationPolling()
        micRecorder?.stop()
        errorReporter.resolve(.farEndSilent)

        let captureToStop = audioCapture
        let sessionToStop = session
        let micPath = currentMicPath
        let systemPath = currentSystemPath

        session = nil
        audioCapture = nil
        micRecorder = nil
        currentMicPath = nil
        currentSystemPath = nil
        log("Recording discarded")

        if let capture = captureToStop {
            Task { [weak self] in
                do { try await capture.stop() } catch {
                    self?.log("Error stopping audio capture: \(error.localizedDescription)")
                }
            }
        }

        if let micPath { callTimelineStore.discardRecording(mergedPath: PathUtils.mergedPath(fromMicPath: micPath)) }
        sessionToStop?.stop {
            let fm = FileManager.default
            for path in [micPath, systemPath].compactMap({ $0 }) where fm.fileExists(atPath: path) {
                do {
                    try fm.removeItem(atPath: path)
                    Log.info("Deleted \(path)", tag: "App")
                } catch {
                    Log.info("Failed to delete \(path): \(error)", tag: "App")
                }
            }
        }
    }

    // MARK: - MicMonitorDelegate

    public func micMonitorDidDetectActivation() {
        queue.async { [weak self] in
            guard let self else { return }
            self.log("Mic activated (state: \(self._state))")
            self._isHoldingAfterMicRelease = false

            if self._state == .stopping {
                let externalApps = CallApps.holding(self.externalAppsUsingMic(), families: self.callFamilies)
                if externalApps.isEmpty {
                    self.log("Ignoring mic activation during grace period — no call app using mic")
                    self.noteDecision(AutoRecordDecision.graceActivityIgnored)
                    self.notifyStateChange()
                    return
                }
                self.log("External app re-activated mic during grace period: \(externalApps.map(\.name).joined(separator: ", "))")
                self.noteDecision(AutoRecordDecision.graceCancelled)
            }

            self.handle(.micActivated)
        }
    }

    public func micMonitorDidPoll(callApps: Set<String>) {
        queue.async { [weak self] in
            self?.audioCapture?.followCallApps(callApps)
        }
    }

    public func micMonitorDidHoldRecording(playingApps: [String]) {
        queue.async { [weak self] in
            guard let self, self._state == .recording || self._state == .stopping else { return }
            self.noteDecision(AutoRecordDecision.held(playingApps))
            self._isHoldingAfterMicRelease = true
            self.notifyStateChange()
        }
    }

    public func micMonitorDidDetectDeactivation() {
        queue.async { [weak self] in
            guard let self else { return }
            self.log("Mic deactivated (state: \(self._state))")
            self.handle(.micDeactivated)
        }
    }

    // MARK: - Internal Recording Methods

    func startRecording(autoStop: Bool = true) {
        _lastDecision = nil
        do {
            var result = try factory.makeSession(config: _config)
            result.session.onCaptureSilent = { [weak self] message in
                guard let self else { return }
                self.log("Silent capture alarm: \(message)")
                self.errorReporter.report(.missingPermissions, message: message)
                ConfigStore.saveSystemAudioTest(SystemAudioTestRecord(verdict: .cleared))
                self.onError?("Recording Is Silent", message)
            }
            if pendingTriggeringApp != nil || autoStop {
                result.session.onFarEndSilence = { [weak self] silent in
                    guard let self else { return }
                    if silent {
                        self.errorReporter.report(.farEndSilent, message: FarEndSilenceWatch.message, hint: nil)
                    } else {
                        self.errorReporter.resolve(.farEndSilent)
                    }
                }
            }
            self.session = result.session
            self.currentMicPath = result.micPath
            self.currentSystemPath = result.systemPath

            let mergedPath = PathUtils.mergedPath(fromMicPath: result.micPath)
            let metaPath = PathUtils.metaPath(for: mergedPath)
            let triggeringApp = pendingTriggeringApp
            pendingTriggeringApp = nil
            _recordingAppName = triggeringApp?.name
            _isHoldingAfterMicRelease = false
            let sourceApp = triggeringApp.map {
                RecordingMetadata.SourceApp(bundleID: $0.bundleID, name: $0.name)
            }
            var metadata = RecordingMetadata(sourceApp: sourceApp)
            metadata.autoSummary = _config.summaryEnabled
            if _config.transcriptionEnabled {
                metadata.stt = RecordingMetadata.STTSettings(
                    model: _config.sttModel.rawValue,
                    language: _config.sttLanguage
                )
            }
            if _config.summaryEnabled {
                metadata.summary = RecordingMetadata.SummarySettings(
                    model: _config.summaryModel,
                    language: _config.summaryLanguage,
                    customPrompt: _config.summaryPrompt == .custom ? _config.summaryCustomPrompt : nil
                )
            }
            try? RecordingMetadataStore.save(metadata, to: metaPath)

            callFamilies = autoStop
                ? CallApps.families(
                    triggering: triggeringApp, holders: externalAppsUsingMic(), excluding: blacklist.blacklistedBundleIDs
                )
                : []

            if !audioCaptureDisabled {
                var capture = factory.makeAudioCapture(config: _config)
                capture.delegate = result.session
                capture.excludedBundleIDs = blacklist.blacklistedBundleIDs
                capture.callAppFamilies = callFamilies
                self.audioCapture = capture

                Task { [weak self] in
                    do {
                        try await capture.start()
                    } catch {
                        guard let self else { return }
                        self.log("Failed to start audio capture (will not retry): \(error.localizedDescription)")
                        self.onError?("Audio Capture Failed", error.localizedDescription)
                        self.queue.async { [weak self] in
                            self?.handle(.captureStartFailed)
                        }
                    }
                }
            } else {
                log("System audio capture disabled after previous failure — recording mic only")
            }

            let micRec = factory.makeMicRecorder(config: _config)
            micRec.delegate = result.session
            micRec.onRestart = { restart in
                RecordingMetadataStore.appendMicRestart(restart, at: metaPath)
            }
            self.micRecorder = micRec
            do {
                try micRec.start()
            } catch {
                log("Failed to start mic recorder: \(error.localizedDescription)")
            }

            if autoStop {
                let session = result.session
                micMonitor.startDeactivationPolling(callFamilies: callFamilies) { session.systemSoundHeardAt }
                log("Recording started, stops when \(callFamilies.isEmpty ? "every app" : callFamilies.joined(separator: ", ")) releases the mic")
            } else {
                log("Recording started (manual, no mic user — stops only on user action)")
            }
        } catch {
            log("Failed to start recording session: \(error.localizedDescription)")
            onError?("Recording Failed", error.localizedDescription)
            handle(.recordingStartFailed)
        }
    }

    func stopRecordingAsync() {
        micMonitor.stopDeactivationPolling()
        micRecorder?.stop()
        errorReporter.resolve(.farEndSilent)

        let captureToStop = audioCapture
        let sessionToStop = session
        let micPath = currentMicPath

        session = nil
        audioCapture = nil
        micRecorder = nil
        currentMicPath = nil
        currentSystemPath = nil
        log("Recording stopped")

        if let capture = captureToStop {
            Task { [weak self] in
                do { try await capture.stop() } catch {
                    self?.log("Error stopping audio capture: \(error.localizedDescription)")
                }
            }
        }

        if let session = sessionToStop {
            _recordingsBeingSaved += 1
            session.stop {
                session.merge { [weak self] mergedPath in
                    guard let self else { return }
                    self.queue.async {
                        self._recordingsBeingSaved -= 1
                        guard let micPath, mergedPath != nil else { return }
                        self.pipeline?.transcribe(mergedPath: Transcriber.mergedPath(fromMicPath: micPath))
                    }
                }
            }
        }
    }
}
