import AVFoundation
import Foundation
@testable import Stenografista
import Testing

private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("import-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func writeSineWAV(to url: URL, seconds: Double = 2) throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let frames = AVAudioFrameCount(44100 * seconds)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    let channels = try #require(buffer.floatChannelData)
    for i in 0..<Int(frames) {
        let v = 0.3 * sin(2 * Float.pi * 440 * Float(i) / 44100)
        channels[0][i] = v
        channels[1][i] = v
    }
    try file.write(from: buffer)
}

private func importFile(_ url: URL, into directory: String) async -> MediaImportCoordinator.Outcome {
    await withCheckedContinuation { continuation in
        MediaImportCoordinator().importFiles([url], into: directory) { continuation.resume(returning: $0) }
    }
}

// MARK: - Rules

@Test func duplicateMatchesHashAndSizeOfAnExistingRecordingOnly() {
    let info = RecordingMetadata.ImportInfo(originalFilename: "a.m4a", sourceBytes: 100, sha256: "abc", importedAt: Date())
    let live = (mergedPath: "/r/1_merged.m4a", info: Optional(info), exists: true)
    let orphan = (mergedPath: "/r/2_merged.m4a", info: Optional(info), exists: false)
    #expect(ImportRules.duplicate(sha256: "abc", bytes: 100, among: [live]) == "/r/1_merged.m4a")
    #expect(ImportRules.duplicate(sha256: "abc", bytes: 101, among: [live]) == nil)
    #expect(ImportRules.duplicate(sha256: "abd", bytes: 100, among: [live]) == nil)
    #expect(ImportRules.duplicate(sha256: "abc", bytes: 100, among: [orphan]) == nil)
}

@Test func recordingNameUsesAPlausibleCreationDateAndStepsPastTakenOnes() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let created = try #require(calendar.date(from: DateComponents(year: 2025, month: 3, day: 4, hour: 10, minute: 20, second: 30)))
    let now = created.addingTimeInterval(86_400 * 100)
    #expect(ImportRules.timestampPrefix(creationDate: created, now: now) { _ in false } == "2025-03-04_10-20-30")
    #expect(ImportRules.timestampPrefix(creationDate: created, now: now) { $0 == "2025-03-04_10-20-30" }
        == "2025-03-04_10-20-31")
    let future = now.addingTimeInterval(86_400)
    let nowPrefix = ImportRules.timestampPrefix(creationDate: nil, now: now) { _ in false }
    #expect(ImportRules.timestampPrefix(creationDate: future, now: now) { _ in false } == nowPrefix)
    #expect(ImportRules.timestampPrefix(creationDate: Date(timeIntervalSince1970: 0), now: now) { _ in false } == nowPrefix)
}

@Test func aacRateIsTheLargestSupportedNotAboveTheSource() {
    #expect(ImportRules.aacSampleRate(forSource: 44100) == 44100)
    #expect(ImportRules.aacSampleRate(forSource: 96000) == 48000)
    #expect(ImportRules.aacSampleRate(forSource: 22000) == 16000)
    #expect(ImportRules.aacSampleRate(forSource: 4000) == 8000)
}

@Test func staleStagingFoldersAreRemovedAndNothingElse() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let staging = dir.appendingPathComponent(".import-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    let keep = dir.appendingPathComponent("2025-01-01_00-00-00_meta.yaml")
    try "createdAt: 2025-01-01T00:00:00Z\n".write(to: keep, atomically: true, encoding: .utf8)

    MediaImportCoordinator.removeStaleStaging(in: dir.path)
    #expect(!FileManager.default.fileExists(atPath: staging.path))
    #expect(FileManager.default.fileExists(atPath: keep.path))
}

// MARK: - Metadata

@Test func recordingScanClassifiesTranscriptOnlyImportsWithoutOriginalFilename() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let imported = "2026-11-24_10-00-00"
    let recorded = "2026-11-24_11-00-00"
    for id in [imported, recorded] {
        try "".write(to: dir.appendingPathComponent("\(id)_transcript.srt"), atomically: true, encoding: .utf8)
    }
    var meta = RecordingMetadata()
    meta.source = "import"
    try RecordingMetadataStore.save(meta, to: dir.appendingPathComponent("\(imported)_meta.yaml").path)

    let items = RecordingItem.scanDirectory(dir.path)
    let item = try #require(items.first { $0.timestampString == imported })
    #expect(item.isImported)
    #expect(item.importedFilename == nil)
    #expect(!item.hasAudio)
    #expect(items.filter(\.isImported).map(\.timestampString) == [imported])
}

