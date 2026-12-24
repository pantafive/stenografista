import CoreAudio
import Foundation
@testable import Stenografista
import Testing

@Suite("Core Audio tap capture", .serialized)
struct CoreAudioTapCaptureTests {
    private static let longestTimerDelay = TapHardware.system.checkInterval

    private let call = SimulatedCall()

    @Test(arguments: [false, true])
    func bug_aSilentCallKeepsItsCapture(secondTapHearsFirst: Bool) async throws {
        try await call.start()
        call.run(5, voice: true)
        call.newestTapFirst = secondTapHearsFirst

        call.run(600, voice: false)
        call.run(5, voice: true)

        #expect(call.recordedTap == 0)
        #expect(call.longestHole < 0.1)
    }

    @Test func aCaptureThatTurnsSilentDuringSpeechIsReplacedWithinFiveSeconds() async throws {
        try await call.start()
        call.run(5, voice: true)

        call.failOpenTaps(.deliversZeros)
        call.run(10, voice: true)

        #expect(call.recordedTap == 1)
        #expect(call.longestWaitForVoice + Self.longestTimerDelay < 5)
    }

    @Test(arguments: [false, true])
    func bug_aCaptureThatDeliversNoBuffersIsReplacedWithinFiveSeconds(voice: Bool) async throws {
        try await call.start()
        call.run(5, voice: true)

        call.failOpenTaps(.deliversNothing)
        call.run(10, voice: voice)

        #expect(call.longestHole + Self.longestTimerDelay < 5)
    }

    @Test func aDeviceSwitchThatPausesTheCaptureKeepsIt() async throws {
        try await call.start()
        call.run(5, voice: true)

        call.failOpenTaps(.deliversNothing)
        call.run(2, voice: true)
        call.failOpenTaps(nil)
        call.run(60, voice: true)

        #expect(call.recordedTap == 0)
        #expect(call.openedTaps == 1)
    }

    @Test func bug_aDeviceSwitchThatEndsTheCaptureReplacesIt() async throws {
        try await call.start()
        call.run(5, voice: true)

        call.switchDevice()
        call.run(10, voice: true)

        #expect(call.recordedTap == 1)
        #expect(call.longestHole + Self.longestTimerDelay < 5)
    }

    @Test func aCaptureThatFailedDuringALongSilenceMissesNoSpeech() async throws {
        try await call.start()
        call.run(5, voice: true)
        call.run(600, voice: false)

        call.failOpenTaps(.deliversZeros)
        call.run(CaptureWatch.renewInterval + 1, voice: false)
        call.run(5, voice: true)

        #expect(call.recordedTap != 0)
        #expect(call.longestWaitForVoice < 0.1)
    }

    @Test func aCaptureReplacedDuringAShortReplyKeepsRecordingTheSilenceAfterIt() async throws {
        try await call.start()
        call.run(CaptureWatch.patience + 1, voice: false)
        call.failOpenTaps(.deliversZeros)
        call.run(CaptureWatch.renewInterval, voice: false)

        call.run(CaptureWatch.proof, voice: true)
        call.run(10, voice: false)

        #expect(call.recordedTap == 2)
        #expect(call.longestHole < 0.1)
    }

    @Test func aFailureAtTheEndOfALongSilenceIsRepairedWithinAMinute() async throws {
        try await call.start()
        call.run(5, voice: true)
        call.run(600, voice: false)

        call.failOpenTaps(.deliversZeros)
        call.run(120, voice: true)

        #expect(call.recordedTap != 0)
        #expect(call.longestWaitForVoice <= CaptureWatch.renewInterval)
    }

    @Test func bug_aSecondTapThatCannotOpenLeavesTheRecordingAlone() async throws {
        try await call.start()
        call.canOpenTaps = false

        call.run(600, voice: false)
        call.run(5, voice: true)

        #expect(call.recordedTap == 0)
        #expect(call.longestHole < 0.1)
    }

    @Test func aSilentCallThatPlaysNothingOpensNoSecondTap() async throws {
        try await call.start()
        call.isPlaying = false

        call.run(600, voice: false)

        #expect(call.openedTaps == 1)
    }

