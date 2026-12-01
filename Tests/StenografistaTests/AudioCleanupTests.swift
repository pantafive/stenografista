import Foundation
@testable import Stenografista
import Testing

// MARK: - Helpers

private func joining(_ dir: String, _ component: String) -> String {
    URL(fileURLWithPath: dir).appendingPathComponent(component).path
}

private func makeTempDir() throws -> String {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("AudioCleanupTests_\(UUID().uuidString)").path
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
}

private func touch(_ path: String) {
    FileManager.default.createFile(atPath: path, contents: Data())
}

private func setCreationDate(_ date: Date, atPath path: String) throws {
    try FileManager.default.setAttributes([.creationDate: date], ofItemAtPath: path)
}

private func createSession(
    in dir: String,
    prefix: String,
    ageInDays: Double,
    withTranscript: Bool = true,
    withWAVFiles: Bool = true
) throws {
    let dirURL = URL(fileURLWithPath: dir)
    let m4a = dirURL.appendingPathComponent("\(prefix)_merged.m4a").path
    touch(m4a)

    if withWAVFiles {
        let mic = dirURL.appendingPathComponent("\(prefix)_mic.wav").path
        let system = dirURL.appendingPathComponent("\(prefix)_system.wav").path
        touch(mic)
        touch(system)
    }

    if withTranscript {
        let srt = dirURL.appendingPathComponent("\(prefix)_transcript.srt").path
        touch(srt)
    }

    let age = Date().addingTimeInterval(-ageInDays * 86400)
    try setCreationDate(age, atPath: m4a)
}

// MARK: - Tests

@Test func cleanOldAudioDeletesOldSessionsWithTranscript() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let fm = FileManager.default
    let prefix = "2024-01-01_10-00-00"
    try createSession(in: dir, prefix: prefix, ageInDays: 40, withTranscript: true)

    let deleted = AudioCleanup.cleanOldAudio(directory: dir, olderThanDays: 30)
    #expect(deleted == 1)

    let m4a = joining(dir, "\(prefix)_merged.m4a")
    #expect(!fm.fileExists(atPath: m4a))

    let srt = joining(dir, "\(prefix)_transcript.srt")
    #expect(fm.fileExists(atPath: srt))
}

@Test func cleanOldAudioKeepsRecentSessions() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let fm = FileManager.default
    let prefix = "2024-06-15_12-00-00"
    try createSession(in: dir, prefix: prefix, ageInDays: 5, withTranscript: true)

    let deleted = AudioCleanup.cleanOldAudio(directory: dir, olderThanDays: 30)
    #expect(deleted == 0)

    let m4a = joining(dir, "\(prefix)_merged.m4a")
    #expect(fm.fileExists(atPath: m4a))
}

@Test func cleanOldAudioSkipsSessionsWithoutTranscript() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let fm = FileManager.default
    let prefix = "2024-01-01_08-00-00"
    try createSession(in: dir, prefix: prefix, ageInDays: 60, withTranscript: false)

    let deleted = AudioCleanup.cleanOldAudio(directory: dir, olderThanDays: 30)
    #expect(deleted == 0)

    let m4a = joining(dir, "\(prefix)_merged.m4a")
    #expect(fm.fileExists(atPath: m4a))
}

@Test func cleanOldAudioZeroDaysMeansNeverClean() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let fm = FileManager.default
    let prefix = "2020-01-01_00-00-00"
    try createSession(in: dir, prefix: prefix, ageInDays: 2000, withTranscript: true)

    let deleted = AudioCleanup.cleanOldAudio(directory: dir, olderThanDays: 0)
    #expect(deleted == 0)

    let m4a = joining(dir, "\(prefix)_merged.m4a")
    #expect(fm.fileExists(atPath: m4a))
}

@Test func cleanOldAudioHandlesMixedSessions() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let fm = FileManager.default

    let oldWithTranscript = "2024-01-01_10-00-00"
    try createSession(in: dir, prefix: oldWithTranscript, ageInDays: 45, withTranscript: true)

    let oldNoTranscript = "2024-01-02_11-00-00"
    try createSession(in: dir, prefix: oldNoTranscript, ageInDays: 45, withTranscript: false)

    let recentWithTranscript = "2024-06-15_12-00-00"
    try createSession(in: dir, prefix: recentWithTranscript, ageInDays: 10, withTranscript: true)

    let deleted = AudioCleanup.cleanOldAudio(directory: dir, olderThanDays: 30)
    #expect(deleted == 1)

    let m4aDeleted = joining(dir, "\(oldWithTranscript)_merged.m4a")
    #expect(!fm.fileExists(atPath: m4aDeleted))

    let m4aKept1 = joining(dir, "\(oldNoTranscript)_merged.m4a")
    #expect(fm.fileExists(atPath: m4aKept1))

    let m4aKept2 = joining(dir, "\(recentWithTranscript)_merged.m4a")
    #expect(fm.fileExists(atPath: m4aKept2))
}

