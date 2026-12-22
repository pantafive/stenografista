import AppKit
import AudioToolbox
import CoreAudio
import Foundation

@available(macOS 14.2, *)
public final class CoreAudioTapCapture: AudioCapture, @unchecked Sendable {
    public weak var delegate: AudioCaptureDelegate?

    private let config: Config
    private let outputQueue = DispatchQueue(label: "com.pantafive.stenografista.core-audio-tap")

    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID: AudioDeviceID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var detectedSampleRate: Double = 48000.0
    private var detectedChannels: Int = 2

    private var ioProcRetainActive = false

    private var deviceAliveListenerBlock: AudioObjectPropertyListenerBlock?

    private var loggedFormat = false
    private var peakSampleValue: Float32 = 0.0
    private var bufferCount: Int = 0
    private var silentBufferCount: Int = 0
    private let peakLogInterval: Int = 100

    // MARK: - Dead Zero Watchdog

    private var consecutiveDeadZeroBuffers: Int = 0
    private let deadZeroThreshold: Int = 470
    private static let minRecoveryCooldown: TimeInterval = 30
    private var lastRecoveryTime: Date?
    private var recoveryCooldown: TimeInterval = minRecoveryCooldown
    private var lastNonZeroTime: Date?
    private var tapStartTime: Date?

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

    public init(config: Config) {
        self.config = config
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

    deinit {
        if ioProcRetainActive {
            Unmanaged.passUnretained(self).release()
            ioProcRetainActive = false
        }
    }

    // swiftlint:disable:next async_without_await - required by AudioCapture protocol
    public func start() async throws {
        let excludedObjectIDs = audioObjectIDsForBundleIDs(excludedBundleIDs)

        if !excludedBundleIDs.isEmpty {
            log("Excluding \(excludedBundleIDs.count) bundle ID(s) from tap (resolved \(excludedObjectIDs.count) process object(s))")
        }

        let (families, fellBack) = scopeLock.withLock { (scopeState.families, scopeState.fellBack) }
        let scope: TapScope = families.isEmpty || fellBack
            ? .global
            : TapScope.initial(families: families, processes: AudioProcessQuery.audioProcesses())
        let tapDescription = Self.describe(scope, excluding: excludedObjectIDs)
        logScope(scope, families: families, fellBack: fellBack)

        var newTapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &newTapID)
        guard tapStatus == noErr else {
            throw CoreAudioTapError.createTapFailed(tapStatus)
        }
        tapID = newTapID
        scopeLock.withLock {
            scopeState.current = scope
            scopeState.appliedAt = Date()
        }
        log("Process tap created (ID: \(tapID))")

        let tapUID = tapDescription.uuid.uuidString
        let aggregateDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "Stenografista Tap",
            kAudioAggregateDeviceUIDKey as String: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceTapAutoStartKey as String: true,
            kAudioAggregateDeviceTapListKey as String: [
                [
                    kAudioSubTapUIDKey as String: tapUID,
                    kAudioSubTapDriftCompensationKey as String: true
                ]
            ]
        ]