    @Test func stoppingClosesEveryTap() async throws {
        try await call.start()
        call.run(600, voice: false)

        try await call.stop()

        #expect(call.openedTaps > 1)
        #expect(call.tapsStillOpen == 0)
    }
}

private final class SimulatedCall: AudioCaptureDelegate, @unchecked Sendable {
    private static let step: TimeInterval = 0.05
    private static let levelPerTap: Float32 = 0.01

    var newestTapFirst = false
    var canOpenTaps = true
    var isPlaying = true

    private(set) var recordedTap: Int?
    private(set) var longestHole: TimeInterval = 0
    private(set) var longestWaitForVoice: TimeInterval = 0

    private var steps = 0
    private var taps: [SimulatedTap] = []
    private var recordedAt: TimeInterval = 0
    private var voiceRecordedAt: TimeInterval = 0
    private var capture: CoreAudioTapCapture?

    private var now: TimeInterval { TimeInterval(steps) * Self.step }

    var openedTaps: Int { taps.count }
    var tapsStillOpen: Int { taps.filter(\.isOpen).count }

    func start() async throws {
        let hardware = TapHardware(
            makeTap: { [unowned self] in
                let tap = SimulatedTap(canOpen: canOpenTaps)
                if canOpenTaps { taps.append(tap) }
                return tap
            },
            processes: { [] },
            isAnythingPlaying: { [unowned self] _ in isPlaying },
            now: { [unowned self] in now },
            checkInterval: .infinity
        )
        let capture = CoreAudioTapCapture(config: Config(), hardware: hardware)
        capture.delegate = self
        self.capture = capture
        try await capture.start()
    }

    func stop() async throws {
        try await capture?.stop()
    }

    func failOpenTaps(_ failure: SimulatedTap.Failure?) {
        for tap in taps where tap.isOpen { tap.failure = failure }
    }

    func switchDevice() {
        failOpenTaps(.deliversNothing)
        for tap in taps where tap.isOpen { tap.died() }
    }

    func run(_ duration: TimeInterval, voice: Bool) {
        if voice { voiceRecordedAt = now }
        for _ in 0..<Int((duration / Self.step).rounded()) {
            steps += 1
            let order = Array(taps.enumerated())
            for (index, tap) in newestTapFirst ? order.reversed() : order {
                tap.play(level: voice ? Self.levelPerTap * Float32(index + 1) : 0)
            }
            capture?.check()
            longestHole = max(longestHole, now - recordedAt)
            if voice { longestWaitForVoice = max(longestWaitForVoice, now - voiceRecordedAt) }
        }
    }

    func audioCaptureDidReceiveSamples(_ samples: Data, source _: AudioSourceType, info _: AudioSampleInfo) {
        recordedAt = now
        let peak = FarEndSilenceWatch.peak(ofInt16: samples)
        guard peak > 0 else { return }
        voiceRecordedAt = now
        recordedTap = Int((Float32(peak) / Float32(Int16.max) / Self.levelPerTap).rounded()) - 1
    }

    func audioCaptureDidFail(error _: Error) { /* no-op */ }
}

private final class SimulatedTap: AudioTap, @unchecked Sendable {
    enum Failure {
        case deliversZeros
        case deliversNothing
    }

    var failure: Failure?
    private(set) var died: () -> Void = { /* no-op */ }

    private let canOpen: Bool
    private let lock = NSLock()
    private var deliver: ((TapBuffer) -> Void)?

    init(canOpen: Bool) {
        self.canOpen = canOpen
    }

    var isOpen: Bool { lock.withLock { deliver != nil } }

    func open(
        _: TapScope, excluding _: [AudioObjectID],
        deliver: @escaping (TapBuffer) -> Void, died: @escaping () -> Void
    ) throws {
        guard canOpen else { throw CoreAudioTapError.createTapFailed(-1) }
        lock.withLock { self.deliver = deliver }
        self.died = died
    }

    func rewrite(to _: TapScope, excluding _: [AudioObjectID]) -> OSStatus { noErr }

    func close() {
        lock.withLock { deliver = nil }
    }

    func play(level: Float32) {
        guard failure != .deliversNothing, let deliver = lock.withLock({ deliver }) else { return }
        let sample = failure == .deliversZeros ? 0 : level
        deliver(TapBuffer(samples: [sample, sample], channels: 2, sampleRate: 48000))
    }
}
