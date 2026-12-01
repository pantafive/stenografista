import AVFoundation
import Foundation

public enum SystemAudioVerdict: String, Sendable {
    case heard
    case silent
    case refused
    case cleared
}

public struct SystemAudioTestRecord: Equatable, Sendable {
    public let verdict: SystemAudioVerdict
    public let testedAt: Date

    public init(verdict: SystemAudioVerdict, testedAt: Date = Date()) {
        self.verdict = verdict
        self.testedAt = testedAt
    }
}

public enum SystemAudioTest {
    static let memory: TimeInterval = 30 * 24 * 3600
    static let heardPeak: Int16 = 328
    static let toneSeconds: TimeInterval = 0.9
    static let toneFrequency: Double = 440
    static let toneAmplitude: Float = 0.1
    static let leadIn: TimeInterval = 0.3
    static let tail: TimeInterval = 0.3

    static let permissionName = "Screen & System Audio Recording"

    static func keeps(_ verdict: SystemAudioVerdict, automatic: Bool) -> Bool {
        !automatic || verdict == .heard
    }

    static func verdict(tapStarted: Bool, anySound: Bool, tonePeak: Int16) -> SystemAudioVerdict {
        guard tapStarted else { return .refused }
        return anySound && tonePeak >= heardPeak ? .heard : .silent
    }

    public static func shouldSuggest(_ record: SystemAudioTestRecord?, now: Date = Date()) -> Bool {
        guard let record, record.verdict == .heard else { return true }
        return now.timeIntervalSince(record.testedAt) > memory
    }

    public static func statusText(_ record: SystemAudioTestRecord?, now: Date = Date()) -> String {
        guard let record else { return "System audio: never tested" }
        switch record.verdict {
        case .heard:
            let age = ageText(from: record.testedAt, to: now)
            return shouldSuggest(record, now: now)
                ? "System audio: heard \(age), test again"
                : "System audio: heard \(age)"
        case .silent:
            return "System audio: silent. Allow Stenografista in Privacy & Security → \(permissionName), then test again"
        case .refused:
            return "System audio: capture refused. Allow Stenografista in Privacy & Security → \(permissionName)"
        case .cleared:
            return "System audio: a recording came out silent, test again"
        }
    }

    static func ageText(from date: Date, to now: Date) -> String {
        let days = Int(max(0, now.timeIntervalSince(date)) / 86_400)
        switch days {
        case 0: return "today"
        case 1: return "yesterday"
        default: return "\(days) days ago"
        }
    }
}

final class SystemAudioTester: AudioCaptureDelegate, @unchecked Sendable {
    private let config: Config
    private let lock = NSLock()
    private var buffers: [(at: Date, peak: Int16)] = []

    init(config: Config) {
        self.config = config
    }

    func run(mayPlay: () -> Bool) -> SystemAudioVerdict? {
        let capture = CoreAudioTapCapture(config: config)
        capture.delegate = self
        do {
            try runBlocking { try await capture.start() }
        } catch {
            Log.info("Tone test: tap refused (\(error.localizedDescription))", tag: "SystemAudioTest")
            return .refused
        }
        defer { try? runBlocking { try await capture.stop() } }

        Thread.sleep(forTimeInterval: SystemAudioTest.leadIn)
        guard mayPlay() else { return nil }
        let toneStart = Date()
        Self.playTone()
        Thread.sleep(forTimeInterval: SystemAudioTest.tail)
        let toneEnd = Date()

        let snapshot = lock.withLock { buffers }
        let tonePeak = snapshot.filter { $0.at >= toneStart && $0.at <= toneEnd }.map(\.peak).max() ?? 0
        let verdict = SystemAudioTest.verdict(
            tapStarted: true, anySound: snapshot.contains { $0.peak > 0 }, tonePeak: tonePeak
        )
        Log.info("Tone test: \(verdict.rawValue) (tone peak \(tonePeak), \(snapshot.count) buffers)", tag: "SystemAudioTest")
        return verdict
    }

    func audioCaptureDidReceiveSamples(_ samples: Data, source _: AudioSourceType, info _: AudioSampleInfo) {
        let peak = FarEndSilenceWatch.peak(ofInt16: samples)
        lock.withLock { buffers.append((Date(), peak)) }
    }

    func audioCaptureDidFail(error: Error) {
        Log.info("Tone test tap failed: \(error.localizedDescription)", tag: "SystemAudioTest")
    }

    private static func playTone() {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let outputRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        guard outputRate > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: outputRate, channels: 2) else { return }
        let frames = AVAudioFrameCount(outputRate * SystemAudioTest.toneSeconds)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let channels = buffer.floatChannelData else { return }
        buffer.frameLength = frames
        let fade = Double(frames) * 0.05
        for frame in 0..<Int(frames) {
            let position = Double(frame)
            let envelope = Float(min(1, min(position, Double(frames) - position) / fade))
            let value = SystemAudioTest.toneAmplitude * envelope
                * Float(sin(2 * .pi * SystemAudioTest.toneFrequency * position / outputRate))
            channels[0][frame] = value
            channels[1][frame] = value
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
        } catch {
            Log.info("Tone test: cannot start output (\(error.localizedDescription))", tag: "SystemAudioTest")
            return
        }
        let finished = DispatchSemaphore(value: 0)
        player.scheduleBuffer(buffer) { finished.signal() }
        player.play()
        _ = finished.wait(timeout: .now() + SystemAudioTest.toneSeconds + 2)
        engine.stop()
    }
}