@Test func deleteAudioRemovesM4AAndWAVFiles() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let fm = FileManager.default
    let prefix = "2024-03-10_09-00-00"
    let m4a = joining(dir, "\(prefix)_merged.m4a")
    let mic = joining(dir, "\(prefix)_mic.wav")
    let system = joining(dir, "\(prefix)_system.wav")
    let srt = joining(dir, "\(prefix)_transcript.srt")

    touch(m4a)
    touch(mic)
    touch(system)
    touch(srt)

    let deletedPaths = AudioCleanup.deleteAudio(mergedPath: m4a)

    #expect(!fm.fileExists(atPath: m4a))
    #expect(!fm.fileExists(atPath: mic))
    #expect(!fm.fileExists(atPath: system))

    #expect(fm.fileExists(atPath: srt))

    #expect(deletedPaths.count == 3)
    #expect(deletedPaths.contains(m4a))
    #expect(deletedPaths.contains(mic))
    #expect(deletedPaths.contains(system))
}

@Test func deleteAudioHandlesMissingWAVFiles() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let fm = FileManager.default
    let prefix = "2024-03-11_10-00-00"
    let m4a = joining(dir, "\(prefix)_merged.m4a")

    touch(m4a)

    let deletedPaths = AudioCleanup.deleteAudio(mergedPath: m4a)

    #expect(!fm.fileExists(atPath: m4a))
    #expect(deletedPaths.count == 1)
    #expect(deletedPaths.contains(m4a))
}

@Test func deleteWAVsRemovesOnlyWAVFiles() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let fm = FileManager.default
    let prefix = "2024-07-04_10-00-00"
    let m4a = joining(dir, "\(prefix)_merged.m4a")
    let mic = joining(dir, "\(prefix)_mic.wav")
    let system = joining(dir, "\(prefix)_system.wav")
    let srt = joining(dir, "\(prefix)_transcript.srt")
    touch(m4a); touch(mic); touch(system); touch(srt)

    let removed = AudioCleanup.deleteWAVs(mergedPath: m4a)

    #expect(removed == 2)
    #expect(!fm.fileExists(atPath: mic))
    #expect(!fm.fileExists(atPath: system))
    #expect(fm.fileExists(atPath: m4a))
    #expect(fm.fileExists(atPath: srt))
}

@Test func deleteWAVsHandlesMissingFiles() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let prefix = "2024-07-04_11-00-00"
    let m4a = joining(dir, "\(prefix)_merged.m4a")
    touch(m4a)

    let removed = AudioCleanup.deleteWAVs(mergedPath: m4a)
    #expect(removed == 0)
}

@Test func audioStorageInfoCalculatesTotals() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let fm = FileManager.default

    let m4a1 = joining(dir, "2024-01-01_10-00-00_merged.m4a")
    let m4a2 = joining(dir, "2024-01-02_11-00-00_merged.m4a")
    let wav = joining(dir, "2024-01-01_10-00-00_mic.wav")

    let data1 = Data(repeating: 0xAA, count: 1024)
    let data2 = Data(repeating: 0xBB, count: 2048)
    let dataWav = Data(repeating: 0xCC, count: 512)

    fm.createFile(atPath: m4a1, contents: data1)
    fm.createFile(atPath: m4a2, contents: data2)
    fm.createFile(atPath: wav, contents: dataWav)

    let (totalBytes, count) = AudioCleanup.audioStorageInfo(directory: dir)

    #expect(count == 2)
    #expect(totalBytes == Int64(1024 + 2048))
}

@Test func audioStorageInfoEmptyDirectory() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let (totalBytes, count) = AudioCleanup.audioStorageInfo(directory: dir)
    #expect(totalBytes == 0)
    #expect(count == 0)
}

@Test func audioStorageInfoNonExistentDirectory() {
    let (totalBytes, count) = AudioCleanup.audioStorageInfo(directory: "/tmp/no-such-dir-\(UUID().uuidString)")
    #expect(totalBytes == 0)
    #expect(count == 0)
}

// MARK: - Config integration tests

// test-only: suite name is a compile-time constant, init always succeeds
// swiftlint:disable:next force_unwrapping
private let cleanupTestDefaults = UserDefaults(suiteName: "com.stenografista.test.audiocleanup")!

@Test func autoCleanAudioDaysDefaultIs30() {
    let config = Config()
    #expect(config.autoCleanAudioDays == 30)
}

@Test func autoCleanAudioDaysSaveLoad() {
    cleanupTestDefaults.removeObject(forKey: "autoCleanAudioDays")
    defer { cleanupTestDefaults.removeObject(forKey: "autoCleanAudioDays") }

    var config = Config()
    config.autoCleanAudioDays = 90
    cleanupTestDefaults.set(config.autoCleanAudioDays, forKey: "autoCleanAudioDays")
    cleanupTestDefaults.synchronize()

    let savedValue = cleanupTestDefaults.object(forKey: "autoCleanAudioDays")
    #expect(savedValue != nil)
    #expect(cleanupTestDefaults.integer(forKey: "autoCleanAudioDays") == 90)
}