@Test func importBlockRoundTripsAndSurvivesLaterSaves() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent("x_meta.yaml").path
    var meta = RecordingMetadata(createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    meta.source = "import"
    meta.importInfo = .init(originalFilename: "Webinar: part 1.mp4", sourceBytes: 123_456_789,
                            sha256: String(repeating: "ab", count: 32), importedAt: Date(timeIntervalSince1970: 1_800_000_000))
    try RecordingMetadataStore.save(meta, to: path)
    RecordingMetadataStore.saveUserTitle("Renamed", to: path)

    let loaded = try #require(RecordingMetadataStore.load(from: path))
    #expect(loaded.isImported)
    #expect(loaded.importInfo == meta.importInfo)
    #expect(loaded.sourceApp == nil)
    #expect(loaded.title == "Renamed")
}

// MARK: - End to end (no models)

@Test(.timeLimit(.minutes(1))) func importingAWavProducesAMonoM4AAndRefusesTheSameFileTwice() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("source-\(UUID().uuidString).wav")
    try writeSineWAV(to: source)
    let recordings = dir.appendingPathComponent("recordings")
    try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)

    let pipeline = MockPostRecordingPipeline()
    let app = App(
        config: Config(outputDirectory: recordings.path, summaryEnabled: false),
        micMonitor: MockMicMonitor(),
        factory: MockRecordingFactory(),
        pipeline: pipeline
    )
    let id = try await app.importMediaFile(at: source)
    let mergedPath = recordings.appendingPathComponent("\(id)_merged.m4a").path
    #expect(pipeline.transcribedPaths == [mergedPath])
    #expect(FileManager.default.fileExists(atPath: source.path))
    let asset = AVURLAsset(url: URL(fileURLWithPath: mergedPath))
    let tracks = try await asset.loadTracks(withMediaType: .audio)
    #expect(tracks.count == 1)
    let description = try #require(try await tracks[0].load(.formatDescriptions).first)
    let asbd = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee)
    #expect(asbd.mChannelsPerFrame == 1)
    #expect(asbd.mSampleRate == 44100)
    let duration = try await asset.load(.duration).seconds
    #expect(abs(duration - 2) < 0.1, "duration \(duration)")

    let meta = try #require(RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath)))
    #expect(meta.isImported)
    #expect(meta.importInfo?.originalFilename == source.lastPathComponent)
    #expect(meta.title == nil)

    #expect(try await app.importMediaForTranscription(at: source) == id)
    #expect(pipeline.transcribedPaths == [mergedPath])

    let again = await importFile(source, into: recordings.path)
    guard case .duplicate = again else {
        Issue.record("expected a duplicate refusal, got \(again)")
        return
    }
    try writeSineWAV(to: source, seconds: 1)
    let replacementID = try await app.importMediaForTranscription(at: source)
    #expect(replacementID != id)
    #expect(pipeline.transcribedPaths.count == 2)
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: recordings.path).filter { $0.hasPrefix(".import-") }
    #expect(leftovers.isEmpty)
}

@Test(.timeLimit(.minutes(1))) func importingABigFileDoesNotKeepItInMemory() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("source.wav")
    try writeSineWAV(to: source, seconds: 0.2)
    let size = 256 << 20
    let handle = try FileHandle(forWritingTo: source)
    // Extends the file without using disk space
    try handle.truncate(atOffset: UInt64(size))
    try handle.close()

    let (outcome, growth) = await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
            let before = ModelRecommendation.Memory.ownFootprint()
            let outcome = MediaImportCoordinator.importOne(source, into: dir.path)
            // Measured before the queue releases what the import left behind
            let after = ModelRecommendation.Memory.ownFootprint()
            continuation.resume(returning: (outcome, Int(after) - Int(before)))
        }
    }
    guard case .imported = outcome else {
        Issue.record("expected an import, got \(outcome)")
        return
    }
    #expect(growth < size / 2, "the import still holds \(growth >> 20) MB")
}

@Test(.timeLimit(.minutes(1))) func aFileWithoutAudioIsRefused() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("notes.txt")
    try "not audio".write(to: source, atomically: true, encoding: .utf8)
    let outcome = await importFile(source, into: dir.path)
    guard case .failed = outcome else {
        Issue.record("expected a failure, got \(outcome)")
        return
    }
}

// MARK: - Single-source pipeline flags

@Test(.timeLimit(.minutes(1))) func aOneTrackImportIsSingleSourceOnTheSeparateTracksPath() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()
    let diarizer = MockSpeakerDiarizer()
    extractor.stubbedTracks = [0: [Float](repeating: 0.1, count: 16000 * 4)]
    recognizer.callResults = [[
        TranscriptionWord(text: "Hello", startTime: 0.2, endTime: 0.6),
        TranscriptionWord(text: "there", startTime: 2.2, endTime: 2.6)
    ]]
    diarizer.stubbedSegments = [
        DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0, endTime: 1.5),
        DiarizationSegment(speakerId: "SPEAKER_01", startTime: 1.5, endTime: 4)
    ]
    let pipeline = SeparateTracksPipeline(speechRecognizer: recognizer, speakerDiarizer: diarizer)
    let result = try await pipeline.run(m4aPath: "/tmp/import.m4a", trackExtractor: extractor, sttSampleRate: 16000)

    #expect(!result.speakers.contains("You"))
    #expect(Set(result.speakers) == ["S1", "S2"])
    #expect(result.micEchoSegmentsDropped == nil)
    #expect(extractor.extractedIndices.allSatisfy { $0 == 0 })
}

