import AVFoundation
import CoreAudio
import Foundation

public final class MicRecorder: MicRecording, @unchecked Sendable {
    public weak var delegate: AudioCaptureDelegate?
    public var onRestart: ((MicRestart) -> Void)?

    private let config: Config
    private let isAllowed: () -> Bool
    var makeEngine: () -> MicEngine = { AVAudioEngine() }
    var defaultInput: () -> AudioDeviceID? = MicRecorder.defaultInputDevice
    let control = DispatchQueue(label: "com.pantafive.stenografista.mic")

    private var engine: MicEngine?
    private var isRunning = false
    private var generation = 0
    private var outputRate: Double?
    private var boundDevice: AudioDeviceID?
    private var boundName: String?
    private var startedAt = Date()
    private var attachedAt = Date.distantPast
    private var routeGuard = MicRouteGuard()
    private var restartPending = false
    private var stormLogged = false
    private var configObserver: NSObjectProtocol?
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private var ticker: DispatchSourceTimer?

    private struct TapState {
        var lastBufferAt: Date?
        var gapSince: Date?
        var closedGapMs: Int?
        var pendingRestart: MicRestart?

        mutating func takeCompleted() -> MicRestart? {
            guard var restart = pendingRestart, let gap = closedGapMs else { return nil }
            restart.gapMs = gap
            pendingRestart = nil
            closedGapMs = nil
            return restart
        }
    }
    private let lock = NSLock()
    private var tapState = TapState()

    private static let tickInterval: TimeInterval = 5

