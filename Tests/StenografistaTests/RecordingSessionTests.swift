import Foundation
@testable import Stenografista
import Testing

@Test func recordingSessionCreatesFiles() throws {
    let tmpDir = NSTemporaryDirectory()
    let testDir = URL(fileURLWithPath: tmpDir).appendingPathComponent("stenografista-test-\(UUID().uuidString)").path
    let config = Config(outputDirectory: testDir, keepWAVFiles: true)

    let session = try RecordingSession(config: config)

    #expect(session.micPath.hasSuffix("_mic.wav"))
    #expect(session.systemPath.hasSuffix("_system.wav"))
    #expect(session.micPath.hasPrefix(testDir))
    #expect(session.systemPath.hasPrefix(testDir))

    #expect(!FileManager.default.fileExists(atPath: session.micPath))
    #expect(!FileManager.default.fileExists(atPath: session.systemPath))

    let info = AudioSampleInfo(sampleRate: 48000, channels: 1)
    let data = Data(repeating: 0x42, count: 100)
    session.audioCaptureDidReceiveSamples(data, source: .microphone, info: info)
    session.audioCaptureDidReceiveSamples(data, source: .system, info: info)

    session.stopSync()

    #expect(FileManager.default.fileExists(atPath: session.micPath))
    #expect(FileManager.default.fileExists(atPath: session.systemPath))

    try? FileManager.default.removeItem(atPath: testDir)
}

@Test func recordingSessionRoutesMicSamples() throws {
    let tmpDir = NSTemporaryDirectory()
    let testDir = URL(fileURLWithPath: tmpDir).appendingPathComponent("stenografista-test-\(UUID().uuidString)").path
    let config = Config(outputDirectory: testDir, keepWAVFiles: true)

    let session = try RecordingSession(config: config)

    let info = AudioSampleInfo(sampleRate: 48000, channels: 1)
    let micData = Data(repeating: 0x42, count: 200)
    session.audioCaptureDidReceiveSamples(micData, source: .microphone, info: info)

    session.stopSync()

    let micFileData = try Data(contentsOf: URL(fileURLWithPath: session.micPath))
    #expect(micFileData.count == WAVWriter.headerSize + 200)

    #expect(!FileManager.default.fileExists(atPath: session.systemPath))

    try? FileManager.default.removeItem(atPath: testDir)
}

@Test func recordingSessionRoutesSystemSamples() throws {
    let tmpDir = NSTemporaryDirectory()
    let testDir = URL(fileURLWithPath: tmpDir).appendingPathComponent("stenografista-test-\(UUID().uuidString)").path
    let config = Config(outputDirectory: testDir, keepWAVFiles: true)

    let session = try RecordingSession(config: config)

    let info = AudioSampleInfo(sampleRate: 48000, channels: 1)
    let sysData = Data(repeating: 0x55, count: 300)
    session.audioCaptureDidReceiveSamples(sysData, source: .system, info: info)

    session.stopSync()

    #expect(!FileManager.default.fileExists(atPath: session.micPath))

    let sysFileData = try Data(contentsOf: URL(fileURLWithPath: session.systemPath))
    #expect(sysFileData.count == WAVWriter.headerSize + 300)

    try? FileManager.default.removeItem(atPath: testDir)
}

@Test func recordingSessionRoutesBothSourcesCorrectly() throws {
    let tmpDir = NSTemporaryDirectory()
    let testDir = URL(fileURLWithPath: tmpDir).appendingPathComponent("stenografista-test-\(UUID().uuidString)").path
    let config = Config(outputDirectory: testDir, keepWAVFiles: true)

    let session = try RecordingSession(config: config)

    let info = AudioSampleInfo(sampleRate: 48000, channels: 1)
    let micData = Data(repeating: 0x11, count: 100)
    let sysData = Data(repeating: 0x22, count: 150)
    session.audioCaptureDidReceiveSamples(micData, source: .microphone, info: info)
    session.audioCaptureDidReceiveSamples(sysData, source: .system, info: info)

    session.stopSync()

    let micFileData = try Data(contentsOf: URL(fileURLWithPath: session.micPath))
    let sysFileData = try Data(contentsOf: URL(fileURLWithPath: session.systemPath))

    #expect(micFileData.count == WAVWriter.headerSize + 100)
    #expect(sysFileData.count == WAVWriter.headerSize + 150)

    try? FileManager.default.removeItem(atPath: testDir)
}

