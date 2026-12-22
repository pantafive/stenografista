import Foundation
@testable import Stenografista

final class MockAudioCapture: AudioCapture {
    weak var delegate: AudioCaptureDelegate?
    var excludedBundleIDs: Set<String> = []
    var callAppFamilies: [String] = []
    var expectsAudio = true
    var followedCallApps: [Set<String>] = []

    var startCallCount = 0
    var stopCallCount = 0
    var isRunning = false
    var shouldThrowOnStart = false

    // swiftlint:disable:next async_without_await - mock conforming to AudioCapture protocol
    func start() async throws {
        startCallCount += 1
        if shouldThrowOnStart { throw MockAudioCaptureError.startFailed }
        isRunning = true
    }

    // swiftlint:disable:next async_without_await unneeded_throws_rethrows - mock conforming to AudioCapture protocol
    func stop() async throws {
        stopCallCount += 1
        isRunning = false
    }

    func followCallApps(_ bundleIDs: Set<String>) {
        followedCallApps.append(bundleIDs)
    }

    func simulateSamples(_ data: Data, source: AudioSourceType, info: AudioSampleInfo = AudioSampleInfo(sampleRate: 48000, channels: 1)) {
        delegate?.audioCaptureDidReceiveSamples(data, source: source, info: info)
    }
}

enum MockAudioCaptureError: Error {
    case startFailed
}
