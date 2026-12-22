import Foundation

struct FarEndSilenceWatch {
    static let speechPeak: Int16 = 328
    static let micRecency: TimeInterval = 120
    static let systemSilence: TimeInterval = 300

    static let message = "You are speaking, but the call has been silent for 5 minutes. "
        + "Check the call app\u{2019}s output device."

    enum Transition: Equatable {
        case warn
        case resolve
    }

    private var lastMicSpeech: TimeInterval?
    private var lastSystemSound: TimeInterval = 0
    private var warned = false
    private var active = false

    mutating func observe(
        _ source: AudioSourceType, peak: Int16, elapsed: TimeInterval, callAudioMissing: Bool = false
    ) -> Transition? {
        if callAudioMissing { lastSystemSound = elapsed }
        switch source {
        case .microphone:
            if peak >= Self.speechPeak { lastMicSpeech = elapsed }
        case .system:
            if peak > 0 {
                lastSystemSound = elapsed
                if active {
                    active = false
                    return .resolve
                }
            }
        }
        guard !warned, let lastMic = lastMicSpeech,
              elapsed - lastMic <= Self.micRecency,
              elapsed - lastSystemSound > Self.systemSilence else { return nil }
        warned = true
        active = true
        return .warn
    }

    static func peak(ofInt16 samples: Data) -> Int16 {
        samples.withUnsafeBytes { raw in
            var peak: Int16 = 0
            for sample in raw.bindMemory(to: Int16.self) {
                let magnitude = sample == .min ? .max : abs(sample)
                if magnitude > peak { peak = magnitude }
            }
            return peak
        }
    }
}
