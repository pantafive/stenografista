import AVFoundation
import CoreAudio
@testable import Stenografista
import Testing

@Test func bug_microphoneWithoutPermissionDoesNotStart() {
    let recorder = MicRecorder(config: Config(), isAllowed: { false })

    #expect(throws: MicRecorderError.notAllowed) { try recorder.start() }
}

@Test func bug_microphoneComesBackWhenOnlyTheDefaultRouteIsDead() async throws {
    let rig = MicRig(rate: 48000)
    try rig.recorder.start()
    defer { rig.recorder.stop() }
    rig.defaultRouteIsDead = true

    try rig.reconfigure()

    try await rig.waitForEngine(2)
    #expect(rig.engine?.device == rig.defaultInput)
    try rig.engine?.deliverSecond()
    #expect(rig.sink.frames(at: 48000) == 48000)
}

@Test(arguments: [16000, 44100, 48000])
func recordingStartsAtTheRateOfTheMicrophoneWhenOnlyTheDefaultRouteIsDead(rate: Int) throws {
    let rig = MicRig(rate: Double(rate))
    rig.defaultRouteIsDead = true

    try rig.recorder.start()
    defer { rig.recorder.stop() }

    #expect(rig.engine?.device == rig.defaultInput)
    try rig.engine?.deliverSecond()
    #expect(rig.sink.frames(at: rate) == rate)
}

@Test func recordingStartsAtTheNewRateWhenItChangesWhileTheMicrophoneOpens() throws {
    let rig = MicRig(rate: 48000)
    rig.whileStarting = { rig.rate = 16000 }

    try rig.recorder.start()
    defer { rig.recorder.stop() }

    try rig.engine?.deliverSecond()
    #expect(rig.sink.frames(at: 16000) == 16000)
}

@Test func captureStopsTheEngineBeforeItTouchesTheMicrophoneAgain() throws {
    let engine = StepEngine()
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
    engine.connect(engine.inputNode, to: engine.mainMixerNode, format: format)
    engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: nil) { _, _ in /* no-op */ }
    try engine.start()
    engine.steps = []

    engine.stopCapture()

    #expect(engine.steps == ["stop", "inputNode"])
}

@Test func bug_engineThatAnnouncesAChangeWhileItGoesAwayDoesNotEndTheApp() async {
    await #expect(processExitsWith: .success) {
        let rig = MicRig(rate: 48000)
        try rig.recorder.start()
        for _ in 0..<50 {
            _ = LeavingEngine()
            rig.recorder.control.sync { /* no-op */ }
        }
        rig.recorder.stop()
    }
}

@Test func engineThatFailedOutlivesTheDeviceChange() async throws {
    let rig = MicRig(rate: 48000)
    try rig.recorder.start()
    defer { rig.recorder.stop() }
    rig.defaultRouteIsDead = true

    try rig.reconfigure()

    try await rig.waitForEngine(2)
    #expect(rig.created.count == 3)
    #expect(rig.created.allSatisfy { $0.engine != nil })
}

@Test func trackKeepsItsRateWhenTheMicrophoneReturnsWithAnother() async throws {
    let rig = MicRig(rate: 48000)
    try rig.recorder.start()
    defer { rig.recorder.stop() }
    try rig.engine?.deliverSecond()
    let before = rig.sink.frames(at: 48000)

    rig.rate = 44100
    try rig.reconfigure()

    try await rig.waitForEngine(2)
    try rig.engine?.deliverSecond()
    let after = rig.sink.frames(at: 48000) - before
    #expect(after > 47000 && after <= 48640, "got \(after) frames")
    #expect(rig.sink.rates == [48000])
}

@Test func recorderFollowsTheDefaultInputThatChangesAgainDuringTheRestart() async throws {
    let rig = MicRig(rate: 48000)
    try rig.recorder.start()
    defer { rig.recorder.stop() }
    let returned = rig.defaultInput

    rig.whileOpening = {
        rig.defaultInput = returned
        rig.announceDefaultInput()
    }
    rig.defaultInput = 7002
    rig.announceDefaultInput()

    try await rig.waitForEngine(2)
    #expect(rig.engine?.openedFor == 7002)
    try await rig.waitForEngine(3)
    #expect(rig.engine?.openedFor == returned)
}

