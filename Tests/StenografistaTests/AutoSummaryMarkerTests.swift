import Foundation
@testable import Stenografista
import Testing

private func makeTmpDir() -> String {
    let dir = NSTemporaryDirectory() + "auto-summary-\(UUID().uuidString)"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
}

enum AutoSummaryMarker: Sendable { case noMetadata, on, off }

private func makeTranscribedRecording(in dir: String, marker: AutoSummaryMarker) throws -> String {
    let mergedPath = dir + "/2025-01-15_14-30-00_merged.m4a"
    FileManager.default.createFile(atPath: mergedPath, contents: Data())
    try "1\n00:00:00,000 --> 00:00:01,000\nHello\n".write(
        toFile: PathUtils.transcriptPath(for: mergedPath), atomically: true, encoding: .utf8)
    if marker != .noMetadata {
        var meta = RecordingMetadata()
        meta.autoSummary = marker == .on
        try RecordingMetadataStore.save(meta, to: PathUtils.metaPath(for: mergedPath))
    }
    return mergedPath
}

@Test func autoSummaryMarker_roundTripsOnlyWhenOff() throws {
    var meta = RecordingMetadata()
    #expect(!meta.toYAML().contains("autoSummary"))
    meta.autoSummary = false
    let parsed = try #require(RecordingMetadata.parse(yaml: meta.toYAML()))
    #expect(parsed.autoSummary == false)
}

@Test func autoSummaryMarker_legacyMetadataDefaultsOn() throws {
    let parsed = try #require(RecordingMetadata.parse(yaml: "createdAt: 2025-01-15T14:30:00Z\n"))
    #expect(parsed.autoSummary == true)
}

@Test func autoSummaryMarker_summarySettingsMakeRecordingNormal() throws {
    let dir = makeTmpDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let mergedPath = try makeTranscribedRecording(in: dir, marker: .off)
    let metaPath = PathUtils.metaPath(for: mergedPath)
    RecordingMetadataStore.setSummarySettings(
        RecordingMetadata.SummarySettings(model: Config.defaultSummaryModel, language: nil, customPrompt: nil), at: metaPath)
    #expect(RecordingMetadataStore.load(from: metaPath)?.autoSummary == true)
}

@Test func watcher_skipsRecordingMadeWithSummariesOff() throws {
    let dir = makeTmpDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let mergedPath = try makeTranscribedRecording(in: dir, marker: .off)
    let watcher = OutputDirectoryWatcher(outputDirectory: dir, minFileAge: 0)
    #expect(watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true) == nil)
    #expect(watcher.countPendingFiles(transcriptionEnabled: true, summaryEnabled: true) == 0)

    try "A short summary.".write(toFile: PathUtils.summaryPath(for: mergedPath), atomically: true, encoding: .utf8)
    #expect(watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true) == nil)
}

@Test(arguments: [AutoSummaryMarker.on, .noMetadata])
func watcher_summarizesNormalAndLegacyRecordings(marker: AutoSummaryMarker) throws {
    let dir = makeTmpDir()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let mergedPath = try makeTranscribedRecording(in: dir, marker: marker)
    let watcher = OutputDirectoryWatcher(outputDirectory: dir, minFileAge: 0)
    #expect(watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true)
        == .summarize(mergedPath: mergedPath, srtPath: PathUtils.transcriptPath(for: mergedPath)))
}
