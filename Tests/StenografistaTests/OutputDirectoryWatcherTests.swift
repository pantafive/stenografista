import Foundation
@testable import Stenografista
import Testing

// MARK: - OutputDirectoryWatcher Tests

@Test func scanOnce_noFiles_returnsNil() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 0)

    #expect(watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true) == nil)
}

@Test func scanOnce_mergedWithoutTranscript_returnsTranscribe() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_merged.m4a").path
    FileManager.default.createFile(atPath: mergedPath, contents: Data())

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 0)

    let result = watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true)
    #expect(result == .transcribe(mergedPath: mergedPath))
}

@Test func scanOnce_transcriptExists_noSummary_returnsSummarize() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_merged.m4a").path
    let srtPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_transcript.srt").path

    FileManager.default.createFile(atPath: mergedPath, contents: Data())
    FileManager.default.createFile(atPath: srtPath, contents: Data())

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 0)

    let result = watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true)
    #expect(result == .summarize(mergedPath: mergedPath, srtPath: srtPath))
}

@Test func scanOnce_bothExist_returnsNil() throws {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_merged.m4a").path
    let srtPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_transcript.srt").path
    let summaryPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_summary.md").path

    FileManager.default.createFile(atPath: mergedPath, contents: Data())
    FileManager.default.createFile(atPath: srtPath, contents: Data())
    FileManager.default.createFile(atPath: summaryPath, contents: Data())
    let metaPath = PathUtils.metaPath(for: mergedPath)
    var meta = RecordingMetadata()
    meta.title = "Test Title"
    try RecordingMetadataStore.save(meta, to: metaPath)

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 0)

    #expect(watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true) == nil)
}

@Test func scanOnce_transcriptionDisabled_skipsTranscript() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_merged.m4a").path
    FileManager.default.createFile(atPath: mergedPath, contents: Data())

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 0)

    #expect(watcher.scanOnce(transcriptionEnabled: false, summaryEnabled: true) == nil)
}

@Test func scanOnce_summaryDisabled_skipsSummary() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_merged.m4a").path
    let srtPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_transcript.srt").path

    FileManager.default.createFile(atPath: mergedPath, contents: Data())
    FileManager.default.createFile(atPath: srtPath, contents: Data())

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 0)

    #expect(watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: false) == nil)
}

@Test func scanOnce_recentFile_skipped() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_merged.m4a").path
    FileManager.default.createFile(atPath: mergedPath, contents: Data())

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 60.0)

    #expect(watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true) == nil)
}

@Test func scanOnce_multipleFiles_returnsFirst() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let merged1 = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-00-00_merged.m4a").path
    let merged2 = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_15-00-00_merged.m4a").path

    FileManager.default.createFile(atPath: merged1, contents: Data())
    FileManager.default.createFile(atPath: merged2, contents: Data())

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 0)

    let result = watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: false)
    #expect(result == .transcribe(mergedPath: merged1))
}

@Test func scanOnce_firstComplete_returnsSecond() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let merged1 = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-00-00_merged.m4a").path
    let srt1 = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-00-00_transcript.srt").path
    let merged2 = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_15-00-00_merged.m4a").path

    FileManager.default.createFile(atPath: merged1, contents: Data())
    FileManager.default.createFile(atPath: srt1, contents: Data())
    FileManager.default.createFile(atPath: merged2, contents: Data())

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 0)

    let result = watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: false)
    #expect(result == .transcribe(mergedPath: merged2))
}

@Test func scanOnce_olderFileSummarizable_newerFileNeedsTranscript_returnsTranscribe() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let merged1 = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-00-00_merged.m4a").path
    let srt1    = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-00-00_transcript.srt").path

    let merged2 = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_15-00-00_merged.m4a").path

    FileManager.default.createFile(atPath: merged1, contents: Data())
    FileManager.default.createFile(atPath: srt1, contents: Data())
    FileManager.default.createFile(atPath: merged2, contents: Data())

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 0)

    let result = watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true)
    #expect(result == .transcribe(mergedPath: merged2))
}

