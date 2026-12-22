import AppKit
import AudioToolbox
import CoreAudio
import Foundation

@available(macOS 14.2, *)
public final class CoreAudioTapCapture: AudioCapture, @unchecked Sendable {
    public weak var delegate: AudioCaptureDelegate?

    private let config: Config
    private let hardware: TapHardware
    private let controlQueue = DispatchQueue(label: "com.pantafive.stenografista.core-audio-control")
    private let outputQueue = DispatchQueue(label: "com.pantafive.stenografista.core-audio-tap")

    private var checkTimer: DispatchSourceTimer?

    private struct ScopedTap {
        let tap: AudioTap
        let scope: TapScope
    }
    private var main: AudioTap?
    private var spare: ScopedTap?
    private var watch = CaptureWatch(startedAt: 0)
    private var lastNonZeroTime: Date?

    private var peakSampleValue: Float32 = 0.0
    private var bufferCount: Int = 0
    private var silentBufferCount: Int = 0
    private let peakLogInterval: Int = 100

    public var excludedBundleIDs: Set<String> = []

    private struct ScopeState {
        var families: [String] = []
        var current: TapScope = .global
        var appliedAt = Date()
        var fellBack = false
        var rewriteRefusedLogged = false
    }
    private let scopeLock = NSLock()
    private var scopeState = ScopeState()

    public var callAppFamilies: [String] {
        get { scopeLock.withLock { scopeState.families } }
        set { scopeLock.withLock { scopeState.families = newValue } }
    }

    public convenience init(config: Config) {
        self.init(config: config, hardware: .system)
    }

    init(config: Config, hardware: TapHardware) {
        self.config = config
        self.hardware = hardware
    }

    public static func requestPermission() {
        let tapDesc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateProcessTap(tapDesc, &tapID)
        if status == noErr {
            AudioHardwareDestroyProcessTap(tapID)
            Log.info("Audio Capture permission pre-flight: tap created and destroyed", tag: "CoreAudioTap")
        } else {
            Log.info("Audio Capture permission pre-flight: tap creation returned \(status)", tag: "CoreAudioTap")
        }
    }

    // swiftlint:disable:next async_without_await - required by AudioCapture protocol
    public func start() async throws {
        try controlQueue.sync {
            try openMain()
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
            timer.schedule(deadline: .now() + hardware.checkInterval, repeating: hardware.checkInterval)
            timer.setEventHandler { [weak self] in self?.check() }
            timer.resume()
            checkTimer = timer
        }
    }

    // swiftlint:disable:next async_without_await unneeded_throws_rethrows - required by AudioCapture protocol
    public func stop() async throws {
        controlQueue.sync {
            checkTimer?.cancel()
            checkTimer = nil
            closeSpare()
            let tap = outputQueue.sync {
                defer { main = nil }
                return main
            }
            tap?.close()
            log("Core Audio Tap capture stopped")
        }
    }

    // MARK: - Taps (on controlQueue)

    private func openMain() throws {
        let scope = freshScope()
        logScope(scope)
        let tap = try open(scope)
        let previous = outputQueue.sync {
            defer {
                main = tap
                watch = CaptureWatch(startedAt: hardware.now())
                applied(scope)
            }
            return main
        }
        previous?.close()
        log("Core Audio Tap capture started")
    }

    private func open(_ scope: TapScope) throws -> AudioTap {
        let tap = hardware.makeTap()
        try tap.open(
            scope, excluding: audioObjectIDsForBundleIDs(excludedBundleIDs),
            deliver: { [weak self, weak tap] buffer in
                guard let self else { return }
                let now = self.hardware.now()
                self.outputQueue.async {
                    guard let tap else { return }
                    self.process(buffer, from: tap, at: now)
                }
            },
            died: { [weak self, weak tap] in
                guard let self else { return }
                self.outputQueue.async {
                    guard let tap, tap === self.main else { return }
                    self.delegate?.audioCaptureDidFail(error: CoreAudioTapError.deviceDied)
                }
            }
        )
        return tap
    }

