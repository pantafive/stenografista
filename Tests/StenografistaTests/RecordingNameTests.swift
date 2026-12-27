import Foundation
@testable import Stenografista
import Testing

@Suite("A recording without a title is named after the people or the app")
struct RecordingNameTests {
    private let folder = NSTemporaryDirectory() + "recording-name-\(UUID().uuidString)"
    private var mergedPath: String { folder + "/2026-12-11_15-33-00_merged.m4a" }
    private var metaPath: String { PathUtils.metaPath(for: mergedPath) }

    private func save(app: String? = "Slack", names: [String: String] = [:]) throws {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try Data().write(to: URL(fileURLWithPath: mergedPath))
        var metadata = RecordingMetadata(sourceApp: app.map { .init(bundleID: "com.example.\($0)", name: $0) })
        metadata.speakers = names.mapValues { RecordingMetadata.SpeakerMeta(callName: $0) }
        try RecordingMetadataStore.save(metadata, to: metaPath)
    }

    private func saveCall(service: String, names: [String]) throws {
        let speakers = names.map { ["key": $0, "name": $0] }
        let segments = names.map { ["key": $0, "startMs": 1000.5, "endMs": 2000.5] as [String: Any] }
        let status: [String: Any] = ["service": service, "timeline": ["speakers": speakers, "segments": segments + segments]]
        let data = try JSONSerialization.data(withJSONObject: ["protocol": 1, "calls": ["1": status]])
        try data.write(to: URL(fileURLWithPath: CallIdentityMatcher.callFilePath(for: mergedPath)))
    }

    private func shown(registry: SpeakerRegistering? = nil) -> String {
        RecordingItem.scanLibrary(folder, capturing: [:], registry: registry).first.map(RecordingCellView.title(for:)) ?? "no recording"
    }

    private func remove() { try? FileManager.default.removeItem(atPath: folder) }

    @Test(arguments: [
        ([:], "Slack", "Slack call"),
        ([:], nil, "Untitled Recording"),
        (["S1": "Anna"], "Slack", "Call with Anna"),
        (["S10": "Boris", "S2": "Anna", "You": "Me"], "Slack", "Call with Anna and Boris"),
        (["S1": "Anna", "S2": "Boris", "S3": "Anna"], nil, "Call with Anna and Boris"),
        (["S1": "Anna", "S2": "Boris", "S3": "Carla", "S4": "Dan"], nil, "Call with Anna, Boris and 2 others")
    ] as [([String: String], String?, String)])
    func knownPeopleThenApp(names: [String: String], app: String?, name: String) throws {
        defer { remove() }
        try save(app: app, names: names)
        let file = try Data(contentsOf: URL(fileURLWithPath: metaPath))

        #expect(shown() == name)
        #expect(try Data(contentsOf: URL(fileURLWithPath: metaPath)) == file)
    }

    @Test(arguments: [
        ("meet", ["Anna", "Boris"], "Call with Anna and Boris"),
        ("meet", [], "Google Meet call"),
        ("meet", ["Guest 2"], "Google Meet call"),
        ("jitsi", [], "Jitsi Meet call"),
        ("web", [], "Chrome call")
    ] as [(String, [String], String)])
    func browserCallBeforeItsTranscript(service: String, names: [String], name: String) throws {
        defer { remove() }
        try save(app: "Chrome")
        try saveCall(service: service, names: names)

        #expect(shown(registry: MockSpeakerRegistry()) == name)
    }

    @Test func genericNameInTheTranscriptKeepsTheNameOfTheCall() throws {
        defer { remove() }
        try save(app: "Chrome", names: ["S1": "Guest 2"])
        try saveCall(service: "meet", names: ["Guest 2"])

        #expect(shown(registry: MockSpeakerRegistry()) == "Google Meet call")
    }

    @Test func titleTakesThePlaceOfTheName() throws {
        defer { remove() }
        try save(names: ["S1": "Anna"])
        #expect(shown() == "Call with Anna")

        RecordingMetadataStore.savePipelineTitle("Late chairs", to: metaPath)

        #expect(shown() == "Late chairs")
    }

    @Test func agentsSeeTheNameButNotAsATitle() async throws {
        defer { remove() }
        try save(names: ["S1": "Anna"])
        var config = Config(transcriptionEnabled: false, summaryEnabled: false)
        config.workdirOverride = folder
        let app = App(config: config, micMonitor: MockMicMonitor(), factory: MockRecordingFactory())

        for tool in [#""list_recordings","arguments":{}"#, #""search_recordings","arguments":{"query":"with anna"}"#] {
            let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":\#(tool)}}"#
            let answer = await withCheckedContinuation { continuation in
                MCPServer(app: app).handleMessage(Data(request.utf8)) { continuation.resume(returning: $0) }
            }
            let text = try #require(answer.flatMap { String(data: $0, encoding: .utf8) })
            #expect(text.contains(#"\"shown_name\" : \"Call with Anna\""#))
            #expect(!text.contains(#"\"title\" :"#))
        }
    }
}

@Suite("Title of a recording that gets no summary", .timeLimit(.minutes(1)))
struct TitleWithoutSummaryTests {
    enum Case: CaseIterable { case summariesOff, summariesWereOff, summaryComes }

    @Test(arguments: Case.allCases)
    func otherModelWritesItOnlyWhenNoSummaryComes(_ situation: Case) async throws {
        let folder = NSTemporaryDirectory() + "title-without-summary-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let mergedPath = folder + "/2026-12-11_15-33-00_merged.m4a"
        let metaPath = PathUtils.metaPath(for: mergedPath)
        try Data().write(to: URL(fileURLWithPath: mergedPath))
        var metadata = RecordingMetadata()
        metadata.autoSummary = situation == .summaryComes
        try RecordingMetadataStore.save(metadata, to: metaPath)
        let engine = MockSummaryEngine()
        engine.stubbedSummary = "Title of the summary model"
        let transcription = MockTranscriptionPipeline(recognizers: [MockSpeechRecognizer()])
        let words = String(repeating: "the group agreed to ship the mobile beta first ", count: 4)
        transcription.stubbedResult = PipelineResult(
            labeledWords: [LabeledWord(word: TranscriptionWord(text: words, startTime: 0, endTime: 3), speaker: "You")],
            speakers: ["You"], duration: 3
        )
        let pipeline = PostRecordingPipeline(
            transcriber: Transcriber(pipeline: transcription),
            summarizer: situation == .summariesOff ? nil : Summarizer(engine: engine), mlxEngine: nil, errorReporter: MockErrorReporter(),
            hostVoiceprint: HostVoiceprintManager(storagePath: folder + "/host_voiceprint.json")
        )
        pipeline.memoryAdmission = { .init(pressure: .normal, availableBytes: .max, requiredBytes: $0) }
        pipeline.askTitleModel = { _, _ in "Title of the other model" }

        pipeline.transcribe(mergedPath: mergedPath)

        while RecordingMetadataStore.load(from: metaPath)?.title == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(RecordingMetadataStore.load(from: metaPath)?.title
            == (situation == .summaryComes ? "Title of the summary model" : "Title of the other model"))
        pipeline.stop()
    }
}
