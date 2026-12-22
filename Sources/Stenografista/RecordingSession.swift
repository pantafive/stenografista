import Foundation

public final class RecordingSession: AudioCaptureDelegate {
    private var micWriter: WAVWriter?
    private var systemWriter: WAVWriter?
    private let config: Config
    private let startTime: Date
    private let sessionStartTime: CFAbsoluteTime
    private let queue = DispatchQueue(label: "com.pantafive.stenografista.session")
    private var stopped = false

    public var onCaptureSilent: ((String) -> Void)?
    private var micHeardAudio = false
    private var systemHeardAudio = false
    private var silentCaptureAlerted = false
    private var micRateMismatchLogged = false

    public var onFarEndSilence: ((Bool) -> Void)?
    private var farEndWatch = FarEndSilenceWatch()

    public var onProblemsChange: ((Set<AppErrorKind>) -> Void)?
    public var expectsCallAudio: () -> Bool = { true }
    private var watch: RecordingWatch
    private let watchTimer: DispatchSourceTimer
    private var problems: Set<AppErrorKind> = []

    private let soundLock = NSLock()
    private var _systemSoundHeardAt: Date?
    public var systemSoundHeardAt: Date? { soundLock.withLock { _systemSoundHeardAt } }

    private struct TrackState {
        var framesWritten: Int64 = 0
        var bytesPerFrame: Int = 0
        var sampleRate: Int = 0
    }
    private var micTrack = TrackState()
    private var systemTrack = TrackState()

    public let micPath: String
    public let systemPath: String

    public init(config: Config, problemPatience: TimeInterval = 15) throws {
        self.config = config
        self.startTime = Date()
        self.sessionStartTime = CFAbsoluteTimeGetCurrent()

        let outputDir = config.resolvedOutputDirectory
        try FileManager.default.createDirectory(atPath: outputDir, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let timestamp = formatter.string(from: startTime)

        let outputDirURL = URL(fileURLWithPath: outputDir)
        self.micPath = outputDirURL.appendingPathComponent("\(timestamp)_mic.wav").path
        self.systemPath = outputDirURL.appendingPathComponent("\(timestamp)_system.wav").path

        watch = RecordingWatch(startedAt: ProcessInfo.processInfo.systemUptime, patience: problemPatience)
        watchTimer = DispatchSource.makeTimerSource(queue: queue)
        watchTimer.schedule(deadline: .now() + problemPatience / 5, repeating: problemPatience / 5)
        watchTimer.setEventHandler { [weak self] in self?.checkForProblems() }
        watchTimer.resume()

        log("Session started: \(micPath)")
    }

    // MARK: - AudioCaptureDelegate

    public func audioCaptureDidReceiveSamples(_ samples: Data, source: AudioSourceType, info: AudioSampleInfo) {
        let now = CFAbsoluteTimeGetCurrent()
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            do {
                try self.writeSamples(samples, source: source, info: info, now: now)
                self.watch.saved(source, at: ProcessInfo.processInfo.systemUptime)
            } catch {
                self.watch.failedToSave(source)
                Log.throttled("Write error (\(source)): \(error)", tag: "Session", key: "write-error-\(source)")
            }
        }
    }

    private func writeSamples(_ samples: Data, source: AudioSourceType, info: AudioSampleInfo, now: CFAbsoluteTime) throws {
        switch source {
        case .microphone:
            if micWriter == nil {
                let writer = WAVWriter()
                try writer.start(
                    at: micPath, sampleRate: info.sampleRate,
                    channels: info.channels, bitsPerSample: config.bitsPerSample
                )
                micWriter = writer
                micTrack.bytesPerFrame = info.channels * (config.bitsPerSample / 8)
                micTrack.sampleRate = info.sampleRate
                log("Mic writer started: \(info.sampleRate)Hz, \(info.channels)ch")
            }
            if info.sampleRate != micTrack.sampleRate, !micRateMismatchLogged {
                micRateMismatchLogged = true
                log("Mic buffer at \(info.sampleRate)Hz into a \(micTrack.sampleRate)Hz track — audio will be off-speed")
            }
            // micWriter was just assigned above; always non-nil here
            // swiftlint:disable:next force_unwrapping
            try insertSilenceIfNeeded(now: now, writer: micWriter!, track: &micTrack, label: "Mic")
            try micWriter?.write(samples)
            micTrack.framesWritten += Int64(samples.count / micTrack.bytesPerFrame)
            if !micHeardAudio, Self.carriesSound(samples) { micHeardAudio = true }

        case .system:
            if systemWriter == nil {
                let writer = WAVWriter()
                try writer.start(
                    at: systemPath, sampleRate: info.sampleRate,
                    channels: info.channels, bitsPerSample: config.bitsPerSample
                )
                systemWriter = writer
                systemTrack.bytesPerFrame = info.channels * (config.bitsPerSample / 8)
                systemTrack.sampleRate = info.sampleRate
                log("System writer started: \(info.sampleRate)Hz, \(info.channels)ch")
            }
            // systemWriter was just assigned above; always non-nil here
            // swiftlint:disable:next force_unwrapping
            try insertSilenceIfNeeded(now: now, writer: systemWriter!, track: &systemTrack, label: "System")
            try systemWriter?.write(samples)
            systemTrack.framesWritten += Int64(samples.count / systemTrack.bytesPerFrame)
            if Self.carriesSound(samples) {
                systemHeardAudio = true
                soundLock.withLock { _systemSoundHeardAt = Date() }
            }
        }

        checkForSilentCapture(now: now)
        watchFarEnd(samples, source: source, now: now)
    }

