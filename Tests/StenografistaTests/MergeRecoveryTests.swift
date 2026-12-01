import AVFoundation
import Foundation
@testable import Stenografista
import Testing

// MARK: - Helpers

private func makeTempDir(name: String = "MergeRecoveryTests") throws -> String {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("\(name)_\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
}

private func writeMinimalWAV(at path: String, sampleRate: Int = 48000, frames: Int = 4096) throws {
    let writer = WAVWriter()
    try writer.start(at: path, sampleRate: sampleRate, channels: 1, bitsPerSample: 16)
    let bytesPerFrame = 2
    let silence = Data(count: frames * bytesPerFrame)
    try writer.write(silence)
    try writer.stop()
}

private func makeValidM4A(in dir: String, prefix: String) async throws -> String {
    let micPath = URL(fileURLWithPath: dir).appendingPathComponent("\(prefix).path_mic.wav").path
    let systemPath = URL(fileURLWithPath: dir).appendingPathComponent("\(prefix).path_system.wav").path
    let mergedPath = URL(fileURLWithPath: dir).appendingPathComponent("\(prefix).path_merged.m4a").path

    try writeMinimalWAV(at: micPath)
    try writeMinimalWAV(at: systemPath)

    let merger = AudioMerger()
    try await merger.merge(micPath: micPath, systemPath: systemPath, outputPath: mergedPath)

    try? FileManager.default.removeItem(atPath: micPath)
    try? FileManager.default.removeItem(atPath: systemPath)

    return mergedPath
}

private func makeCorruptM4A(at path: String) throws {
    let garbage = Data([0x00, 0x01, 0x02, 0x03, 0xFF, 0xFE, 0xFD])
    try garbage.write(to: URL(fileURLWithPath: path))
}

// MARK: - AudioMerger.validateM4A Tests

@Test func validateM4AReturnsFalseForNonExistentFile() async {
    let path = "/tmp/does-not-exist-\(UUID().uuidString).m4a"
    let valid = await AudioMerger.validateM4A(path)
    #expect(valid == false)
}

@Test func validateM4AReturnsFalseForEmptyFile() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let path = URL(fileURLWithPath: dir).appendingPathComponent("empty.m4a").path
    FileManager.default.createFile(atPath: path, contents: Data())

    let valid = await AudioMerger.validateM4A(path)
    #expect(valid == false)
}

@Test func validateM4AReturnsFalseForGarbageFile() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let path = URL(fileURLWithPath: dir).appendingPathComponent("corrupt.m4a").path
    try makeCorruptM4A(at: path)

    let valid = await AudioMerger.validateM4A(path)
    #expect(valid == false)
}

@Test func validateM4AReturnsTrueForValidFile() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let mergedPath = try await makeValidM4A(in: dir, prefix: "2024-01-01_10-00-00")
    let valid = await AudioMerger.validateM4A(mergedPath)
    #expect(valid == true)
}

// MARK: - MergeRecovery.recoverCorruptMerges Tests

@Test func mergeRecoverySkipsValidM4A() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let prefix = "2024-06-01_09-00-00"
    let mergedPath = try await makeValidM4A(in: dir, prefix: prefix)

    let recovered = await MergeRecovery.recoverCorruptMerges(directory: dir)
    #expect(recovered == 0)

    #expect(FileManager.default.fileExists(atPath: mergedPath))
}

@Test func mergeRecoverySkipsCorruptM4AWhenNoSiblingWAVs() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let prefix = "2024-06-02_10-00-00"
    let corruptPath = URL(fileURLWithPath: dir).appendingPathComponent("\(prefix).path_merged.m4a").path
    try makeCorruptM4A(at: corruptPath)

    let recovered = await MergeRecovery.recoverCorruptMerges(directory: dir)
    #expect(recovered == 0)

    #expect(FileManager.default.fileExists(atPath: corruptPath))
}

@Test func mergeRecoveryRecoversCorruptM4AWhenSiblingWAVsExist() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let prefix = "2024-06-03_11-00-00"
    let corruptPath = URL(fileURLWithPath: dir).appendingPathComponent("\(prefix).path_merged.m4a").path
    let micPath = URL(fileURLWithPath: dir).appendingPathComponent("\(prefix).path_mic.wav").path
    let systemPath = URL(fileURLWithPath: dir).appendingPathComponent("\(prefix).path_system.wav").path

    try makeCorruptM4A(at: corruptPath)
    try writeMinimalWAV(at: micPath)
    try writeMinimalWAV(at: systemPath)

    let recovered = await MergeRecovery.recoverCorruptMerges(directory: dir)
    #expect(recovered == 1)

    #expect(FileManager.default.fileExists(atPath: corruptPath))
    let isValid = await AudioMerger.validateM4A(corruptPath)
    #expect(isValid == true)

    #expect(FileManager.default.fileExists(atPath: micPath))
    #expect(FileManager.default.fileExists(atPath: systemPath))
}

@Test func mergeRecoveryHandlesMixedSessions() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let validPrefix = "2024-06-04_08-00-00"
    let validPath = try await makeValidM4A(in: dir, prefix: validPrefix)

    let corruptPrefix = "2024-06-04_09-00-00"
    let corruptPath = URL(fileURLWithPath: dir).appendingPathComponent("\(corruptPrefix).path_merged.m4a").path
    let corruptMic = URL(fileURLWithPath: dir).appendingPathComponent("\(corruptPrefix).path_mic.wav").path
    let corruptSystem = URL(fileURLWithPath: dir).appendingPathComponent("\(corruptPrefix).path_system.wav").path
    try makeCorruptM4A(at: corruptPath)
    try writeMinimalWAV(at: corruptMic)
    try writeMinimalWAV(at: corruptSystem)

    let unrecoverablePrefix = "2024-06-04_10-00-00"
    let unrecoverablePath = URL(fileURLWithPath: dir).appendingPathComponent("\(unrecoverablePrefix).path_merged.m4a").path
    try makeCorruptM4A(at: unrecoverablePath)

    let recovered = await MergeRecovery.recoverCorruptMerges(directory: dir)
    #expect(recovered == 1)

    #expect(FileManager.default.fileExists(atPath: validPath))

    let recoveredValid = await AudioMerger.validateM4A(corruptPath)
    #expect(recoveredValid == true)
    #expect(FileManager.default.fileExists(atPath: corruptMic))
    #expect(FileManager.default.fileExists(atPath: corruptSystem))

    #expect(FileManager.default.fileExists(atPath: unrecoverablePath))
}

@Test func mergeRecoveryHandlesEmptyDirectory() async throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let recovered = await MergeRecovery.recoverCorruptMerges(directory: dir)
    #expect(recovered == 0)
}

@Test func mergeRecoveryHandlesNonExistentDirectory() async {
    let dir = "/tmp/no-such-dir-\(UUID().uuidString)"
    let recovered = await MergeRecovery.recoverCorruptMerges(directory: dir)
    #expect(recovered == 0)
}
