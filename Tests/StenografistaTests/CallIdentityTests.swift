import Foundation
@testable import Stenografista
import Testing

private let recordingStart = Date(timeIntervalSince1970: 1_800_000_000)
private let startMs = recordingStart.timeIntervalSince1970 * 1000

private func seg(_ speaker: String, _ start: Double, _ end: Double) -> TranscriptSegment {
    TranscriptSegment(speaker: speaker, startTime: start, endTime: end, text: "text", words: [])
}

private func status(shiftMs: Double) -> [String: Any] {
    func s(_ key: String, _ start: Double, _ end: Double) -> [String: Any] {
        ["key": key, "speaker": key, "startMs": startMs + start * 1000 + shiftMs, "endMs": startMs + end * 1000 + shiftMs]
    }
    return [
        "protocol": 1,
        "service": "meet",
        "timeline": [
            "startedAt": startMs - 60_000,
            "speakers": [
                ["key": "csrc:1", "label": "Alice Example", "name": "Alice Example"],
                ["key": "csrc:2", "label": "Bob Example", "name": "Bob Example"],
                ["key": "csrc:3", "label": "Speaker 3", "name": NSNull()]
            ],
            "segments": [
                s("csrc:1", 0, 10), s("csrc:2", 12, 20), s("csrc:1", 22, 30),
                s("csrc:3", 32, 36), s("csrc:2", 36, 40), s("csrc:2", 50, 60)
            ],
            "self": ["segments": [["startMs": startMs + 41_000 + shiftMs, "endMs": startMs + 48_000 + shiftMs]], "mute": []]
        ] as [String: Any]
    ]
}

private let transcript = [
    seg("S1", 0, 10), seg("S2", 12, 20), seg("S1", 22, 30),
    seg("S3", 32, 40), seg("You", 41, 48), seg("Speaker 2", 50, 60)
]

@Test func callMatcherFindsShiftAndNamesLabels() throws {
    let call = try #require(CallTimeline.fromStatus(status(shiftMs: 500)))
    let result = CallIdentityMatcher.match(transcript: transcript, call: call, recordingStart: recordingStart)
    #expect(result.shiftMs == 500)
    #expect(result.names == ["S1": "Alice Example", "S2": "Bob Example"])
    let mixed = try #require(result.labels.first { $0.label == "S3" })
    #expect(mixed.name == nil)
    #expect(!result.labels.contains { $0.label == "You" })
}

@Test func callMatcherLeavesLabelsWithoutCallSpeechUnnamed() throws {
    let call = try #require(CallTimeline.fromStatus(status(shiftMs: 0)))
    let result = CallIdentityMatcher.match(transcript: [seg("S9", 100, 110)], call: call, recordingStart: recordingStart)
    #expect(result.names.isEmpty)
}

@Test func speakerCallNameRoundTripsThroughMetadata() throws {
    var meta = RecordingMetadata(createdAt: recordingStart)
    meta.speakers = ["S1": .init(callName: "Анна: \"PM\" #1"), "S2": .init(noAuto: true)]
    let parsed = try #require(RecordingMetadata.parse(yaml: meta.toYAML()))
    #expect(parsed.speakers?["S1"]?.callName == "Анна: \"PM\" #1")
    #expect(parsed.speakers?["S2"]?.callName == nil)
    #expect(parsed.speakers?["S2"]?.noAuto == true)
}

@Test func resolverPrefersCallNameOverVoiceGuessButNotOverAssignment() {
    let registry = MockSpeakerRegistry()
    let entry = SpeakerEntry(id: UUID(), label: "Assigned Person", fingerprints: [[Float](repeating: 0.1, count: 256)],
                             updateCount: 1, lastUpdated: Date(), recordingCount: 1, isHost: false, modelId: nil, color: nil)
    registry.entries = [entry]
    var meta = RecordingMetadata(createdAt: recordingStart)
    meta.speakers = ["S1": .init(callName: "Alice Example"), "S2": .init(registryId: entry.id, callName: "Bob Example")]
    let names = SpeakerNameResolver.resolve(metadata: meta, registry: registry)
    #expect(names?["Speaker 1"] == "Alice Example")
    #expect(names?["Speaker 2"] == "Assigned Person")
}