@Test func scanOnce_allTranscribed_returnsSummarize() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let merged1   = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-00-00_merged.m4a").path
    let srt1      = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-00-00_transcript.srt").path
    let summary1  = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-00-00_summary.md").path

    let merged2   = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_15-00-00_merged.m4a").path
    let srt2      = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_15-00-00_transcript.srt").path

    FileManager.default.createFile(atPath: merged1, contents: Data())
    FileManager.default.createFile(atPath: srt1, contents: Data())
    FileManager.default.createFile(atPath: summary1, contents: Data())
    FileManager.default.createFile(atPath: merged2, contents: Data())
    FileManager.default.createFile(atPath: srt2, contents: Data())

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 0)

    let result = watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true)
    #expect(result == .summarize(mergedPath: merged2, srtPath: srt2))
}

// MARK: - Re-merge (WAV pair without M4A)

@Test func scanOnce_wavPairWithoutM4A_returnsMerge() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let micPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_mic.wav").path
    let systemPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_system.wav").path

    FileManager.default.createFile(atPath: micPath, contents: Data())
    FileManager.default.createFile(atPath: systemPath, contents: Data())

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 0)
    let result = watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true)

    let expectedOutput = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_merged.m4a").path
    #expect(result == .merge(micPath: micPath, systemPath: systemPath, outputPath: expectedOutput))
}

@Test func scanOnce_wavPairWithM4A_skipsMerge() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let micPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_mic.wav").path
    let systemPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_system.wav").path
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_merged.m4a").path

    FileManager.default.createFile(atPath: micPath, contents: Data())
    FileManager.default.createFile(atPath: systemPath, contents: Data())
    FileManager.default.createFile(atPath: mergedPath, contents: Data())

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 0)
    let result = watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true)

    #expect(result == .transcribe(mergedPath: mergedPath))
}

@Test func scanOnce_mergeTakesPriorityOverTranscription() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let merged1 = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-00-00_merged.m4a").path
    FileManager.default.createFile(atPath: merged1, contents: Data())

    let micPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_15-00-00_mic.wav").path
    let systemPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_15-00-00_system.wav").path
    FileManager.default.createFile(atPath: micPath, contents: Data())
    FileManager.default.createFile(atPath: systemPath, contents: Data())

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 0)
    let result = watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true)

    let expectedOutput = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_15-00-00_merged.m4a").path
    #expect(result == .merge(micPath: micPath, systemPath: systemPath, outputPath: expectedOutput))
}

@Test func scanOnce_recentWavFiles_skipped() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let micPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_mic.wav").path
    FileManager.default.createFile(atPath: micPath, contents: Data())

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 60.0)
    let result = watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true)

    #expect(result == nil)
}

// MARK: - RecordingMetadata YAML Tests

@Test func metadataYAML_roundTrip() throws {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }
    let path = URL(fileURLWithPath: tmpDir).appendingPathComponent("test_meta.yaml").path

    var meta = RecordingMetadata(
        sourceApp: RecordingMetadata.SourceApp(bundleID: "org.telegram.desktop", name: "Telegram"),
        createdAt: Date(timeIntervalSince1970: 1710000000)
    )
    meta.title = "Release Planning Call"
    meta.titleEditedByUser = true
    meta.stt = RecordingMetadata.STTSettings(model: "whisper-large-turbo", language: "ru")
    meta.summary = RecordingMetadata.SummarySettings(
        model: "mlx-community/Qwen3.5-2B-MLX-4bit", language: "ru",
        customPrompt: "Focus on action items.\nKeep it terse."
    )

    try RecordingMetadataStore.save(meta, to: path)
    let loaded = RecordingMetadataStore.load(from: path)

    #expect(loaded != nil)
    #expect(loaded?.sourceApp?.bundleID == "org.telegram.desktop")
    #expect(loaded?.sourceApp?.name == "Telegram")
    #expect(loaded?.title == "Release Planning Call")
    #expect(loaded?.titleEditedByUser == true)
    #expect(loaded?.stt?.model == "whisper-large-turbo")
    #expect(loaded?.stt?.language == "ru")
    #expect(loaded?.summary?.model == "mlx-community/Qwen3.5-2B-MLX-4bit")
    #expect(loaded?.summary?.language == "ru")
    #expect(loaded?.summary?.customPrompt == "Focus on action items.\nKeep it terse.")
}