        var newAggregateID: AudioDeviceID = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggregateDesc as CFDictionary, &newAggregateID)
        guard aggStatus == noErr else {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
            throw CoreAudioTapError.createAggregateDeviceFailed(aggStatus)
        }
        aggregateID = newAggregateID
        log("Aggregate device created (ID: \(aggregateID))")

        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyVirtualFormat,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let fmtStatus = AudioObjectGetPropertyData(aggregateID, &formatAddress, 0, nil, &asbdSize, &asbd)
        if fmtStatus == noErr {
            detectedSampleRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 48000.0
            detectedChannels = Int(asbd.mChannelsPerFrame) > 0 ? Int(asbd.mChannelsPerFrame) : 2
            let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
            let isInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
            log("Tap format: \(detectedSampleRate)Hz, \(detectedChannels)ch, " +
                "\(asbd.mBitsPerChannel)bit, \(isFloat ? "float" : "int"), " +
                "\(isInterleaved ? "interleaved" : "non-interleaved")")
        } else {
            log("Could not read stream format (\(fmtStatus)), using defaults: \(detectedSampleRate)Hz \(detectedChannels)ch")
        }

        let selfPtr = Unmanaged.passRetained(self).toOpaque()
        ioProcRetainActive = true
        var newIOProcID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcID(aggregateID, ioProcCallback, selfPtr, &newIOProcID)
        guard procStatus == noErr else {
            Unmanaged.passUnretained(self).release()
            ioProcRetainActive = false
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
            throw CoreAudioTapError.createIOProcFailed(procStatus)
        }
        ioProcID = newIOProcID

        let startStatus = AudioDeviceStart(aggregateID, ioProcID)
        guard startStatus == noErr else {
            if let procID = ioProcID {
                AudioDeviceDestroyIOProcID(aggregateID, procID)
            }
            Unmanaged.passUnretained(self).release()
            ioProcRetainActive = false
            ioProcID = nil
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
            throw CoreAudioTapError.startFailed(startStatus)
        }

        installDeviceAliveListener(aggregateID)

        tapStartTime = Date()
        consecutiveDeadZeroBuffers = 0
        log("Core Audio Tap capture started")
    }

    // swiftlint:disable:next async_without_await unneeded_throws_rethrows - required by AudioCapture protocol
    public func stop() async throws {
        tearDown()
    }

    private func tearDown() {
        let agg = aggregateID
        let tap = tapID
        let procID = ioProcID

        if agg != AudioObjectID(kAudioObjectUnknown) {
            removeDeviceAliveListener(agg)
        }

        if agg != AudioObjectID(kAudioObjectUnknown), let pID = procID {
            AudioDeviceStop(agg, pID)
            AudioDeviceDestroyIOProcID(agg, pID)
            if ioProcRetainActive {
                Unmanaged.passUnretained(self).release()
                ioProcRetainActive = false
            }
        }

        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        ioProcID = nil

        if agg != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyAggregateDevice(agg)
        }
        if tap != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyProcessTap(tap)
        }
        log("Core Audio Tap capture torn down")
    }

    // MARK: - Device Alive Listener (error recovery)

    private func installDeviceAliveListener(_ deviceID: AudioDeviceID) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsAlive,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var isAlive: UInt32 = 1
            var size = UInt32(MemoryLayout<UInt32>.size)
            AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &isAlive)
            if isAlive == 0 {
                self.log("Aggregate device died (output device change or permission revoked), reporting failure")
                self.delegate?.audioCaptureDidFail(error: CoreAudioTapError.deviceDied)
            }
        }
        deviceAliveListenerBlock = block
        AudioObjectAddPropertyListenerBlock(deviceID, &address, outputQueue, block)
    }

    private func removeDeviceAliveListener(_ deviceID: AudioDeviceID) {
        guard let block = deviceAliveListenerBlock else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(deviceID, &address, outputQueue, block)
        deviceAliveListenerBlock = nil
    }

    // MARK: - IOProc Handler

    fileprivate func handleIOProc(inInputData: UnsafePointer<AudioBufferList>) {
        let numBuffers = Int(inInputData.pointee.mNumberBuffers)
        guard numBuffers > 0 else { return }

        let mutablePtr = UnsafeMutablePointer(mutating: inInputData)
        let buffers = UnsafeMutableAudioBufferListPointer(mutablePtr)

        var totalBytes = 0
        for buf in buffers {
            totalBytes += Int(buf.mDataByteSize)
        }
        guard totalBytes > 0 else { return }

        var rawData = Data(count: totalBytes)
        var offset = 0
        rawData.withUnsafeMutableBytes { dest in
            for buf in buffers {
                guard let src = buf.mData, buf.mDataByteSize > 0 else { continue }
                let byteCount = Int(buf.mDataByteSize)
                // baseAddress non-nil: rawData is non-empty (totalBytes > 0)
                // swiftlint:disable:next force_unwrapping
                dest.baseAddress!.advanced(by: offset).copyMemory(from: src, byteCount: byteCount)
                offset += byteCount
            }
        }

        let channels = detectedChannels
        let sampleRate = detectedSampleRate
        let dstChannels = config.channels

        outputQueue.async { [weak self] in
            self?.processBuffer(rawData, channels: channels, sampleRate: sampleRate, dstChannels: dstChannels)
        }
    }

    // MARK: - Buffer Processing (on outputQueue)

    private func processBuffer(_ rawData: Data, channels: Int, sampleRate: Double, dstChannels: Int) {
        let sampleCount = rawData.count / MemoryLayout<Float32>.size
        guard sampleCount > 0, channels > 0 else { return }

        let copyBytes = sampleCount * MemoryLayout<Float32>.size
        var allFrames = [Float32](repeating: 0, count: sampleCount)
        rawData.withUnsafeBytes { src in
            guard let ptr = src.baseAddress else { return }
            memcpy(&allFrames, ptr, copyBytes)
        }

        let totalFrames = allFrames.count / max(1, channels)
        guard totalFrames > 0 else { return }

        checkForDeadZeros(in: allFrames)

        let pcmData = convertFloat32ToInt16(
            samples: allFrames,
            frameCount: totalFrames,
            srcChannels: channels,
            dstChannels: dstChannels
        )
        guard !pcmData.isEmpty else { return }

        let info = AudioSampleInfo(sampleRate: Int(sampleRate), channels: dstChannels)
        trackPeakLevel(pcmData: pcmData)
        delegate?.audioCaptureDidReceiveSamples(pcmData, source: .system, info: info)
    }

    // MARK: - Dead Zero Detection (on outputQueue)

    private func checkForDeadZeros(in samples: [Float32]) {
        var maxAbs: Float32 = 0.0
        for s in samples {
            let abs = s < 0 ? -s : s
            if abs > maxAbs { maxAbs = abs }
        }

        if maxAbs >= 1e-7 {
            let wasInRecovery = consecutiveDeadZeroBuffers > 0 || recoveryCooldown > Self.minRecoveryCooldown
            consecutiveDeadZeroBuffers = 0
            lastNonZeroTime = Date()
            if wasInRecovery {
                recoveryCooldown = Self.minRecoveryCooldown
            }
            return
        }

        if let startTime = tapStartTime, Date().timeIntervalSince(startTime) < 2.0 {
            return
        }

        consecutiveDeadZeroBuffers += 1

        if consecutiveDeadZeroBuffers >= deadZeroThreshold {
            consecutiveDeadZeroBuffers = 0

            let now = Date()
            if let last = lastRecoveryTime, now.timeIntervalSince(last) < recoveryCooldown {
                log("Dead zero watchdog: threshold hit but still in cooldown (\(String(format: "%.0f", recoveryCooldown))s), skipping")
                return
            }

            lastRecoveryTime = now
            log("Dead zero watchdog: \(deadZeroThreshold) zero buffers — recovery attempt")
            recoveryCooldown = min(60, recoveryCooldown * 2)
            attemptTapRecovery()
            DiagnosticReporter.shared.writeTapWatchdogEvent(
                event: "dead_zero_detected",
                consecutiveZeroBuffers: deadZeroThreshold,
                cooldown: recoveryCooldown,
                processesPlaying: expectsAudio
            )
        }
    }

    public var expectsAudio: Bool {
        let (families, current) = scopeLock.withLock { (scopeState.families, scopeState.current) }
        guard case .apps = current else {
            return AudioProcessQuery.anyProcessPlayingAudio(except: audioObjectIDsForBundleIDs(excludedBundleIDs))
        }
        return TapScope.expectsAudio(families: families, scoped: true, processes: AudioProcessQuery.audioProcesses())
    }

    private func attemptTapRecovery() {
        let processesPlaying = expectsAudio
        guard processesPlaying else {
            log("Dead zero watchdog: no processes playing audio — legitimate silence, skipping recovery")
            return
        }

        log("Dead zero watchdog: processes are playing but tap is dead — tearing down and recreating")
        tearDown()

        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.start()
                self.log("Dead zero watchdog: tap recovery successful")
                DiagnosticReporter.shared.writeTapWatchdogEvent(
                    event: "recovery_success",
                    consecutiveZeroBuffers: 0,
                    cooldown: self.recoveryCooldown,
                    processesPlaying: true,
                    recoveryResult: "tap recreated successfully"
                )
            } catch {
                self.log("Dead zero watchdog: tap recovery failed: \(error.localizedDescription)")
                DiagnosticReporter.shared.writeTapWatchdogEvent(
                    event: "recovery_failed",
                    consecutiveZeroBuffers: 0,
                    cooldown: self.recoveryCooldown,
                    processesPlaying: true,
                    recoveryResult: error.localizedDescription
                )
                self.delegate?.audioCaptureDidFail(error: error)
            }
        }
    }

    // MARK: - Scope

    public func followCallApps(_ bundleIDs: Set<String>) {
        outputQueue.async { [weak self] in self?.follow(bundleIDs) }
    }

    private func follow(_ bundleIDs: Set<String>) {
        guard tapID != AudioObjectID(kAudioObjectUnknown) else { return }
        let state = scopeLock.withLock { scopeState }
        guard !state.families.isEmpty else { return }

        if TapScope.shouldFallBack(current: state.current, appliedAt: state.appliedAt, lastSound: lastNonZeroTime, now: Date()) {
            scopeLock.withLock { scopeState.fellBack = true }
            log("Scoped tap delivered no sound within \(Int(TapScope.proofWindow))s — global tap for the rest of this recording")
            if !rewrite(to: .global) {
                log("In-place switch to global refused — recreating the tap")
                tearDown()
                Task { [weak self] in
                    do { try await self?.start() } catch {
                        self?.log("Global tap after fallback failed: \(error.localizedDescription)")
                        self?.delegate?.audioCaptureDidFail(error: error)
                    }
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
            processes: AudioProcessQuery.audioProcesses(), fellBack: state.fellBack
        ) else { return }
        if rewrite(to: next), case .apps(let objects) = next {
            log("Tap rewritten in place: \(objects.count) process(es) of \(families.joined(separator: ", "))")
        }
    }

    private func rewrite(to scope: TapScope) -> Bool {
        let excluded = scope == .global ? audioObjectIDsForBundleIDs(excludedBundleIDs) : []
        var description = Self.describe(scope, excluding: excluded)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyDescription,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = withUnsafeMutablePointer(to: &description) { pointer in
            AudioObjectSetPropertyData(tapID, &address, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), pointer)
        }
        guard status == noErr else {
            let first = scopeLock.withLock { () -> Bool in
                defer { scopeState.rewriteRefusedLogged = true }
                return !scopeState.rewriteRefusedLogged
            }
            if first { log("Tap description rewrite refused (\(status)) — keeping the current scope") }
            return false
        }
        scopeLock.withLock {
            scopeState.current = scope
            scopeState.appliedAt = Date()
        }
        return true
    }

    private static func describe(_ scope: TapScope, excluding excluded: [AudioObjectID]) -> CATapDescription {
        let description: CATapDescription
        switch scope {
        case .global:
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        case .apps(let objects):
            description = CATapDescription(stereoMixdownOfProcesses: objects)
        }
        description.name = "Stenografista"
        return description
    }

    private func logScope(_ scope: TapScope, families: [String], fellBack: Bool) {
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

// MARK: - IOProc C Callback

@available(macOS 14.2, *)
private let ioProcCallback: AudioDeviceIOProc = { _, _, inInputData, _, _, _, inClientData -> OSStatus in
    guard let clientData = inClientData else { return noErr }
    let capture = Unmanaged<CoreAudioTapCapture>.fromOpaque(clientData).takeUnretainedValue()
    capture.handleIOProc(inInputData: inInputData)
    return noErr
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