@Test func recordingSessionProducesValidWAVFiles() throws {
    let tmpDir = NSTemporaryDirectory()
    let testDir = URL(fileURLWithPath: tmpDir).appendingPathComponent("stenografista-test-\(UUID().uuidString)").path
    let config = Config(outputDirectory: testDir, sampleRate: 48000, channels: 1, bitsPerSample: 16, keepWAVFiles: true)

    let session = try RecordingSession(config: config)

    let info = AudioSampleInfo(sampleRate: 48000, channels: 1)
    let data = Data(repeating: 0, count: 500)
    session.audioCaptureDidReceiveSamples(data, source: .microphone, info: info)
    session.audioCaptureDidReceiveSamples(data, source: .system, info: info)

    session.stopSync()

    for path in [session.micPath, session.systemPath] {
        let fileData = try Data(contentsOf: URL(fileURLWithPath: path))

        #expect(fileData[0] == 0x52)
        #expect(fileData[1] == 0x49)
        #expect(fileData[2] == 0x46)
        #expect(fileData[3] == 0x46)

        fileData.withUnsafeBytes { buffer in
            // test: fileData is non-empty (expectedSize > 0)
            // swiftlint:disable:next force_unwrapping
            let ptr = buffer.baseAddress!
            let dataSize = UInt32(littleEndian: ptr.load(fromByteOffset: 40, as: UInt32.self))
            #expect(dataSize == 500)
        }
    }

    try? FileManager.default.removeItem(atPath: testDir)
}

// MARK: - Track Synchronization Tests

@Test func recordingSessionFillsGapWithSilence() throws {
    let tmpDir = NSTemporaryDirectory()
    let testDir = URL(fileURLWithPath: tmpDir).appendingPathComponent("stenografista-test-\(UUID().uuidString)").path
    let config = Config(outputDirectory: testDir, keepWAVFiles: true)

    let started = CFAbsoluteTimeGetCurrent()
    let session = try RecordingSession(config: config)
    let info = AudioSampleInfo(sampleRate: 48000, channels: 1)
    let bytesPerFrame = 2
    let sampleRate = 48000

    let micData = Data(repeating: 0x42, count: 200)
    session.audioCaptureDidReceiveSamples(micData, source: .microphone, info: info)

    Thread.sleep(forTimeInterval: 0.3)

    session.audioCaptureDidReceiveSamples(micData, source: .microphone, info: info)
    let elapsed = CFAbsoluteTimeGetCurrent() - started

    session.stopSync()

    let micFileData = try Data(contentsOf: URL(fileURLWithPath: session.micPath))
    let dataBytes = micFileData.count - WAVWriter.headerSize

    let minSilenceFrames = Int(0.15 * Double(sampleRate))
    let minExpectedBytes = 400 + minSilenceFrames * bytesPerFrame
    #expect(dataBytes >= minExpectedBytes, "Expected gap silence: got \(dataBytes) bytes, need at least \(minExpectedBytes)")

    let maxSilenceFrames = Int(elapsed * Double(sampleRate))
    let maxExpectedBytes = 400 + maxSilenceFrames * bytesPerFrame
    #expect(dataBytes <= maxExpectedBytes, "Too much silence: got \(dataBytes) bytes, max \(maxExpectedBytes)")

    try? FileManager.default.removeItem(atPath: testDir)
}

@Test func recordingSessionPadsInitialOffset() throws {
    let tmpDir = NSTemporaryDirectory()
    let testDir = URL(fileURLWithPath: tmpDir).appendingPathComponent("stenografista-test-\(UUID().uuidString)").path
    let config = Config(outputDirectory: testDir, keepWAVFiles: true)

    let session = try RecordingSession(config: config)
    let info = AudioSampleInfo(sampleRate: 48000, channels: 1)
    let bytesPerFrame = 2
    let sampleRate = 48000

    Thread.sleep(forTimeInterval: 0.3)

    let sysData = Data(repeating: 0x55, count: 200)
    session.audioCaptureDidReceiveSamples(sysData, source: .system, info: info)

    session.stopSync()

    let sysFileData = try Data(contentsOf: URL(fileURLWithPath: session.systemPath))
    let dataBytes = sysFileData.count - WAVWriter.headerSize

    let minSilenceFrames = Int(0.15 * Double(sampleRate))
    let minExpectedBytes = 200 + minSilenceFrames * bytesPerFrame
    #expect(dataBytes >= minExpectedBytes, "Expected initial padding: got \(dataBytes), need at least \(minExpectedBytes)")

    try? FileManager.default.removeItem(atPath: testDir)
}

@Test func recordingSessionNoFalsePositiveSilence() throws {
    let tmpDir = NSTemporaryDirectory()
    let testDir = URL(fileURLWithPath: tmpDir).appendingPathComponent("stenografista-test-\(UUID().uuidString)").path
    let config = Config(outputDirectory: testDir, keepWAVFiles: true)

    let session = try RecordingSession(config: config)
    let info = AudioSampleInfo(sampleRate: 48000, channels: 1)

    let data = Data(repeating: 0x33, count: 100)
    for _ in 0..<10 {
        session.audioCaptureDidReceiveSamples(data, source: .microphone, info: info)
    }

    session.stopSync()

    let micFileData = try Data(contentsOf: URL(fileURLWithPath: session.micPath))
    let dataBytes = micFileData.count - WAVWriter.headerSize

    #expect(dataBytes == 1000, "Expected exactly 1000 bytes (no silence), got \(dataBytes)")

    try? FileManager.default.removeItem(atPath: testDir)
}