    /// Must be called on the session queue.
    private func watchFarEnd(_ samples: Data, source: AudioSourceType, now: CFAbsoluteTime) {
        guard let onFarEndSilence, config.bitsPerSample == 16 else { return }
        let peak = FarEndSilenceWatch.peak(ofInt16: samples)
        let transition = farEndWatch.observe(
            source, peak: peak, elapsed: now - sessionStartTime, callAudioMissing: problems.contains(.callAudioMissing)
        )
        switch transition {
        case .warn:
            log("System track digital zero for \(Int(FarEndSilenceWatch.systemSilence))s while the mic carries speech")
            onFarEndSilence(true)
        case .resolve:
            log("System track carries audio again")
            onFarEndSilence(false)
        case nil:
            break
        }
    }

    private func checkForProblems() {
        let found = watch.problems(at: ProcessInfo.processInfo.systemUptime, expectsCallAudio: expectsCallAudio())
        guard found != problems else { return }
        problems = found
        onProblemsChange?(found)
    }

    private static func carriesSound(_ samples: Data) -> Bool {
        samples.contains { $0 != 0 }
    }

    private func checkForSilentCapture(now: CFAbsoluteTime) {
        guard SilentCaptureAlarm.shouldAlert(
            elapsed: now - sessionStartTime,
            micHeard: micHeardAudio, systemHeard: systemHeardAudio,
            alreadyAlerted: silentCaptureAlerted
        ) else { return }
        silentCaptureAlerted = true
        log("Both tracks silent for \(Int(SilentCaptureAlarm.graceSeconds))s — capture is not receiving audio")
        onCaptureSilent?(SilentCaptureAlarm.message)
    }

    public func audioCaptureDidFail(error: Error) {
        log("Audio capture error: \(error.localizedDescription)")
    }

    // MARK: - Track Synchronization

    private func insertSilenceIfNeeded(now: CFAbsoluteTime, writer: WAVWriter, track: inout TrackState, label: String) throws {
        let elapsed = now - sessionStartTime
        let expectedFrames = Int64(elapsed * Double(track.sampleRate))
        let gap = expectedFrames - track.framesWritten
        let thresholdFrames = Int64(track.sampleRate / 10)

        guard gap > thresholdFrames else { return }

        try writeSilence(frames: gap, to: writer, track: &track)
        let durationMs = Double(gap) / Double(track.sampleRate) * 1000.0
        log("\(label) silence inserted: \(gap) frames (\(String(format: "%.0f", durationMs))ms)")
    }

    private func writeSilence(frames: Int64, to writer: WAVWriter, track: inout TrackState) throws {
        let maxChunkFrames = 48000
        var remaining = frames
        while remaining > 0 {
            let chunk = min(Int(remaining), maxChunkFrames)
            try writer.write(Data(count: chunk * track.bytesPerFrame))
            track.framesWritten += Int64(chunk)
            remaining -= Int64(chunk)
        }
    }

    // MARK: - Stop