@Test func mediaDatesRequireADayAndPreserveTheTimeZone() throws {
    #expect(MediaRecordingDate.parse("2026") == nil)
    #expect(MediaRecordingDate.parse("2026-02-31") == nil)
    let instant = try #require(ISO8601DateFormatter().date(from: "2017-06-05T13:45:12Z"))
    #expect(MediaRecordingDate.parse("2017-06-05T15:45:12+02:00") == instant)
    let day = try #require(MediaRecordingDate.parse("2017-06-05"))
    #expect(Calendar.current.component(.day, from: day) == 5)
}

@Test func importedMediaUsesEmbeddedCreationDateAndKeepsItsIDOnReimport() async throws {
    guard #available(macOS 15, *) else { return }
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let wav = dir.appendingPathComponent("source.wav")
    try writeSineWAV(to: wav, seconds: 0.2)
    let mov = dir.appendingPathComponent("source.mov")
    let export = try #require(AVAssetExportSession(asset: AVURLAsset(url: wav), presetName: AVAssetExportPresetPassthrough))
    let tag = AVMutableMetadataItem()
    tag.identifier = .quickTimeMetadataCreationDate
    tag.value = "2017-06-05T15:45:12+02:00" as (NSCopying & NSObjectProtocol)
    let title = AVMutableMetadataItem()
    title.identifier = .quickTimeMetadataTitle
    title.value = "  Episode 23  " as (NSCopying & NSObjectProtocol)
    export.metadata = [tag, title]
    try await export.export(to: mov, as: .mov)
    let expected = try #require(ISO8601DateFormatter().date(from: "2017-06-05T13:45:12Z"))
    guard case .imported(let path, _) = await importFile(mov, into: dir.path) else {
        Issue.record("Import failed")
        return
    }
    let metaPath = PathUtils.metaPath(for: path)
    var meta = try #require(RecordingMetadataStore.load(from: metaPath))
    #expect(meta.createdAt == expected)
    #expect(meta.title == "Episode 23")
    #expect(meta.importInfo?.originalPath == mov.standardizedFileURL.path)
    #expect(!RecordingMetadataStore.savePipelineTitle("Generated", to: metaPath))
    meta.createdAt = Date()
    try RecordingMetadataStore.save(meta, to: metaPath)
    RecordingMetadataStore.saveUserTitle("Edited", to: metaPath)
    guard case .duplicate(_, let existing) = await importFile(mov, into: dir.path) else {
        Issue.record("Expected existing recording")
        return
    }
    #expect(existing == path)
    #expect(RecordingMetadataStore.load(from: metaPath)?.title == "Edited")
    #expect(RecordingMetadataStore.regenerateTitle(at: metaPath) == "Episode 23")
    #expect(RecordingItem.scanDirectory(dir.path).first?.timestamp == expected)
}

@Test func videoUploadDateSurvivesConversionAndLibraryScan() async throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("episode.wav")
    try writeSineWAV(to: source, seconds: 0.2)
    let info = #"{"upload_date":"20190405","title":"Uploaded episode"}"#
    try info.write(to: dir.appendingPathComponent("episode.info.json"), atomically: true, encoding: .utf8)
    let expected = try #require(MediaRecordingDate.parse("2019-04-05"))
    guard case .imported(let path, _) = await importFile(source, into: dir.path) else {
        Issue.record("Expected video metadata to supply the date")
        return
    }
    let item = try #require(RecordingItem.scanDirectory(dir.path).first)
    #expect(item.timestamp == expected)
    #expect(item.title == "Uploaded episode")
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    #expect(MediaRecordingDate.read(from: asset, now: Date()) == expected)
}

@Test func archivedCaptureUsesAudioDateAfterTranscriptionCreatesMetadata() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let id = "2015-01-02_09-00-00"
    let mic = dir.appendingPathComponent("\(id)_mic.wav")
    try writeSineWAV(to: mic, seconds: 0.2)
    let expected = try #require(MediaRecordingDate.fileCreation(mic))
    try "".write(to: dir.appendingPathComponent("\(id)_transcript.srt"), atomically: true, encoding: .utf8)
    try RecordingMetadataStore.save(RecordingMetadata(createdAt: Date(timeIntervalSince1970: 1_600_000_000)),
                                    to: dir.appendingPathComponent("\(id)_meta.yaml").path)
    let item = try #require(RecordingItem.scanDirectory(dir.path).first)
    #expect(item.timestamp == expected)
    #expect(item.dateSource == .file)
}
