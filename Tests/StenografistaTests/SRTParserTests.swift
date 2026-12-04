import Foundation
@testable import Stenografista
import Testing

// MARK: - SRT Parsing Tests

@Test func parseSRT_basicTwoSpeakers() {
    let srt = """
    1
    00:00:00,000 --> 00:00:05,234
    [You] Hello everyone

    2
    00:00:05,500 --> 00:00:10,123
    [Speaker 1] Thanks for joining

    """

    let result = SRTParser.parse(string: srt)

    #expect(result.segments.count == 2)
    #expect(result.speakers == ["You", "Speaker 1"])
    #expect(result.duration == 10.123)

    #expect(result.segments[0].speaker == "You")
    #expect(result.segments[0].text == "Hello everyone")
    #expect(result.segments[0].startTime == 0.0)
    #expect(result.segments[0].endTime == 5.234)
    #expect(result.segments[0].words.isEmpty)

    #expect(result.segments[1].speaker == "Speaker 1")
    #expect(result.segments[1].text == "Thanks for joining")
    #expect(result.segments[1].startTime == 5.5)
    #expect(result.segments[1].endTime == 10.123)
}

@Test func parseSRT_noSpeakerBrackets() {
    let srt = """
    1
    00:00:00,000 --> 00:00:03,000
    Just plain text here

    """

    let result = SRTParser.parse(string: srt)

    #expect(result.segments.count == 1)
    #expect(result.speakers == ["Unknown"])
    #expect(result.segments[0].speaker == "Unknown")
    #expect(result.segments[0].text == "Just plain text here")
}

@Test func parseSRT_emptyString() {
    let result = SRTParser.parse(string: "")

    #expect(result.segments.isEmpty)
    #expect(result.speakers.isEmpty)
    #expect(result.duration == 0)
}

@Test func parseSRT_singleSegment() {
    let srt = """
    1
    00:00:00,000 --> 00:00:02,500
    [Them] Hi there

    """

    let result = SRTParser.parse(string: srt)

    #expect(result.segments.count == 1)
    #expect(result.speakers == ["Them"])
    #expect(result.segments[0].text == "Hi there")
    #expect(result.duration == 2.5)
}

@Test func parseSRT_multilineSpeakerText() {
    let srt = """
    1
    00:00:00,000 --> 00:00:05,000
    [You] First line
    second line continues

    """

    let result = SRTParser.parse(string: srt)

    #expect(result.segments.count == 1)
    #expect(result.segments[0].text == "First line second line continues")
}

@Test func parseSRT_hourTimestamps() {
    let srt = """
    1
    01:30:00,000 --> 01:30:05,500
    [You] Long meeting huh

    """

    let result = SRTParser.parse(string: srt)

    #expect(result.segments[0].startTime == 5400.0)
    #expect(result.segments[0].endTime == 5405.5)
}

@Test func parseSRT_duplicateSpeakersUnique() {
    let srt = """
    1
    00:00:00,000 --> 00:00:02,000
    [You] Hello

    2
    00:00:02,000 --> 00:00:04,000
    [Them] Hi

    3
    00:00:04,000 --> 00:00:06,000
    [You] How are you

    """

    let result = SRTParser.parse(string: srt)

    #expect(result.segments.count == 3)
    #expect(result.speakers == ["You", "Them"])
}

@Test func parseSRT_fileNotFound() {
    #expect(throws: SRTParser.ParseError.self) {
        try SRTParser.parse(contentsOf: "/nonexistent/path/file.srt")
    }
}

@Test func parseSRT_windowsLineEndings() {
    let srt = "1\r\n00:00:00,000 --> 00:00:03,000\r\n[You] Hello\r\n\r\n"

    let result = SRTParser.parse(string: srt)

    #expect(result.segments.count == 1)
    #expect(result.segments[0].text == "Hello")
}