    public func stop(completion: (() -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self else {
                completion?()
                return
            }
            guard !self.stopped else {
                completion?()
                return
            }
            self.stopped = true
            self.watchTimer.cancel()

            if let w = self.micWriter {
                do { try w.stop() } catch { self.log("Error stopping mic writer: \(error)") }
            }
            if let w = self.systemWriter {
                do { try w.stop() } catch { self.log("Error stopping system writer: \(error)") }
            }

            let duration = Date().timeIntervalSince(self.startTime)
            let micSize = self.micWriter?.bytesWritten ?? 0
            let sysSize = self.systemWriter?.bytesWritten ?? 0

            self.log("Session stopped")
            self.log("  Duration: \(String(format: "%.1f", duration))s")
            self.log("  Mic:    \(self.formatBytes(micSize)) -> \(self.micPath)")
            self.log("  System: \(self.formatBytes(sysSize)) -> \(self.systemPath)")
            completion?()
        }
    }

    public func stopSync() {
        let semaphore = DispatchSemaphore(value: 0)
        stop { semaphore.signal() }
        semaphore.wait()
    }

    public func merge(completion: @escaping (String?) -> Void) {
        let micPath = self.micPath
        let systemPath = self.systemPath
        let keepWAVFiles = self.config.keepWAVFiles
        let transcriptionEnabled = self.config.transcriptionEnabled
        Task.detached(priority: .userInitiated) { [self] in
            let result = await self.mergeToM4A(
                micPath: micPath, systemPath: systemPath,
                keepWAVFiles: keepWAVFiles, transcriptionEnabled: transcriptionEnabled
            )
            completion(result)
        }
    }

    public func stopAndMerge() {
        stopSync()
        let micPath = self.micPath
        let systemPath = self.systemPath
        let keepWAVFiles = self.config.keepWAVFiles
        let transcriptionEnabled = self.config.transcriptionEnabled
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            _ = await self.mergeToM4A(
                micPath: micPath, systemPath: systemPath,
                keepWAVFiles: keepWAVFiles, transcriptionEnabled: transcriptionEnabled
            )
            semaphore.signal()
        }
        semaphore.wait()
    }

    // MARK: - Merge

    private func mergeToM4A(
        micPath: String, systemPath: String,
        keepWAVFiles: Bool, transcriptionEnabled: Bool
    ) async -> String? {
        let mergedPath = PathUtils.mergedPath(fromMicPath: micPath)

        log("Merging to \(mergedPath)...")

        let merger = AudioMerger()
        do {
            try await merger.merge(micPath: micPath, systemPath: systemPath, outputPath: mergedPath)

            let fm = FileManager.default
            if let attrs = try? fm.attributesOfItem(atPath: mergedPath),
               let fileSize = attrs[.size] as? Int64 {
                log("  Merged: \(formatBytes(fileSize)) -> \(mergedPath)")
            } else {
                log("  Merged: \(mergedPath)")
            }

            let isValid = await AudioMerger.validateM4A(mergedPath)
            if !isValid {
                log("  M4A validation failed, retrying merge...")
                deleteIfExists(mergedPath)
                try await merger.merge(micPath: micPath, systemPath: systemPath, outputPath: mergedPath)
                let retryValid = await AudioMerger.validateM4A(mergedPath)
                if !retryValid {
                    log("  M4A validation failed after retry, keeping WAVs for recovery")
                    return nil
                }
                log("  M4A validated successfully after retry")
            }

            if !keepWAVFiles, !transcriptionEnabled {
                deleteIfExists(micPath)
                deleteIfExists(systemPath)
                log("  Deleted original WAV files (transcription disabled)")
            }

            return mergedPath
        } catch {
            log("Merge failed: \(error)")
            log("  Original WAV files preserved as safety net")
            return nil
        }
    }

    private func deleteIfExists(_ path: String) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return }
        do {
            try fm.removeItem(atPath: path)
        } catch {
            log("Failed to delete \(path): \(error)")
        }
    }

    private func log(_ message: String) { Log.info(message, tag: "Session") }

    // MARK: - Private

    private func formatBytes(_ bytes: Int64) -> String {
        if bytes < 1024 {
            return "\(bytes) B"
        }
        if bytes < 1024 * 1024 {
            return String(format: "%.1f KB", Double(bytes) / 1024.0)
        }
        return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
    }
}

public enum SilentCaptureAlarm {
    public static let graceSeconds: TimeInterval = 60

    public static let message = "No audio is reaching the recording — both the microphone and system "
        + "audio are silent. Check Microphone and Audio Capture permissions in System Settings > "
        + "Privacy & Security, then restart Stenografista."

    public static func shouldAlert(
        elapsed: TimeInterval, micHeard: Bool, systemHeard: Bool, alreadyAlerted: Bool
    ) -> Bool {
        !alreadyAlerted && elapsed >= graceSeconds && !micHeard && !systemHeard
    }
}
