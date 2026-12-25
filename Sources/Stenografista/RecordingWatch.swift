import Foundation

struct RecordingWatch {
    static let advice: [AppErrorKind: String] = [
        .recordingNotSaved: "The disk may be full. Free up space and the recording will continue.",
        .callAudioMissing: "Stop the recording and start it again. If that doesn\u{2019}t help, restart your Mac.",
        .microphoneMissing: "Connect a microphone or choose one in System Settings > Sound, and the recording will pick it up. "
            + "If microphone permission is off, allow it and start the recording again."
    ]

    private struct Track {
        var savedAt: TimeInterval
        var isFailing = false
    }

    private let patience: TimeInterval
    private var tracks: [AudioSourceType: Track]

    init(startedAt: TimeInterval, patience: TimeInterval) {
        self.patience = patience
        tracks = [.microphone: Track(savedAt: startedAt), .system: Track(savedAt: startedAt)]
    }

    mutating func saved(_ source: AudioSourceType, at now: TimeInterval) {
        tracks[source] = Track(savedAt: now)
    }

    mutating func failedToSave(_ source: AudioSourceType) {
        tracks[source]?.isFailing = true
    }

    mutating func problems(at now: TimeInterval, expectsCallAudio: Bool) -> Set<AppErrorKind> {
        let overdue = tracks.filter { now - $0.value.savedAt >= patience }
        if !expectsCallAudio, overdue[.system] == nil, tracks[.system]?.isFailing == false { saved(.system, at: now) }
        return Set(overdue.map { source, track -> AppErrorKind in
            if track.isFailing { return .recordingNotSaved }
            return source == .system ? .callAudioMissing : .microphoneMissing
        })
    }
}