    func check() {
        controlQueue.sync { compareWithSpareIfQuiet() }
    }

    private func compareWithSpareIfQuiet() {
        let (isDue, hadSpare) = outputQueue.sync {
            (main != nil && watch.needsSpare(at: hardware.now(), hasSpare: spare != nil), spare != nil)
        }
        guard isDue else { return }
        guard expectsAudio else {
            closeSpare()
            outputQueue.sync { watch.expectedNoAudio(at: hardware.now()) }
            return
        }
        if !hadSpare { log("Call audio is silent while the call app plays, comparing with a second tap") }
        openSpare()
    }

    private func openSpare() {
        outputQueue.sync { watch.triedSpare(at: hardware.now()) }
        let scope = freshScope()
        do {
            let tap = try open(scope)
            let previous = outputQueue.sync {
                defer { spare = ScopedTap(tap: tap, scope: scope) }
                return spare
            }
            previous?.tap.close()
        } catch {
            log("Second tap failed: \(error.localizedDescription)")
        }
    }

    private func closeSpare() {
        let closed = outputQueue.sync {
            defer { spare = nil }
            return spare
        }
        closed?.tap.close()
    }

    // MARK: - Buffer Processing (on outputQueue)

    private func process(_ buffer: TapBuffer, from tap: AudioTap, at now: TimeInterval) {
        let sound = buffer.hasSound
        if tap === main {
            let isOutheard = spare != nil && watch.spareHearsMore
            watch.mainDelivered(sound: sound, at: now)
            if sound, let unneeded = spare {
                spare = nil
                controlQueue.async { unneeded.tap.close() }
            }
            if sound || !isOutheard { deliver(buffer, sound: sound) }
        } else if let spare, tap === spare.tap {
            switch watch.spareDelivered(sound: sound, at: now) {
            case .undecided:
                break
            case .spareHearsMore:
                deliver(buffer, sound: sound)
            case .mainIsDead:
                replaceMain(with: spare)
                deliver(buffer, sound: sound)
            }
        }
    }

    private func replaceMain(with proven: ScopedTap) {
        let dead = main
        main = proven.tap
        spare = nil
        applied(proven.scope)
        log("The tap had stopped delivering audio, replaced by the second tap")
        controlQueue.async { dead?.close() }
    }

    private func deliver(_ buffer: TapBuffer, sound: Bool) {
        if sound { lastNonZeroTime = Date() }
        let pcmData = convertFloat32ToInt16(
            samples: buffer.samples,
            frameCount: buffer.samples.count / max(1, buffer.channels),
            srcChannels: buffer.channels,
            dstChannels: config.channels
        )
        guard !pcmData.isEmpty else { return }

        let info = AudioSampleInfo(sampleRate: Int(buffer.sampleRate), channels: config.channels)
        trackPeakLevel(pcmData: pcmData)
        delegate?.audioCaptureDidReceiveSamples(pcmData, source: .system, info: info)
    }

    // MARK: - Scope

    public var expectsAudio: Bool {
        let (families, current) = scopeLock.withLock { (scopeState.families, scopeState.current) }
        guard case .apps = current else {
            return hardware.isAnythingPlaying(audioObjectIDsForBundleIDs(excludedBundleIDs))
        }
        return TapScope.expectsAudio(families: families, scoped: true, processes: hardware.processes())
    }

    private func freshScope() -> TapScope {
        let (families, fellBack) = scopeLock.withLock { (scopeState.families, scopeState.fellBack) }
        return families.isEmpty || fellBack ? .global : TapScope.initial(families: families, processes: hardware.processes())
    }

    private func applied(_ scope: TapScope) {
        scopeLock.withLock {
            scopeState.current = scope
            scopeState.appliedAt = Date()
        }
    }

    public func followCallApps(_ bundleIDs: Set<String>) {
        controlQueue.async { [weak self] in self?.follow(bundleIDs) }
    }