private final class MicRig: @unchecked Sendable {
    let sink = SampleSink()
    let recorder = MicRecorder(config: Config(), isAllowed: { true })
    private(set) var running: [FakeEngine] = []
    private(set) var created: [WeakEngine] = []
    var rate: Double
    var defaultInput: AudioDeviceID = 7001
    var defaultRouteIsDead = false
    var whileOpening: (() -> Void)?
    var whileStarting: (() -> Void)?

    init(rate: Double) {
        self.rate = rate
        recorder.delegate = sink
        recorder.makeEngine = { [unowned self] in
            let engine = FakeEngine(rig: self)
            created.append(WeakEngine(engine: engine))
            return engine
        }
        recorder.defaultInput = { [unowned self] in self.defaultInput }
    }

    var engine: FakeEngine? { recorder.control.sync { running.last } }

    func started(_ engine: FakeEngine) { running.append(engine) }

    func reconfigure() throws {
        let current = try #require(engine)
        current.isRunning = false
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: current)
    }

    func announceDefaultInput() {
        recorder.control.async { self.recorder.checkDefaultInput() }
    }

    func waitForEngine(_ number: Int) async throws {
        for _ in 0..<200 where recorder.control.sync(execute: { running.count }) < number {
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(recorder.control.sync { running.count } == number)
    }
}

private struct WeakEngine {
    weak var engine: FakeEngine?
}

private final class FakeEngine: NSObject, MicEngine {
    private unowned let rig: MicRig
    private var captureFormat: AVAudioFormat?
    private var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    private(set) var device: AudioDeviceID?
    private(set) var openedFor: AudioDeviceID?
    var isRunning = false

    init(rig: MicRig) {
        self.rig = rig
        openedFor = rig.defaultInput
    }

    var hardwareFormat: AVAudioFormat {
        guard device != nil || !rig.defaultRouteIsDead else { return AVAudioFormat() }
        return AVAudioFormat(standardFormatWithSampleRate: rig.rate, channels: 2) ?? AVAudioFormat()
    }

    func bindInput(to device: AudioDeviceID) {
        self.device = device
        openedFor = device
    }

    func startCapture(_ format: AVAudioFormat, _ onBuffer: @escaping (AVAudioPCMBuffer) -> Void) {
        if openedFor == 7002 {
            rig.whileOpening?()
            rig.whileOpening = nil
        }
        captureFormat = format
        self.onBuffer = onBuffer
        isRunning = true
        rig.whileStarting?()
        rig.whileStarting = nil
        rig.started(self)
    }

    func stopCapture() {
        isRunning = false
        onBuffer = nil
    }

    func deliverSecond() throws {
        let format = try #require(captureFormat)
        for _ in 0..<10 {
            let frames = AVAudioFrameCount(hardwareFormat.sampleRate / 10)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            onBuffer?(buffer)
        }
    }
}

private final class StepEngine: AVAudioEngine {
    var steps: [String] = []

    override var inputNode: AVAudioInputNode {
        steps.append("inputNode")
        return super.inputNode
    }

    override func stop() {
        steps.append("stop")
        super.stop()
    }
}

private final class LeavingEngine: NSObject {
    deinit {
        let leaving = Unmanaged.passUnretained(self)
        DispatchQueue.global().sync {
            NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: leaving.takeUnretainedValue())
        }
    }
}

private final class SampleSink: AudioCaptureDelegate {
    private let lock = NSLock()
    private var received: [(frames: Int, rate: Int)] = []

    var rates: Set<Int> { lock.withLock { Set(received.map(\.rate)) } }

    func frames(at rate: Int) -> Int {
        lock.withLock { received.filter { $0.rate == rate }.map(\.frames).reduce(0, +) }
    }

    func audioCaptureDidReceiveSamples(_ samples: Data, source _: AudioSourceType, info: AudioSampleInfo) {
        let frames = samples.count / (2 * info.channels)
        lock.withLock { received.append((frames, info.sampleRate)) }
    }

    func audioCaptureDidFail(error _: Error) { /* no-op */ }
}