@Test func metadataYAML_specialCharacters() throws {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }
    let path = URL(fileURLWithPath: tmpDir).appendingPathComponent("test_meta.yaml").path

    var meta = RecordingMetadata()
    meta.title = "Call: \"important\" meeting #1"

    try RecordingMetadataStore.save(meta, to: path)
    let loaded = RecordingMetadataStore.load(from: path)

    #expect(loaded?.title == "Call: \"important\" meeting #1")
}

@Test func metadataYAML_minimalFile() throws {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }
    let path = URL(fileURLWithPath: tmpDir).appendingPathComponent("test_meta.yaml").path

    let meta = RecordingMetadata()
    try RecordingMetadataStore.save(meta, to: path)
    let loaded = RecordingMetadataStore.load(from: path)

    #expect(loaded != nil)
    #expect(loaded?.sourceApp == nil)
    #expect(loaded?.title == nil)
    #expect(loaded?.titleEditedByUser == false)
    #expect(loaded?.stt == nil)
    #expect(loaded?.summary == nil)
}

@Test func metadataYAML_emptyFile_returnsNil() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }
    let path = URL(fileURLWithPath: tmpDir).appendingPathComponent("test_meta.yaml").path
    FileManager.default.createFile(atPath: path, contents: Data())

    let loaded = RecordingMetadataStore.load(from: path)
    #expect(loaded == nil)
}

// MARK: - Helpers

@Test func scanOnce_summaryDisabled_noTitleWork() throws {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_merged.m4a").path
    FileManager.default.createFile(atPath: mergedPath, contents: Data())
    FileManager.default.createFile(atPath: PathUtils.transcriptPath(for: mergedPath), contents: Data())
    try "A short summary.".write(toFile: PathUtils.summaryPath(for: mergedPath), atomically: true, encoding: .utf8)

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 0)
    #expect(watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: false) == nil)
    #expect(watcher.countPendingFiles(transcriptionEnabled: true, summaryEnabled: false) == 0)
}

private func makeTmpDir() -> String {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("watcher-test-\(UUID().uuidString)").path
    // swiftlint:disable:next force_try
    try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
}

private func cleanup(_ dir: String) {
    try? FileManager.default.removeItem(atPath: dir)
}

@Test func scanOnce_youngFileSkippedUnlessReady() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_merged.m4a").path
    FileManager.default.createFile(atPath: mergedPath, contents: Data())

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 600)

    #expect(watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true) == nil)
    #expect(watcher.countPendingFiles(transcriptionEnabled: true, summaryEnabled: true) == 0)
    let ready: Set<String> = [mergedPath]
    #expect(watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true, readyPaths: ready)
        == .transcribe(mergedPath: mergedPath))
    #expect(watcher.countPendingFiles(transcriptionEnabled: true, summaryEnabled: true, readyPaths: ready) == 1)
}

@Test func scanOnce_titleOnlyForNonEmptySummary() throws {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("2025-01-15_14-30-00_merged.m4a").path
    let srtPath = PathUtils.transcriptPath(for: mergedPath)
    let summaryPath = PathUtils.summaryPath(for: mergedPath)
    FileManager.default.createFile(atPath: mergedPath, contents: Data())
    FileManager.default.createFile(atPath: srtPath, contents: Data())
    FileManager.default.createFile(atPath: summaryPath, contents: Data("\n".utf8))

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 0)
    #expect(watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true) == nil)
    #expect(watcher.countPendingFiles(transcriptionEnabled: true, summaryEnabled: true) == 0)

    try "A short summary.".write(toFile: summaryPath, atomically: true, encoding: .utf8)
    #expect(watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true)
        == .generateTitle(mergedPath: mergedPath, summaryPath: summaryPath))
}