    private func follow(_ bundleIDs: Set<String>) {
        let (isRunning, lastSound) = outputQueue.sync { (main != nil, lastNonZeroTime) }
        guard isRunning else { return }
        let state = scopeLock.withLock { scopeState }
        guard !state.families.isEmpty else { return }

        if TapScope.shouldFallBack(current: state.current, appliedAt: state.appliedAt, lastSound: lastSound, now: Date()) {
            scopeLock.withLock { scopeState.fellBack = true }
            log("Scoped tap delivered no sound within \(Int(TapScope.proofWindow))s — global tap for the rest of this recording")
            if !rewrite(to: .global) {
                log("In-place switch to global refused — recreating the tap")
                do { try openMain() } catch {
                    log("Global tap after fallback failed: \(error.localizedDescription)")
                    delegate?.audioCaptureDidFail(error: error)
                }
            }
            return
        }

        let families = Array(Set(state.families).union(TapScope.families(of: bundleIDs, excluding: excludedBundleIDs))).sorted()
        if families != state.families {
            scopeLock.withLock { scopeState.families = families }
            log("Tap scope now follows \(families.joined(separator: ", "))")
        }
        guard let next = TapScope.next(
            current: state.current, families: families,
            processes: hardware.processes(), fellBack: state.fellBack
        ) else { return }
        if rewrite(to: next), case .apps(let objects) = next {
            log("Tap rewritten in place: \(objects.count) process(es) of \(families.joined(separator: ", "))")
        }
    }

    private func rewrite(to scope: TapScope) -> Bool {
        closeSpare()
        guard let tap = outputQueue.sync(execute: { main }) else { return false }
        let excluded = scope == .global ? audioObjectIDsForBundleIDs(excludedBundleIDs) : []
        let status = tap.rewrite(to: scope, excluding: excluded)
        guard status == noErr else {
            let first = scopeLock.withLock { () -> Bool in
                defer { scopeState.rewriteRefusedLogged = true }
                return !scopeState.rewriteRefusedLogged
            }
            if first { log("Tap description rewrite refused (\(status)) — keeping the current scope") }
            return false
        }
        applied(scope)
        return true
    }

    private func logScope(_ scope: TapScope) {
        let (families, fellBack) = scopeLock.withLock { (scopeState.families, scopeState.fellBack) }
        switch scope {
        case .apps(let objects):
            log("Tap scope: \(objects.count) process(es) of \(families.joined(separator: ", "))")
        case .global where fellBack:
            log("Tap scope: global (scoped tap failed its proof earlier in this recording)")
        case .global where !families.isEmpty:
            log("Tap scope: global — nothing of \(families.joined(separator: ", ")) is running yet")
        case .global:
            log("Tap scope: global (no call app)")
        }
    }

    // MARK: - Float32 → Int16

    private func convertFloat32ToInt16(
        samples: [Float32],
        frameCount: Int,
        srcChannels: Int,
        dstChannels: Int
    ) -> Data {
        guard frameCount > 0, srcChannels > 0, dstChannels > 0 else { return Data() }
        let outputSampleCount = frameCount * dstChannels
        var output = Data(count: outputSampleCount * MemoryLayout<Int16>.size)

        output.withUnsafeMutableBytes { outRaw in
            let outPtr = outRaw.bindMemory(to: Int16.self)

            for i in 0..<frameCount {
                if dstChannels == 1, srcChannels > 1 {
                    var sum: Float32 = 0
                    for ch in 0..<srcChannels {
                        let idx = i * srcChannels + ch
                        if idx < samples.count { sum += samples[idx] }
                    }
                    let avg = sum / Float32(srcChannels)
                    let clamped = max(-1.0, min(1.0, avg))
                    outPtr[i] = Int16(clamped * Float32(Int16.max))
                } else {
                    for ch in 0..<dstChannels {
                        let srcCh = ch < srcChannels ? ch : 0
                        let idx = i * srcChannels + srcCh
                        let sample: Float32 = idx < samples.count ? samples[idx] : 0.0
                        let clamped = max(-1.0, min(1.0, sample))
                        outPtr[i * dstChannels + ch] = Int16(clamped * Float32(Int16.max))
                    }
                }
            }
        }

        return output
    }

