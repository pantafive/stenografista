import AppKit
import Foundation
@testable import Stenografista
import Testing

private final class Library {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lock-" + UUID().uuidString)
    let recording: String
    let neighbour: String

    init() throws {
        recording = folder.appendingPathComponent("2024-01-01_10-00-00_merged.m4a").path
        neighbour = folder.appendingPathComponent("2024-01-01_10-00-01_merged.m4a").path
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for path in [recording, neighbour] {
            for file in AudioCleanup.audioPaths(mergedPath: path) + [PathUtils.transcriptPath(for: path)] {
                try Data("content".utf8).write(to: URL(fileURLWithPath: file))
            }
            RecordingMetadataStore.saveUserTitle("Planning", to: PathUtils.metaPath(for: path))
            try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_704_103_200)], ofItemAtPath: path)
        }
    }

    deinit {
        try? allow(0o700)
        try? FileManager.default.removeItem(at: folder)
    }

    var files: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    var item: RecordingItem? { RecordingItem.scanDirectory(folder.path).first { $0.mergedPath == recording } }

    func hasAudio(_ mergedPath: String) -> Bool {
        AudioCleanup.audioPaths(mergedPath: mergedPath).allSatisfy(FileManager.default.fileExists(atPath:))
    }

    var tracks: [String] { files.filter { $0.hasPrefix("2024-01-01_10-00-00_") && $0.hasSuffix(".wav") } }

    func mergeRealTracks() async throws {
        let paths = ["mic", "system"].map { PathUtils.derivedPath(from: recording, suffix: $0, ext: "wav") }
        for path in paths {
            let writer = WAVWriter()
            try writer.start(at: path, sampleRate: 48_000, channels: 1, bitsPerSample: 16)
            try writer.write(Data(count: 96_000))
            try writer.stop()
        }
        try FileManager.default.removeItem(atPath: recording)
        try await AudioMerger().merge(micPath: paths[0], systemPath: paths[1], outputPath: recording)
    }

    func cleanUp() -> Int { AudioCleanup.cleanOldAudio(directory: folder.path, olderThanDays: 30) }

    func allow(_ permissions: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: folder.path)
    }
}

@Suite("Locked recording", .timeLimit(.minutes(1)))
struct RecordingLockTests {
    @Test func automaticDeletionKeepsTheAudioUntilTheRecordingIsUnlocked() async throws {
        let library = try Library()
        try RecordingFiles.setLocked(true, library.recording)

        #expect(library.cleanUp() == 1)
        #expect(!AudioCleanup.cleanImmediately(mergedPath: library.recording))
        #expect(await AudioCleanup.deleteWAVs(mergedPath: library.recording) == 0)
        #expect(library.hasAudio(library.recording))
        #expect(!FileManager.default.fileExists(atPath: library.neighbour))

        try RecordingFiles.setLocked(false, library.recording)
        #expect(library.cleanUp() == 1)
        #expect(!FileManager.default.fileExists(atPath: library.recording))
    }

    @Test func aRecordingLockedWhileAutomaticDeletionRunsKeepsItsAudio() async throws {
        let library = try Library()
        AudioCleanup.deleteAudio(mergedPath: library.neighbour)
        let (folder, started) = (library.folder.path, DispatchSemaphore(value: 0))
        let cleaning = try RecordingFiles.lock.withLock {
            let cleaning = Task.detached {
                started.signal()
                return AudioCleanup.cleanOldAudio(directory: folder, olderThanDays: 30)
            }
            started.wait()
            Thread.sleep(forTimeInterval: 0.2)
            try RecordingFiles.setLocked(true, library.recording)
            return cleaning
        }

        #expect(await cleaning.value == 0)
        #expect(library.hasAudio(library.recording))
    }

    @Test func deletionByHandLeavesEveryFileAlone() throws {
        let library = try Library()
        try RecordingFiles.setLocked(true, library.recording)
        let before = library.files

        let change = ReversibleChange.record(registry: nil) {
            $0.deleteAudio(library.recording)
            $0.deleteRecording(library.recording, pipeline: nil)
        }

        #expect(change.isEmpty)
        #expect(library.files == before)
        #expect(!RecordingFiles.isDeleted(library.recording))
    }

    @Test func theLockOutlivesEverySaveOfTheDetailsAlsoByAnOlderVersion() throws {
        let library = try Library()
        try RecordingFiles.setLocked(true, library.recording)
        let details = PathUtils.metaPath(for: library.recording)

        RecordingMetadataStore.saveUserTitle("Renamed", to: details)
        RecordingMetadataStore.clearSpeakers(at: details)
        #expect(library.item?.isLocked == true)
        #expect(library.item?.title == "Renamed")

        try "createdAt: 2024-01-01T10:00:00Z\ntitle: Written by 1.33.4\n".write(toFile: details, atomically: true, encoding: .utf8)
        #expect(library.item?.isLocked == true)
    }

    @Test func aDamagedDetailsFileDoesNotUnlock() throws {
        let library = try Library()
        try RecordingFiles.setLocked(true, library.recording)
        try Data([0xFF, 0x00, 0xFE]).write(to: URL(fileURLWithPath: PathUtils.metaPath(for: library.recording)))

        #expect(library.cleanUp() == 1)
        #expect(library.hasAudio(library.recording))
        #expect(library.item?.isLocked == true)
    }

