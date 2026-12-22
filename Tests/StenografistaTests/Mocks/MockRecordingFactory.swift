import Foundation
@testable import Stenografista

final class MockSession: AudioCaptureDelegate, SessionLifecycle {
    var onCaptureSilent: ((String) -> Void)?
    var onFarEndSilence: ((Bool) -> Void)?
    var onProblemsChange: ((Set<AppErrorKind>) -> Void)?
    var expectsCallAudio: () -> Bool = { true }
    var systemSoundHeardAt: Date?
    var stopCallCount = 0
    var samplesReceived: [(Data, AudioSourceType, AudioSampleInfo)] = []
    var errors: [Error] = []

    func audioCaptureDidReceiveSamples(_ samples: Data, source: AudioSourceType, info: AudioSampleInfo) {
        samplesReceived.append((samples, source, info))
    }

    func audioCaptureDidFail(error: Error) {
        errors.append(error)
    }

    func stop(completion: (() -> Void)? = nil) {
        stopCallCount += 1
        completion?()
    }

    var mergeCallCount = 0
    var holdsMerge = false
    var heldMerge: ((String?) -> Void)?
    func merge(completion: @escaping (String?) -> Void) {
        mergeCallCount += 1
        if holdsMerge {
            heldMerge = completion
        } else {
            completion(nil)
        }
    }
}

final class MockMicRecorder: MicRecording {
    weak var delegate: AudioCaptureDelegate?
    var onRestart: ((MicRestart) -> Void)?
    var startCallCount = 0
    var onCaptureSilent: ((String) -> Void)?
    var stopCallCount = 0

    // swiftlint:disable:next unneeded_throws_rethrows - required by MicRecording protocol
    func start() throws {
        startCallCount += 1
    }

    func stop() {
        stopCallCount += 1
    }
}

final class MockRecordingFactory: RecordingSessionFactory {
    var lastSession: MockSession?
    var lastCapture: MockAudioCapture?
    var lastMicRecorder: MockMicRecorder?
    var makeSessionCallCount = 0
    var makeCaptureCallCount = 0
    var makeMicRecorderCallCount = 0
    var shouldThrowOnMakeSession = false
    var shouldThrowCaptureOnStart = false

    func makeSession(config _: Config) throws -> (session: AudioCaptureDelegate & SessionLifecycle, micPath: String, systemPath: String) {
        makeSessionCallCount += 1
        if shouldThrowOnMakeSession {
            throw MockError.sessionCreationFailed
        }
        let session = MockSession()
        lastSession = session
        return (session, "/tmp/test_mic.wav", "/tmp/test_system.wav")
    }

    func makeAudioCapture(config _: Config) -> AudioCapture {
        makeCaptureCallCount += 1
        let capture = MockAudioCapture()
        capture.shouldThrowOnStart = shouldThrowCaptureOnStart
        lastCapture = capture
        return capture
    }

    func makeMicRecorder(config _: Config) -> MicRecording {
        makeMicRecorderCallCount += 1
        let recorder = MockMicRecorder()
        lastMicRecorder = recorder
        return recorder
    }
}

enum MockError: Error {
    case sessionCreationFailed
}