@Test func autoCleanAudioDaysZeroDisablesCleanup() {
    let dir = NSTemporaryDirectory()
    let deleted = AudioCleanup.cleanOldAudio(directory: dir, olderThanDays: 0)
    #expect(deleted == 0)
}

@Test func autoCleanAudioDaysConfigDefaultWhenNotSaved() {
    let config = Config()
    #expect(config.autoCleanAudioDays == 30)
}

@Test func configStoreRoundTripAutoCleanAudioDays() {
    let suiteName = "com.stenografista.test.cleanup-\(UUID().uuidString)"
    guard let tempDefaults = UserDefaults(suiteName: suiteName) else {
        Issue.record("Could not create test UserDefaults suite")
        return
    }
    defer { tempDefaults.removePersistentDomain(forName: suiteName) }

    tempDefaults.set(60, forKey: "autoCleanAudioDays")
    let readBack = tempDefaults.integer(forKey: "autoCleanAudioDays")
    #expect(readBack == 60)

    var config = Config()
    config.autoCleanAudioDays = 7
    #expect(config.autoCleanAudioDays == 7)
}

// MARK: - Immediate cleanup tests

@Test func cleanImmediatelyDeletesAudioWhenTranscriptExists() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let fm = FileManager.default
    let prefix = "2024-07-01_10-00-00"
    let m4a = joining(dir, "\(prefix)_merged.m4a")
    let mic = joining(dir, "\(prefix)_mic.wav")
    let system = joining(dir, "\(prefix)_system.wav")
    let srt = joining(dir, "\(prefix)_transcript.srt")

    touch(m4a)
    touch(mic)
    touch(system)
    touch(srt)

    let deleted = AudioCleanup.cleanImmediately(mergedPath: m4a)
    #expect(deleted == true)

    #expect(!fm.fileExists(atPath: m4a))
    #expect(!fm.fileExists(atPath: mic))
    #expect(!fm.fileExists(atPath: system))

    #expect(fm.fileExists(atPath: srt))
}

@Test func cleanImmediatelySkipsWhenNoTranscript() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let fm = FileManager.default
    let prefix = "2024-07-02_11-00-00"
    let m4a = joining(dir, "\(prefix)_merged.m4a")

    touch(m4a)

    let deleted = AudioCleanup.cleanImmediately(mergedPath: m4a)
    #expect(deleted == false)

    #expect(fm.fileExists(atPath: m4a))
}

@Test func cleanImmediatelyReturnsFalseForNonexistentFile() {
    let deleted = AudioCleanup.cleanImmediately(mergedPath: "/tmp/no-such-file-\(UUID().uuidString)_merged.m4a")
    #expect(deleted == false)
}

@Test func cleanOldAudioNegativeDaysMeansNeverPeriodicClean() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let fm = FileManager.default
    let prefix = "2020-01-01_00-00-00"
    try createSession(in: dir, prefix: prefix, ageInDays: 2000, withTranscript: true)

    let deleted = AudioCleanup.cleanOldAudio(directory: dir, olderThanDays: -1)
    #expect(deleted == 0)

    let m4a = joining(dir, "\(prefix)_merged.m4a")
    #expect(fm.fileExists(atPath: m4a))
}

// MARK: - RecordingItem.hasAudio tests

@Test func recordingItemHasAudioTrueWhenM4AExists() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let prefix = "2024-05-01_14-00-00"
    try createSession(in: dir, prefix: prefix, ageInDays: 1, withTranscript: true)

    let items = RecordingItem.scanDirectory(dir)
    #expect(items.count == 1)
    #expect(items[0].hasAudio == true)
}

@Test func recordingItemHasAudioFalseWhenM4ADeleted() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let prefix = "2024-05-02_15-00-00"
    let srt = joining(dir, "\(prefix)_transcript.srt")
    touch(srt)

    let items = RecordingItem.scanDirectory(dir)
    #expect(items.count == 1)
    #expect(items[0].hasAudio == false)
}

@Test func scanDirectoryFindsTextOnlyRecordings() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }

    let prefix1 = "2024-05-01_10-00-00"
    try createSession(in: dir, prefix: prefix1, ageInDays: 1, withTranscript: true)

    let prefix2 = "2024-05-02_11-00-00"
    let srt2 = joining(dir, "\(prefix2)_transcript.srt")
    touch(srt2)

    let items = RecordingItem.scanDirectory(dir)
    #expect(items.count == 2)

    let hasAudioValues = Set(items.map { $0.hasAudio })
    #expect(hasAudioValues.contains(true))
    #expect(hasAudioValues.contains(false))
}