    @Test func audioStaysWhenItIsUnclearWhetherTheRecordingIsLocked() throws {
        let library = try Library()
        let listsNamesOnly = 0o400
        try library.allow(listsNamesOnly)

        #expect(RecordingFiles.isLocked(library.recording))
        var isRemoved = false
        RecordingFiles.unlessLocked(library.recording) { isRemoved = true }
        #expect(!isRemoved)
    }

    @Test func aLockThatCouldNotBeSavedIsNotShown() throws {
        let library = try Library()
        let readOnly = 0o500
        try library.allow(readOnly)

        #expect(throws: (any Error).self) { try RecordingFiles.setLocked(true, library.recording) }
        #expect(library.item?.isLocked == false)
        #expect(!RecordingFiles.isLocked(library.recording))
    }

    @Test func aLockThatCouldNotBeRemovedStays() throws {
        let library = try Library()
        try RecordingFiles.setLocked(true, library.recording)
        try library.allow(0o500)

        #expect(throws: (any Error).self) { try RecordingFiles.setLocked(false, library.recording) }
        #expect(library.item?.isLocked == true)
    }

    @Test(arguments: [true, false]) func sourceTracksGoAfterTheTranscriptOnlyIfTheMergedFilePlays(isPlayable: Bool) async throws {
        let library = try Library()
        if isPlayable { try await library.mergeRealTracks() }
        try RecordingFiles.setLocked(true, library.recording)
        let app = App(config: Config(outputDirectory: library.folder.path), micMonitor: MockMicMonitor(), factory: MockRecordingFactory(),
                      pipeline: nil, errorReporter: MockErrorReporter())
        let pipeline = MockPostRecordingPipeline()
        app.wirePipelineCallbacks(pipeline)

        pipeline.onTranscriptionSucceeded?(library.recording)
        let deadline = Date().addingTimeInterval(isPlayable ? 20 : 0.5)
        while !library.tracks.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }

        #expect(library.tracks.count == (isPlayable ? 0 : 2))
        #expect(FileManager.default.fileExists(atPath: library.recording))
        withExtendedLifetime(app) { /* keeps the callbacks alive */ }
    }

    @Test func deletingARecordingLeavesALockedOneWhoseNameBeginsTheSame() throws {
        let library = try Library()
        let part = library.folder.appendingPathComponent("2024-01-01_10-00-00_part2_merged.m4a").path
        for file in [part, PathUtils.transcriptPath(for: part)] { try Data("content".utf8).write(to: URL(fileURLWithPath: file)) }
        try RecordingFiles.setLocked(true, part)
        let before = library.files

        let change = ReversibleChange.record(registry: nil) { $0.deleteRecording(library.recording, pipeline: nil) }
        let left = library.files
        _ = change.revert(registry: nil)

        #expect(left.filter { $0.hasPrefix("2024-01-01_10-00-00_") }
            == ["locked", "merged.m4a", "transcript.srt"].map { "2024-01-01_10-00-00_part2_" + $0 })
        #expect(library.files == before)
        try RecordingFiles.setLocked(false, part)
        #expect(!RecordingFiles.isLocked(part))
    }

    @Test func unlockingWhatIsNotLockedIsNoError() throws {
        let library = try Library()
        try RecordingFiles.setLocked(false, library.recording)
        #expect(!RecordingFiles.isLocked(library.recording))
    }

    @MainActor @Test func aRowIsDrawnWithoutReadingTheDisk() throws {
        let library = try Library()
        try RecordingFiles.setLocked(true, library.recording)
        let item = try #require(library.item)
        try FileManager.default.removeItem(at: library.folder)

        let cell = RecordingCellView()
        cell.configure(with: item, state: .done)

        #expect(cell.accessibilityLabel()?.hasPrefix("Planning, Locked, ") == true)
    }

    @Test func infoNoLongerAnnouncesADeletion() throws {
        let library = try Library()
        try RecordingFiles.setLocked(true, library.recording)
        let item = try #require(library.item)

        let rows = RecordingManagerWindow.infoRows(item: item, metadata: nil, speakers: nil, retentionDays: 30)

        #expect(rows.first { $0.label == "Audio" }?.value == "Kept")
    }

    @MainActor @Test func rowNamesTheLockForVoiceOver() throws {
        let library = try Library()
        let cell = RecordingCellView()
        cell.configure(with: try #require(library.item), state: .done)
        #expect(cell.accessibilityLabel()?.contains("Locked") == false)

        try RecordingFiles.setLocked(true, library.recording)
        cell.configure(with: try #require(library.item), state: .done)
        #expect(cell.accessibilityLabel()?.hasPrefix("Planning, Locked, ") == true)
    }

    @MainActor @Test func messageOffersOnlyToUnlock() throws {
        let library = try Library()

        let alert = RecordingManagerWindow.lockedAlert(for: try #require(library.item))

        #expect(alert.messageText == "\u{201C}Planning\u{201D} is locked")
        #expect(alert.buttons.map(\.title) == ["OK", "Unlock"])
    }
}