    public init(
        config: Config,
        isAllowed: @escaping () -> Bool = {
            ![.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio))
        }
    ) {
        self.config = config
        self.isAllowed = isAllowed
    }

    public func start() throws {
        try control.sync {
            guard !isRunning else { return }
            guard isAllowed() else { throw MicRecorderError.notAllowed }
            generation += 1
            outputRate = nil
            routeGuard = MicRouteGuard()
            restartPending = false
            startedAt = Date()
            withTapState { $0 = TapState() }
            defer { if !isRunning { detach() } }
            try attach()
            isRunning = true
            observeRoute()
            log("Started (sampleRate=\(Int(outputRate ?? 0)), channels=\(config.channels), highPass=80Hz, "
                + "device=\(boundName ?? "?"))")
        }
    }

    public func stop() {
        control.sync {
            guard isRunning else { return }
            isRunning = false
            generation += 1
            stopObservingRoute()
            detach()
            if let pending = withTapState({ state -> MicRestart? in
                defer { state = TapState() }
                return state.pendingRestart
            }) {
                onRestart?(pending)
            }
            log("Stopped")
        }
    }

    private func log(_ message: String) { Log.info(message, tag: "MicRecorder") }

    private func withTapState<T>(_ body: (inout TapState) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&tapState)
    }

    // MARK: - Engine

    private func attach() throws {
        do {
            try attach(to: nil)
        } catch {
            guard let device = defaultInput() else { throw error }
            log("Default input route failed (\(error.localizedDescription)) — opening \(Self.deviceName(device) ?? "?") directly")
            detach()
            try attach(to: device)
        }
    }

    private func attach(to pinnedDevice: AudioDeviceID?) throws {
        let device = pinnedDevice ?? defaultInput()
        let engine = makeEngine()
        self.engine = engine
        if let pinnedDevice { try engine.bindInput(to: pinnedDevice) }
        let hwFormat = engine.hardwareFormat
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw MicRecorderError.noInputFormat
        }
        log("Hardware mic format: \(hwFormat.sampleRate)Hz, \(hwFormat.channelCount)ch")

        guard let tapFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: hwFormat.sampleRate, channels: 1, interleaved: false
        ) else {
            throw MicRecorderError.cannotCreateFormat
        }
        let rate = outputRate ?? hwFormat.sampleRate
        let pipeline = try MicTapPipeline(inputFormat: tapFormat, outputRate: rate, channels: config.channels)
        if pipeline.resamples {
            log("Resampling \(Int(hwFormat.sampleRate))Hz device into the \(Int(rate))Hz track")
        }
        let info = AudioSampleInfo(sampleRate: Int(rate), channels: config.channels)

        try engine.startCapture(tapFormat) { [weak self] buffer in
            guard let self else { return }
            self.bufferArrived(buffer)
            let data = pipeline.process(buffer)
            guard !data.isEmpty else { return }
            self.delegate?.audioCaptureDidReceiveSamples(data, source: .microphone, info: info)
        }
        guard engine.hardwareFormat.sampleRate == tapFormat.sampleRate else { throw MicRecorderError.noInputFormat }
        outputRate = rate
        attachedAt = Date()
        boundDevice = device
        boundName = device.flatMap(Self.deviceName)
    }

    private func detach() {
        guard let engine else { return }
        engine.stopCapture()
        self.engine = nil
        control.asyncAfter(deadline: .now() + MicRouteGuard.settleDeadline) { withExtendedLifetime(engine) { /* no-op */ } }
    }

    /// Tap thread. Closes an open restart gap with the first buffer of the new engine.
    private func bufferArrived(_ buffer: AVAudioPCMBuffer) {
        let now = Date()
        let carried = Double(buffer.frameLength) / buffer.format.sampleRate
        let finished = withTapState { state -> MicRestart? in
            state.lastBufferAt = now
            guard let since = state.gapSince else { return nil }
            state.gapSince = nil
            state.closedGapMs = MicRouteGuard.gapMs(since: since, firstBufferAt: now, carried: carried)
            return state.takeCompleted()
        }
        guard let finished else { return }
        control.async { [weak self] in self?.report(finished) }
    }

    private func report(_ restart: MicRestart) {
        log("Mic capture resumed after \(restart.gapMs ?? 0)ms gap (\(restart.reason.rawValue))")
        onRestart?(restart)
    }

    // MARK: - Route following

    private func observeRoute() {
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil
        ) { [weak self] note in
            let source = (note.object as AnyObject?).map(ObjectIdentifier.init)
            self?.control.async {
                guard let self, let engine = self.engine, source == ObjectIdentifier(engine) else { return }
                self.handleConfigChange()
            }
        }

        var address = Self.defaultInputAddress
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.checkDefaultInput() }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, control, listener
        )
        if status == noErr {
            defaultInputListener = listener
        } else {
            log("Cannot watch the default input (\(status)) — the periodic check still follows it")
        }

        let timer = DispatchSource.makeTimerSource(queue: control)
        timer.schedule(deadline: .now() + Self.tickInterval, repeating: Self.tickInterval)
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        ticker = timer
    }

    private func stopObservingRoute() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        if let defaultInputListener {
            var address = Self.defaultInputAddress
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, control, defaultInputListener
            )
            self.defaultInputListener = nil
        }
        ticker?.cancel()
        ticker = nil
    }

    private func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) {
        let gen = generation
        control.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.isRunning, self.generation == gen else { return }
            action()
        }
    }

    private func tick() {
        guard isRunning, !restartPending else { return }
        let now = Date()
        let last = withTapState { $0.lastBufferAt }
        if engine?.isRunning != true || MicRouteGuard.isStalled(lastBufferAt: last, attachedAt: attachedAt, now: now) {
            log("Mic engine stopped delivering audio — restarting capture")
            restartPending = true
            performRestart(reason: .engineStopped)
            return
        }
        checkDefaultInput()
    }

    func checkDefaultInput() {
        guard isRunning, !restartPending, let target = defaultInput(), target != boundDevice else { return }
        schedule(after: MicRouteGuard.routeSettle) { [weak self] in
            guard let self, !self.restartPending,
                  self.defaultInput() == target, target != self.boundDevice else { return }
            self.log("Default input moved to \(Self.deviceName(target) ?? "?") — following it")
            self.restartPending = true
            self.performRestart(reason: .defaultInputChanged)
        }
    }

    private func handleConfigChange() {
        guard isRunning, !restartPending else { return }
        restartPending = true
        let action = MicRouteGuard.configChangeAction(
            now: Date(), attachedAt: attachedAt, engineRunning: engine?.isRunning == true
        )
        switch action {
        case .restart(let delay):
            log("Input configuration changed — restarting capture")
            schedule(after: delay) { [weak self] in self?.performRestart(reason: .configurationChange) }
        case .verify(let delay):
            schedule(after: delay) { [weak self] in
                guard let self else { return }
                let last = self.withTapState { $0.lastBufferAt }
                if MicRouteGuard.isFlowing(lastBufferAt: last, attachedAt: self.attachedAt, now: Date()) {
                    self.restartPending = false
                    self.log("Configuration change right after attach was our own — capture is alive")
                } else {
                    self.log("No audio after the input was reconfigured — restarting capture")
                    self.performRestart(reason: .configurationChange)
                }
            }
        }
    }

    private func performRestart(reason: MicRestart.Reason) {
        guard isRunning else { return }
        let now = Date()
        if let until = routeGuard.deferral(now: now) {
            if !stormLogged {
                stormLogged = true
                log("\(MicRouteGuard.stormLimit) mic restarts within \(Int(MicRouteGuard.stormWindow))s — "
                    + "next one waits \(Int(until.timeIntervalSince(now).rounded()))s")
            }
            schedule(after: until.timeIntervalSince(now)) { [weak self] in self?.performRestart(reason: reason) }
            return
        }
        stormLogged = false

        withTapState { state in
            if state.gapSince == nil { state.gapSince = state.lastBufferAt ?? now }
        }
        let from = boundName
        detach()
        do {
            try attach()
        } catch {
            log("Mic restart failed (\(error.localizedDescription)) — retrying in \(Int(MicRouteGuard.retryDelay))s")
            schedule(after: MicRouteGuard.retryDelay) { [weak self] in self?.performRestart(reason: reason) }
            return
        }
        restartPending = false
        routeGuard.record(now)
        let restart = MicRestart(
            atSeconds: now.timeIntervalSince(startedAt), from: from, to: boundName, reason: reason
        )
        let (superseded, completed) = withTapState { state -> (MicRestart?, MicRestart?) in
            let previous = state.pendingRestart
            state.pendingRestart = restart
            return (previous, state.takeCompleted())
        }
        if let superseded { onRestart?(superseded) }
        log("Mic capture restarted (\(reason.rawValue)): \(from ?? "?") → \(boundName ?? "?")")
        if let completed { report(completed) }
    }

    // MARK: - CoreAudio

    private static var defaultInputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func defaultInputDevice() -> AudioDeviceID? {
        var address = defaultInputAddress
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
        )
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func deviceName(_ device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr,
              let name else { return nil }
        return name.takeRetainedValue() as String
    }
}