@Test func callStoreKeepsTimelineOnlyBesideActiveRecording() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let mergedPath = dir.appendingPathComponent("2027-01-15_09-00-00_merged.m4a").path
    let callPath = CallIdentityMatcher.callFilePath(for: mergedPath)
    let envelope: [String: Any] = ["type": "status", "protocol": 1, "tabId": 4, "frameId": 0, "payload": status(shiftMs: 0)]
    let store = CallTimelineStore()

    store.ingest(envelope, from: "firefox")
    #expect(!FileManager.default.fileExists(atPath: callPath))
    #expect(store.lastContact?.service == "meet")

    store.setActiveRecording(mergedPath: mergedPath, at: recordingStart.addingTimeInterval(20))
    #expect(store.isRecording)
    store.ingest(envelope, from: "firefox", now: recordingStart.addingTimeInterval(70))
    let call = try #require(CallTimeline.load(fromCallFile: callPath))
    #expect(call.segments.contains { $0.speaker == "name:Alice Example" })

    store.discardRecording(mergedPath: mergedPath)
    store.flush()
    #expect(!FileManager.default.fileExists(atPath: callPath))
}

@Test func callTimelineTrimDropsSpeechOutsideRecording() {
    let trimmed = CallTimelineStore.trim(status(shiftMs: 0), fromMs: startMs + 21_000, toMs: startMs + 45_000)
    let timeline = trimmed["timeline"] as? [String: Any]
    let starts = (timeline?["segments"] as? [[String: Any]])?.compactMap { ($0["startMs"] as? Double) }
    #expect(starts == [startMs + 22_000, startMs + 32_000, startMs + 36_000])
}

@Test func applyWritesCallNamesAndClearsThemAfterRelabeling() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let mergedPath = dir.appendingPathComponent("2027-01-15_09-00-00_merged.m4a").path
    let metaPath = PathUtils.metaPath(for: mergedPath)
    let srtPath = PathUtils.transcriptPath(for: mergedPath)
    try RecordingMetadataStore.save(RecordingMetadata(createdAt: recordingStart), to: metaPath)
    let calls = try JSONSerialization.data(withJSONObject: ["protocol": 1, "calls": ["a": status(shiftMs: 0)]])
    try calls.write(to: URL(fileURLWithPath: CallIdentityMatcher.callFilePath(for: mergedPath)))

    func srt(_ first: String) -> String {
        """
        1
        00:00:00,000 --> 00:00:10,000
        [\(first)] one

        2
        00:00:12,000 --> 00:00:20,000
        [Speaker 2] two

        3
        00:00:22,000 --> 00:00:30,000
        [\(first)] three

        """
    }
    try srt("Speaker 1").write(toFile: srtPath, atomically: true, encoding: .utf8)
    CallIdentityMatcher.apply(mergedPath: mergedPath)
    var speakers = RecordingMetadataStore.load(from: metaPath)?.speakers
    #expect(speakers?["S1"]?.callName == "Alice Example")
    #expect(speakers?["S2"]?.callName == "Bob Example")

    try srt("Speaker 5").write(toFile: srtPath, atomically: true, encoding: .utf8)
    CallIdentityMatcher.apply(mergedPath: mergedPath)
    speakers = RecordingMetadataStore.load(from: metaPath)?.speakers
    #expect(speakers?["S1"]?.callName == nil)
    #expect(speakers?["S5"]?.callName == "Alice Example")
}

@Test func timelineCallNamesSurviveApplyUntilTranscriptIsReplaced() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let mergedPath = dir.appendingPathComponent("2027-01-15_09-00-00_merged.m4a").path
    let metaPath = PathUtils.metaPath(for: mergedPath)
    try RecordingMetadataStore.save(RecordingMetadata(createdAt: recordingStart), to: metaPath)
    let calls = try JSONSerialization.data(withJSONObject: ["protocol": 1, "calls": ["a": status(shiftMs: 0)]])
    try calls.write(to: URL(fileURLWithPath: CallIdentityMatcher.callFilePath(for: mergedPath)))
    try """
    1
    00:00:00,000 --> 00:00:10,000
    [Speaker 1] one

    """.write(toFile: PathUtils.transcriptPath(for: mergedPath), atomically: true, encoding: .utf8)

    RecordingMetadataStore.setCallNames(["S1": "Carol Example", "S3": "Dan Example"], at: metaPath)
    #expect(CallIdentityMatcher.apply(mergedPath: mergedPath) == nil)
    var meta = try #require(RecordingMetadataStore.load(from: metaPath))
    #expect(meta.speakersFromCall)
    #expect(meta.speakers?["S1"]?.callName == "Carol Example")
    #expect(meta.speakers?["S3"]?.callName == "Dan Example")

    RecordingMetadataStore.setCallNames(nil, at: metaPath)
    CallIdentityMatcher.apply(mergedPath: mergedPath)
    meta = try #require(RecordingMetadataStore.load(from: metaPath))
    #expect(!meta.speakersFromCall)
    #expect(meta.speakers?["S1"]?.callName == "Alice Example")
    #expect(meta.speakers?["S3"]?.callName == nil)
}
