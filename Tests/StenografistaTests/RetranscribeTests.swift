import Foundation
@testable import Stenografista
import Testing

private func makeTmpDir() -> String {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("retranscribe-test-\(UUID().uuidString)").path
    // swiftlint:disable:next force_try
    try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
}

private func cleanup(_ dir: String) {
    try? FileManager.default.removeItem(atPath: dir)
}

@Test func retranscribe_clearSpeakers_wipesLabelsKeepsEverythingElse() throws {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }
    let merged = URL(fileURLWithPath: tmpDir).appendingPathComponent("2026-08-05_10-00-00_merged.m4a").path
    let metaPath = PathUtils.metaPath(for: merged)

    var meta = RecordingMetadata(createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    meta.title = "My call"
    meta.titleEditedByUser = true
    meta.stt = RecordingMetadata.STTSettings(model: "whisper-large-turbo", language: "ru")
    meta.speakers = ["S1": RecordingMetadata.SpeakerMeta(registryId: UUID(), embedding: [0.1, 0.2])]
    try RecordingMetadataStore.save(meta, to: metaPath)

    RecordingMetadataStore.clearSpeakers(at: metaPath)

    let reloaded = try #require(RecordingMetadataStore.load(from: metaPath))
    #expect(reloaded.speakers == nil || reloaded.speakers?.isEmpty == true)
    #expect(reloaded.title == "My call")
    #expect(reloaded.titleEditedByUser == true)
    #expect(reloaded.stt?.model == "whisper-large-turbo")
}

@Test func retranscribe_setSTTSettings_recordsUsedModel() throws {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }
    let merged = URL(fileURLWithPath: tmpDir).appendingPathComponent("2026-08-05_11-00-00_merged.m4a").path
    let metaPath = PathUtils.metaPath(for: merged)

    var meta = RecordingMetadata(createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    meta.stt = RecordingMetadata.STTSettings(model: "whisper-small", language: "ru")
    meta.summary = RecordingMetadata.SummarySettings(model: "some-model", language: "ru", customPrompt: nil)
    try RecordingMetadataStore.save(meta, to: metaPath)

    RecordingMetadataStore.setSTTSettings(
        RecordingMetadata.STTSettings(model: "gigaam-v3", language: "ru"), at: metaPath)

    let reloaded = try #require(RecordingMetadataStore.load(from: metaPath))
    #expect(reloaded.stt?.model == "gigaam-v3")
    #expect(reloaded.stt?.language == "ru")
    #expect(reloaded.summary?.model == "some-model")
}
