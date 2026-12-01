import Foundation
@testable import Stenografista

final class MockAudioWriter: AudioWriter {
    var writtenData = Data()
    var _bytesWritten: Int64 = 0
    var isStarted = false
    var isStopped = false
    var startCallCount = 0
    var stopCallCount = 0
    var writeCallCount = 0
    var configuredSampleRate: Int = 0
    var configuredChannels: Int = 0
    var configuredBitsPerSample: Int = 0

    var bytesWritten: Int64 { _bytesWritten }

    // swiftlint:disable:next unneeded_throws_rethrows - required by AudioWriter protocol
    func start(sampleRate: Int, channels: Int, bitsPerSample: Int) throws {
        startCallCount += 1
        isStarted = true
        isStopped = false
        configuredSampleRate = sampleRate
        configuredChannels = channels
        configuredBitsPerSample = bitsPerSample
    }

    // swiftlint:disable:next unneeded_throws_rethrows - required by AudioWriter protocol
    func write(_ data: Data) throws {
        writeCallCount += 1
        writtenData.append(data)
        _bytesWritten += Int64(data.count)
    }

    // swiftlint:disable:next unneeded_throws_rethrows - required by AudioWriter protocol
    func stop() throws {
        stopCallCount += 1
        isStopped = true
        isStarted = false
    }
}