@Test func recordingSessionTimestampFormat() throws {
    let tmpDir = NSTemporaryDirectory()
    let testDir = URL(fileURLWithPath: tmpDir).appendingPathComponent("stenografista-test-\(UUID().uuidString)").path
    let config = Config(outputDirectory: testDir, keepWAVFiles: true)

    let session = try RecordingSession(config: config)
    session.stopSync()

    let micFilename = URL(fileURLWithPath: session.micPath).lastPathComponent
    let sysFilename = URL(fileURLWithPath: session.systemPath).lastPathComponent

    let micPattern = #"^\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}_mic\.wav$"#
    let sysPattern = #"^\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}_system\.wav$"#

    #expect(micFilename.range(of: micPattern, options: .regularExpression) != nil)
    #expect(sysFilename.range(of: sysPattern, options: .regularExpression) != nil)

    try? FileManager.default.removeItem(atPath: testDir)
}

@Test func recordingSessionPadsAMicRestartGapOnTheFirstNewBuffer() throws {
    let testDir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("stenografista-test-\(UUID().uuidString)").path
    defer { try? FileManager.default.removeItem(atPath: testDir) }
    let session = try RecordingSession(config: Config(outputDirectory: testDir + "/silent", keepWAVFiles: true))
    let info = AudioSampleInfo(sampleRate: 48000, channels: 1)
    let buffer = Data(repeating: 0x11, count: 960 * 2)

    for step in 0..<40 {
        session.audioCaptureDidReceiveSamples(buffer, source: .system, info: info)
        if !(10..<30).contains(step) {
            session.audioCaptureDidReceiveSamples(buffer, source: .microphone, info: info)
        }
        Thread.sleep(forTimeInterval: 0.02)
    }
    session.stopSync()

    let micFrames = (try Data(contentsOf: URL(fileURLWithPath: session.micPath)).count - WAVWriter.headerSize) / 2
    let sysFrames = (try Data(contentsOf: URL(fileURLWithPath: session.systemPath)).count - WAVWriter.headerSize) / 2
    #expect(abs(micFrames - sysFrames) <= 4800 + 960, "mic \(micFrames) vs system \(sysFrames)")
}

@Test func recordingSessionNotesWhenSystemAudioLastCarriedSound() throws {
    let testDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("stenografista-test-\(UUID().uuidString)").path
    let session = try RecordingSession(config: Config(outputDirectory: testDir + "/silent", keepWAVFiles: true))
    let info = AudioSampleInfo(sampleRate: 48000, channels: 1)

    session.audioCaptureDidReceiveSamples(Data(count: 200), source: .system, info: info)
    session.audioCaptureDidReceiveSamples(Data(repeating: 0x42, count: 200), source: .microphone, info: info)
    session.stopSync()
    #expect(session.systemSoundHeardAt == nil)

    let before = Date()
    let sounding = try RecordingSession(config: Config(outputDirectory: testDir + "/sounding", keepWAVFiles: true))
    sounding.audioCaptureDidReceiveSamples(Data(repeating: 0x42, count: 200), source: .system, info: info)
    sounding.stopSync()
    #expect(sounding.systemSoundHeardAt.map { $0 >= before } == true)

    try? FileManager.default.removeItem(atPath: testDir)
}

private final class LatestProblems: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Set<AppErrorKind>?
    var value: Set<AppErrorKind>? {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

@Test(.timeLimit(.minutes(1))) func bug_sessionTellsWhileTheRecordingCannotBeSaved() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let session = try RecordingSession(config: Config(outputDirectory: folder.path), problemPatience: 0.5)
    defer {
        session.stopSync()
        try? FileManager.default.removeItem(at: folder)
    }
    let problems = LatestProblems()
    session.onProblemsChange = { problems.value = $0 }
    func record(until expected: Set<AppErrorKind>) async throws {
        let deadline = Date().addingTimeInterval(10)
        while problems.value != expected, Date() < deadline {
            for source in [AudioSourceType.microphone, .system] {
                let info = AudioSampleInfo(sampleRate: 48000, channels: 1)
                session.audioCaptureDidReceiveSamples(Data(count: 1920), source: source, info: info)
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(problems.value == expected)
    }

    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    try await record(until: [.recordingNotSaved])
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    try await record(until: [])
}