// MARK: - Engine boundary

protocol MicEngine: AnyObject {
    var isRunning: Bool { get }
    var hardwareFormat: AVAudioFormat { get }
    func bindInput(to device: AudioDeviceID) throws
    func startCapture(_ format: AVAudioFormat, _ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws
    func stopCapture()
}

extension AVAudioEngine: MicEngine {
    var hardwareFormat: AVAudioFormat { inputNode.auAudioUnit.inputBusses[1].format }

    func bindInput(to device: AudioDeviceID) throws {
        try inputNode.auAudioUnit.setDeviceID(device)
    }

    func startCapture(_ format: AVAudioFormat, _ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) throws {
        try inputNode.auAudioUnit.outputBusses[1].setFormat(format)
        inputNode.installTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, _ in onBuffer(buffer) }
        prepare()
        try start()
    }

    func stopCapture() {
        stop()
        inputNode.removeTap(onBus: 0)
    }
}

// MARK: - Tap pipeline

final class MicTapPipeline {
    let resamples: Bool
    private let converter: AVAudioConverter?
    private let outputFormat: AVAudioFormat
    private let dstChannels: Int
    private let preprocessor: AudioPreprocessor

    init(inputFormat: AVAudioFormat, outputRate: Double, channels: Int) throws {
        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: outputRate, channels: 1, interleaved: false
        ) else {
            throw MicRecorderError.cannotCreateFormat
        }
        self.outputFormat = outputFormat
        resamples = inputFormat.sampleRate != outputRate
        if resamples {
            guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
                throw MicRecorderError.cannotCreateFormat
            }
            self.converter = converter
        } else {
            converter = nil
        }
        dstChannels = channels
        preprocessor = AudioPreprocessor(sampleRate: outputRate)
    }

    func process(_ buffer: AVAudioPCMBuffer) -> Data {
        guard let mono = resampled(buffer) else { return Data() }
        let frameCount = Int(mono.frameLength)
        guard frameCount > 0, let floatData = mono.floatChannelData else { return Data() }
        var samples = Array(UnsafeBufferPointer(start: floatData[0], count: frameCount))
        preprocessor.process(&samples)
        return Self.int16(samples, dstChannels: dstChannels)
    }

    private func resampled(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer }
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
        final class Feed: @unchecked Sendable { var done = false }
        let feed = Feed()
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if feed.done {
                status.pointee = .noDataNow
                return nil
            }
            feed.done = true
            status.pointee = .haveData
            return buffer
        }
        if let error {
            Log.info("Mic resample failed: \(error)", tag: "MicRecorder")
            return nil
        }
        return output
    }

    private static func int16(_ samples: [Float], dstChannels: Int) -> Data {
        var output = Data(count: samples.count * dstChannels * MemoryLayout<Int16>.size)
        output.withUnsafeMutableBytes { outRaw in
            let outPtr = outRaw.bindMemory(to: Int16.self)
            for (i, sample) in samples.enumerated() {
                let s = Int16(max(-1.0, min(1.0, sample)) * Float(Int16.max))
                for ch in 0..<dstChannels {
                    outPtr[i * dstChannels + ch] = s
                }
            }
        }
        return output
    }
}

// MARK: - Errors

enum MicRecorderError: Error, LocalizedError {
    case cannotCreateFormat
    case noInputFormat
    case notAllowed

    var errorDescription: String? {
        switch self {
        case .cannotCreateFormat:
            return "Cannot create mono audio format for microphone tap"
        case .noInputFormat:
            return "The input device reports no audio format (no microphone, or a route mid-change)"
        case .notAllowed:
            return "Microphone access is off for Stenografista"
        }
    }
}