@Test func parseSRT_roundtripFromFile() throws {
    let tmpDir = NSTemporaryDirectory()
    let srtPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("test_roundtrip.srt").path

    let content = """
    1
    00:00:00,000 --> 00:00:05,234
    [You] Hello everyone

    2
    00:00:05,500 --> 00:00:10,123
    [Speaker 1] Thanks

    """

    try content.write(toFile: srtPath, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(atPath: srtPath) }

    let result = try SRTParser.parse(contentsOf: srtPath)

    #expect(result.segments.count == 2)
    #expect(result.segments[0].speaker == "You")
    #expect(result.segments[1].speaker == "Speaker 1")
}

// MARK: - Timestamp Parsing Tests

@Test func parseSRTTimestamp_basic() {
    #expect(SRTParser.parseSRTTimestamp("00:00:00,000") == 0.0)
    #expect(SRTParser.parseSRTTimestamp("00:00:01,000") == 1.0)
    #expect(SRTParser.parseSRTTimestamp("00:00:01,500") == 1.5)
    #expect(SRTParser.parseSRTTimestamp("00:01:00,000") == 60.0)
    #expect(SRTParser.parseSRTTimestamp("01:00:00,000") == 3600.0)
}

@Test func parseSRTTimestamp_invalid() {
    #expect(SRTParser.parseSRTTimestamp("invalid") == nil)
    #expect(SRTParser.parseSRTTimestamp("00:00:00") == nil)
    #expect(SRTParser.parseSRTTimestamp("") == nil)
}

// MARK: - Speaker Extraction Tests

@Test func extractSpeaker_withBrackets() {
    let (speaker, text) = SRTParser.extractSpeaker(from: "[You] Hello world")
    #expect(speaker == "You")
    #expect(text == "Hello world")
}

@Test func extractSpeaker_noBrackets() {
    let (speaker, text) = SRTParser.extractSpeaker(from: "No speaker here")
    #expect(speaker == "Unknown")
    #expect(text == "No speaker here")
}

@Test func extractSpeaker_speakerWithSpaces() {
    let (speaker, text) = SRTParser.extractSpeaker(from: "[Speaker 1] Some text")
    #expect(speaker == "Speaker 1")
    #expect(text == "Some text")
}

// MARK: - PathUtils Tests

@Test func timestampPrefixFromMergedFilename() {
    #expect(PathUtils.timestampPrefix(fromMergedFilename: "2025-01-15_14-30-00_merged.m4a") == "2025-01-15_14-30-00")
}

@Test func timestampPrefixFromMergedFilename_noSuffix() {
    #expect(PathUtils.timestampPrefix(fromMergedFilename: "something.m4a") == "something")
}

@Test func untaggedTranscriptTakesTheOnlySpeakerFromMetadata() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let mergedPath = dir.appendingPathComponent("2027-01-15_09-00-00_merged.m4a").path
    let srt = "1\n00:00:00,000 --> 00:00:02,000\nhello there\n\n"
    try srt.write(toFile: PathUtils.transcriptPath(for: mergedPath), atomically: true, encoding: .utf8)

    var meta = RecordingMetadata(createdAt: Date())
    meta.speakers = ["You": .init()]
    try RecordingMetadataStore.save(meta, to: PathUtils.metaPath(for: mergedPath))
    let solo = try SRTParser.parse(contentsOf: PathUtils.transcriptPath(for: mergedPath))
    #expect(solo.speakers == ["You"])
    #expect(solo.segments.map(\.speaker) == ["You"])

    meta.speakers = ["You": .init(), "S1": .init()]
    try RecordingMetadataStore.save(meta, to: PathUtils.metaPath(for: mergedPath))
    #expect(try SRTParser.parse(contentsOf: PathUtils.transcriptPath(for: mergedPath)).speakers == ["Unknown"])
}

@Test func singleSpeakerTranscriptIsWrittenWithItsTag() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".srt").path
    defer { try? FileManager.default.removeItem(atPath: path) }
    let result = TranscriptionResult(
        segments: [TranscriptSegment(speaker: "You", startTime: 0, endTime: 1, text: "hello", words: [])],
        speakers: ["You"], duration: 1
    )
    try Transcriber.writeSRT(result, to: path)
    #expect(SRTParser.parse(string: try String(contentsOfFile: path, encoding: .utf8)).speakers == ["You"])
}