    // MARK: - Bundle ID → CoreAudio Process AudioObjectIDs

    private func audioObjectIDsForBundleIDs(_ bundleIDs: Set<String>) -> [AudioObjectID] {
        guard !bundleIDs.isEmpty else { return [] }

        let targetPIDs: Set<pid_t> = Set(NSWorkspace.shared.runningApplications.compactMap { app in
            guard let bid = app.bundleIdentifier, bundleIDs.contains(bid) else { return nil }
            return app.processIdentifier
        })
        guard !targetPIDs.isEmpty else { return [] }

        let processObjectListSelector: AudioObjectPropertySelector = 0x70727323
        let processPIDSelector: AudioObjectPropertySelector = 0x70706964

        var listAddress = AudioObjectPropertyAddress(
            mSelector: processObjectListSelector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &listAddress, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioObjectID>.size
        var processIDs = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &listAddress, 0, nil, &dataSize, &processIDs) == noErr else {
            return []
        }

        var result: [AudioObjectID] = []
        for processObjID in processIDs {
            var pidAddress = AudioObjectPropertyAddress(
                mSelector: processPIDSelector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(processObjID, &pidAddress, 0, nil, &pidSize, &pid) == noErr else { continue }
            if targetPIDs.contains(pid) {
                result.append(processObjID)
            }
        }
        return result
    }

    // MARK: - Diagnostics

    private func trackPeakLevel(pcmData: Data) {
        let sampleCount = pcmData.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return }

        var bufferPeak: Float32 = 0.0
        pcmData.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: Int16.self) else { return }
            for i in 0..<sampleCount {
                let absVal = Float32(abs(Int32(ptr[i]))) / Float32(Int16.max)
                if absVal > bufferPeak { bufferPeak = absVal }
            }
        }

        if bufferPeak > peakSampleValue { peakSampleValue = bufferPeak }
        if bufferPeak < 0.001 { silentBufferCount += 1 }
        bufferCount += 1

        if bufferCount % peakLogInterval == 0 {
            let peakDB = peakSampleValue > 0 ? 20.0 * log10(Double(peakSampleValue)) : -120.0
            Log.throttled(String(format: "System audio diag: peak=%.4f (%.1f dB), silent=%d/%d buffers",
                                 peakSampleValue, peakDB, silentBufferCount, bufferCount),
                          tag: "CoreAudioTap", key: "coreaudio-diag", minInterval: 60)
            peakSampleValue = 0.0
        }
    }

    private func log(_ message: String) { Log.info(message, tag: "CoreAudioTap") }
}

// MARK: - Errors

enum CoreAudioTapError: Error, LocalizedError {
    case createTapFailed(OSStatus)
    case createAggregateDeviceFailed(OSStatus)
    case createIOProcFailed(OSStatus)
    case startFailed(OSStatus)
    case deviceDied
    case tapSilentlyDead

    var errorDescription: String? {
        switch self {
        case .createTapFailed(let s):
            return "AudioHardwareCreateProcessTap failed: \(s)"
        case .createAggregateDeviceFailed(let s):
            return "AudioHardwareCreateAggregateDevice failed: \(s)"
        case .createIOProcFailed(let s):
            return "AudioDeviceCreateIOProcID failed: \(s)"
        case .startFailed(let s):
            return "AudioDeviceStart failed: \(s)"
        case .deviceDied:
            return "Core Audio aggregate device died (output device changed or permission revoked)"
        case .tapSilentlyDead:
            return "Process Tap delivering zero-filled buffers — tap binding stale (WebRTC reconnection?)"
        }
    }
}
