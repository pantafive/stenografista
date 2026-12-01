import Foundation

// MARK: - System audio tone test

extension App {
    public var canTestSystemAudio: Bool {
        _state == .idle && !_isMicActive && !_systemAudioTestRunning
    }

    public func testSystemAudio(automatic: Bool = false, completion: @escaping (SystemAudioTestRecord?) -> Void) {
        queue.async { [weak self] in
            guard let self, self.canTestSystemAudio else {
                completion(nil)
                return
            }
            self._systemAudioTestRunning = true
            let config = self._config
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let verdict = SystemAudioTester(config: config).run {
                    guard let self else { return false }
                    let s = self._state
                    return s == .idle && !self._isMicActive
                }
                guard let self else { return }
                self.queue.async {
                    self._systemAudioTestRunning = false
                    guard let verdict else {
                        self.log("System audio test skipped: a call started")
                        completion(nil)
                        return
                    }
                    let record = SystemAudioTestRecord(verdict: verdict)
                    if SystemAudioTest.keeps(verdict, automatic: automatic) {
                        ConfigStore.saveSystemAudioTest(record)
                    } else {
                        self.log("Automatic system audio test: \(verdict.rawValue), not stored (permission prompt may be open)")
                    }
                    completion(record)
                }
            }
        }
    }

    public func runFirstSystemAudioTestIfNeeded(after delay: TimeInterval = 5) {
        guard ConfigStore.loadSystemAudioTest() == nil, !ConfigStore.systemAudioAutoTestAttempted() else { return }
        ConfigStore.markSystemAudioAutoTestAttempted()
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.log("First run: testing system audio capture")
            self?.testSystemAudio(automatic: true) { record in
                if let record { Log.info("First-run system audio test: \(record.verdict.rawValue)", tag: "App") }
            }
        }
    }
}
