// swiftlint:disable force_unwrapping force_try force_cast - test fixtures with compile-time-known shapes; a failure here IS the test failing
import Foundation
import Testing

@testable import Stenografista

private func makeServer(dir: String) -> (server: MCPServer, app: App) {
    var config = Config(transcriptionEnabled: false, summaryEnabled: false)
    config.workdirOverride = dir
    let app = App(config: config, micMonitor: MockMicMonitor(), factory: MockRecordingFactory())
    return (MCPServer(app: app), app)
}

private func call(_ server: MCPServer, method: String, params: [String: Any] = [:]) async -> [String: Any] {
    let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": method, "params": params]
    let body = try! JSONSerialization.data(withJSONObject: request)
    let data = await response(to: body, from: server)
    return (try! JSONSerialization.jsonObject(with: data!)) as! [String: Any]
}

private func response(to body: Data, from server: MCPServer) async -> Data? {
    await withCheckedContinuation { continuation in
        server.handleMessage(body) { continuation.resume(returning: $0) }
    }
}

private func callTool(
    _ server: MCPServer, name: String, args: [String: Any] = [:]
) async -> (text: String, isError: Bool) {
    let response = await call(server, method: "tools/call", params: ["name": name, "arguments": args])
    let result = response["result"] as! [String: Any]
    let content = result["content"] as! [[String: Any]]
    return (content[0]["text"] as! String, result["isError"] as? Bool ?? false)
}

private func makeRecordingFixture() throws -> String {
    let dir = NSTemporaryDirectory() + "mcp-test-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let id = "2026-08-01_10-00-00"
    FileManager.default.createFile(atPath: "\(dir)/\(id)_merged.m4a", contents: Data([0x00]))
    try "1\n00:00:00,000 --> 00:00:02,000\nYou: обсуждали планы на релиз\n"
        .write(toFile: "\(dir)/\(id)_transcript.srt", atomically: true, encoding: .utf8)
    try "# Summary\nDiscussed the release plan."
        .write(toFile: "\(dir)/\(id)_summary.md", atomically: true, encoding: .utf8)
    return dir
}

@Test func mcpInitializeAndToolsList() async {
    let (server, app) = makeServer(dir: NSTemporaryDirectory())
    defer { _ = app }
    let initResult = await call(server, method: "initialize")["result"] as! [String: Any]
    #expect((initResult["serverInfo"] as! [String: Any])["name"] as! String == "stenografista")

    let tools = (await call(server, method: "tools/list")["result"] as! [String: Any])["tools"] as! [[String: Any]]
    let names = Set(tools.map { $0["name"] as! String })
    #expect(names == ["list_recordings", "get_transcript", "get_summary", "search_recordings",
                      "retranscribe", "set_transcript", "set_summary", "get_status",
                      "list_persons", "get_speakers", "assign_speaker", "transcribe_file",
                      "start_transcription", "wait_for_transcript"])
}

@Test func mcpNotificationGetsNoResponse() async {
    let (server, app) = makeServer(dir: NSTemporaryDirectory())
    defer { _ = app }
    let notification: [String: Any] = ["jsonrpc": "2.0", "method": "notifications/initialized"]
    let data = await response(to: try! JSONSerialization.data(withJSONObject: notification), from: server)
    #expect(data == nil)
}

@Test func mcpListSearchAndReadRecordings() async throws {
    let dir = try makeRecordingFixture()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let (server, app) = makeServer(dir: dir)
    defer { _ = app }

    let (listText, listError) = await callTool(server, name: "list_recordings")
    #expect(!listError)
    #expect(listText.contains("2026-08-01_10-00-00"))
    #expect(listText.contains("\"has_transcript\" : true"))
    #expect(listText.contains("\"locked\" : false"))
    try RecordingFiles.setLocked(true, "\(dir)/2026-08-01_10-00-00_merged.m4a")
    #expect(await callTool(server, name: "list_recordings").0.contains("\"locked\" : true"))

    let (transcript, _) = await callTool(server, name: "get_transcript", args: ["id": "2026-08-01_10-00-00"])
    #expect(transcript.contains("планы на релиз"))

    let (summary, _) = await callTool(server, name: "get_summary", args: ["id": "2026-08-01_10-00-00"])
    #expect(summary.contains("release plan"))

    let (search, searchError) = await callTool(server, name: "search_recordings", args: ["query": "релиз"])
    #expect(!searchError)
    #expect(search.contains("2026-08-01_10-00-00"))

    let (_, badIdError) = await callTool(server, name: "get_transcript", args: ["id": "../../etc/passwd"])
    #expect(badIdError)
}

@Test func mcpTranscribeFileRequiresAnAbsoluteHostPath() async {
    let (server, app) = makeServer(dir: NSTemporaryDirectory())
    defer { _ = app }

    let (missing, missingError) = await callTool(server, name: "transcribe_file")
    #expect(missingError)
    #expect(missing.contains("absolute file path"))

    for path in ["recording.wav", "file:///tmp/recording.wav", "https://example.com/recording.wav"] {
        let (message, isError) = await callTool(server, name: "transcribe_file", args: ["path": path])
        #expect(isError)
        #expect(message.contains("absolute file path"))
    }
}

@Test(.timeLimit(.minutes(1))) func mcpTranscribeFileReturnsTheQueuedRecordingID() async throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mcp-import-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("Sample recording.wav")
    let writer = WAVWriter()
    try writer.start(at: source.path, sampleRate: 48_000, channels: 1, bitsPerSample: 16)
    try writer.write(Data(count: 96_000))
    try writer.stop()
    let recordings = root.appendingPathComponent("recordings")
    var config = Config(transcriptionEnabled: true, summaryEnabled: false)
    config.workdirOverride = recordings.path
    let pipeline = MockPostRecordingPipeline()
    let app = App(config: config, micMonitor: MockMicMonitor(), factory: MockRecordingFactory(), pipeline: pipeline)
    let server = MCPServer(app: app)
    defer { _ = app }

    let (result, isError) = await callTool(server, name: "transcribe_file", args: ["path": source.path])
    try #require(!isError, "\(result)")
    let payload = try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: String]
    let id = try #require(payload?["id"])
    let mergedPath = recordings.appendingPathComponent("\(id)_merged.m4a").path
    #expect(pipeline.transcribedPaths == [mergedPath])

    let transcript = "1\n00:00:00,000 --> 00:00:02,000\nS1: Imported audio\n"
    try transcript.write(toFile: PathUtils.transcriptPath(for: mergedPath), atomically: true, encoding: .utf8)
    let (srt, readError) = await callTool(server, name: "get_transcript", args: ["id": id])
    #expect(!readError)
    #expect(srt == transcript)

    let started = try await structuredTool(server, name: "start_transcription", args: ["path": source.path])
    #expect(started["status"] as? String == "importing")
    let jobID = try #require(started["id"] as? String)
    let ready = try await structuredTool(server, name: "wait_for_transcript", args: ["id": jobID, "timeout_seconds": 5])
    #expect(ready["recording_id"] as? String == id)
    #expect(ready["status"] as? String == "ready")
    #expect(ready["transcript"] as? String == transcript)
    #expect(pipeline.transcribedPaths == [mergedPath])
}

private func structuredTool(
    _ server: MCPServer, name: String, args: [String: Any]
) async throws -> [String: Any] {
    let response = await call(server, method: "tools/call", params: ["name": name, "arguments": args])
    let result = try #require(response["result"] as? [String: Any])
    return try #require(result["structuredContent"] as? [String: Any])
}

@Test(.timeLimit(.minutes(1))) func mcpWaitForTranscriptCanCompleteWhileOtherRequestsRun() async throws {
    let dir = try makeRecordingFixture()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let id = "2026-08-01_10-00-00"
    let transcriptPath = "\(dir)/\(id)_transcript.srt"
    try FileManager.default.removeItem(atPath: transcriptPath)
    var config = Config(transcriptionEnabled: true, summaryEnabled: false)
    config.workdirOverride = dir
    let app = App(config: config, micMonitor: MockMicMonitor(), factory: MockRecordingFactory())
    let server = MCPServer(app: app)
    defer { _ = app }

    let queued = try await structuredTool(server, name: "wait_for_transcript", args: ["id": id, "timeout_seconds": 0.1])
    #expect(queued["status"] as? String == "queued")
    #expect(queued["terminal"] as? Bool == false)
    async let waiting = structuredTool(server, name: "wait_for_transcript", args: ["id": id, "timeout_seconds": 5])
    let ping = await call(server, method: "ping")
    #expect(ping["result"] is [String: Any])
    let transcript = "1\n00:00:00,000 --> 00:00:01,000\nS1: Done\n"
    try transcript.write(toFile: transcriptPath, atomically: true, encoding: .utf8)
    let ready = try await waiting
    #expect(ready["status"] as? String == "ready")
    #expect(ready["transcript"] as? String == transcript)

    let longTranscript = String(repeating: transcript, count: 400)
    #expect(ready["terminal"] as? Bool == true)
    try longTranscript.write(toFile: transcriptPath, atomically: true, encoding: .utf8)
    let large = try await structuredTool(server, name: "wait_for_transcript", args: ["id": id, "timeout_seconds": 0])
    #expect(large["status"] as? String == "ready")
    #expect(large["transcript_bytes"] as? Int == longTranscript.utf8.count)
    #expect(large["transcript"] == nil)
    #expect(large["retrieve_with"] as? String == "get_transcript")
}

@Test func mcpWaitForTranscriptDistinguishesBadArgumentsAndTerminalStates() async throws {
    let dir = try makeRecordingFixture()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let (server, app) = makeServer(dir: dir)
    defer { _ = app }
    let id = "2026-08-01_10-00-00"
    let transcriptPath = "\(dir)/\(id)_transcript.srt"
    try FileManager.default.removeItem(atPath: transcriptPath)
    let metaPath = "\(dir)/\(id)_meta.yaml"

    let invalidTimeouts: [Any] = [true, -1, 31, "5"]
    for invalid in invalidTimeouts {
        let (message, isError) = await callTool(server, name: "wait_for_transcript", args: [
            "id": id, "timeout_seconds": invalid
        ])
        #expect(isError)
        #expect(message.contains("timeout_seconds"))
    }
    let missing = try await structuredTool(server, name: "wait_for_transcript", args: [
        "id": "2099-01-01_00-00-00", "timeout_seconds": 0
    ])
    #expect(missing["status"] as? String == "not_found")

    var metadata = RecordingMetadata()
    metadata.pipelineCancelled = true
    try RecordingMetadataStore.save(metadata, to: metaPath)
    let cancelled = try await structuredTool(server, name: "wait_for_transcript", args: ["id": id, "timeout_seconds": 0])
    #expect(cancelled["status"] as? String == "cancelled")

    metadata.pipelineCancelled = false
    metadata.processing = .init(terminal: .failed, lastReason: "Permanent failure")
    try RecordingMetadataStore.save(metadata, to: metaPath)
    let failed = try await structuredTool(server, name: "wait_for_transcript", args: ["id": id, "timeout_seconds": 0])
    #expect(failed["status"] as? String == "failed")
    #expect(failed["error"] as? String == "Permanent failure")
}

@Test func mcpRetranscribeValidation() async throws {
    let dir = try makeRecordingFixture()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let (server, app) = makeServer(dir: dir)
    defer { _ = app }

    let (badModel, badModelError) = await callTool(server, name: "retranscribe", args: ["model": "nonexistent"])
    #expect(badModelError)
    #expect(badModel.contains("whisper-small"))

    let (_, noTargetsError) = await callTool(server, name: "retranscribe", args: ["model": "whisper-small"])
    #expect(noTargetsError)

    let (queued, queuedError) = await callTool(
        server, name: "retranscribe", args: ["model": "gigaam-v3", "last": 7, "language": "ru"]
    )
    #expect(!queuedError)
    #expect(queued.contains("Queued 1 recording"))
    let replacement = try #require(STTModel(storedValue: "gigaam-v3"))
    #expect(queued.contains(replacement.rawValue))
}

@Test func mcpSetTranscriptAndSummary() async throws {
    let dir = try makeRecordingFixture()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let (server, app) = makeServer(dir: dir)
    defer { _ = app }
    let id = "2026-08-01_10-00-00"

    let (_, unknownIdError) = await callTool(server, name: "set_summary",
                                       args: ["id": "2099-01-01_00-00-00", "content": "x"])
    #expect(unknownIdError)

    let (_, notSrtError) = await callTool(server, name: "set_transcript",
                                    args: ["id": id, "content": "just prose, no timecodes"])
    #expect(notSrtError)

    let (_, badTimecodeError) = await callTool(server, name: "set_transcript",
                                         args: ["id": id, "content": "1\n00:00 --> later\ntext"])
    #expect(badTimecodeError)

    let srt = "1\n00:00:00,000 --> 00:00:02,000\nYou: исправленный текст\n"
    let (transcriptReply, srtError) = await callTool(server, name: "set_transcript",
                                               args: ["id": id, "content": srt, "model": "claude-fable-5"])
    #expect(!srtError)
    #expect(transcriptReply.contains("now stale"))
    #expect(try String(contentsOfFile: "\(dir)/\(id)_transcript.srt", encoding: .utf8) == srt)
    let bak = try String(contentsOfFile: "\(dir)/\(id)_transcript.srt.bak", encoding: .utf8)
    #expect(bak.contains("планы на релиз"))

    let (reply, summaryError) = await callTool(server, name: "set_summary", args: [
        "id": id, "content": "# Better summary", "title": "Agent Title", "model": "claude-fable-5"
    ])
    #expect(!summaryError)
    #expect(reply.contains("Title updated"))
    #expect(try String(contentsOfFile: "\(dir)/\(id)_summary.md", encoding: .utf8) == "# Better summary")

    let meta = RecordingMetadataStore.load(from: "\(dir)/\(id)_meta.yaml")
    #expect(meta?.stt?.model == "claude-fable-5")
    #expect(meta?.summary?.model == "claude-fable-5")
    #expect(meta?.title == "Agent Title")
}

@Test(arguments: [("set_transcript", "transcript.srt"), ("set_summary", "summary.md")])
func mcpReplyNamesAKeptVersionOnlyWhenThereWasOne(tool: String, file: String) async throws {
    let dir = try makeRecordingFixture()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let (server, app) = makeServer(dir: dir)
    defer { _ = app }
    let id = "2026-08-01_10-00-00"
    let path = "\(dir)/\(id)_\(file)"
    try FileManager.default.removeItem(atPath: path)
    let args = ["id": id, "content": "1\n00:00:00,000 --> 00:00:02,000\nYou: text\n"]

    let (firstReply, firstError) = await callTool(server, name: tool, args: args)
    #expect(!firstError)
    #expect(!firstReply.contains("Previous version kept"))
    #expect(!FileManager.default.fileExists(atPath: path + ".bak"))

    let (secondReply, secondError) = await callTool(server, name: tool, args: args)
    #expect(!secondError)
    #expect(secondReply.contains("Previous version kept as .bak."))
    #expect(FileManager.default.fileExists(atPath: path + ".bak"))
}

@Test(arguments: [("set_transcript", "transcript.srt"), ("set_summary", "summary.md")], ["copy is locked", "text is unreadable"])
func mcpReplacesNothingWhenThePreviousVersionCannotBeKept(target: (tool: String, file: String), fault: String) async throws {
    let dir = try makeRecordingFixture()
    let (server, app) = makeServer(dir: dir)
    defer { _ = app }
    let id = "2026-08-01_10-00-00"
    let path = "\(dir)/\(id)_\(target.file)"
    let current = try String(contentsOfFile: path, encoding: .utf8)
    try "older version".write(toFile: path + ".bak", atomically: true, encoding: .utf8)
    let faulty = fault == "copy is locked" ? path + ".bak" : path
    let broken: [FileAttributeKey: Any] = fault == "copy is locked" ? [.immutable: true] : [.posixPermissions: 0]
    let repaired: [FileAttributeKey: Any] = fault == "copy is locked" ? [.immutable: false] : [.posixPermissions: 0o644]
    try FileManager.default.setAttributes(broken, ofItemAtPath: faulty)
    defer {
        try? FileManager.default.setAttributes(repaired, ofItemAtPath: faulty)
        try? FileManager.default.removeItem(atPath: dir)
    }

    let (reply, isError) = await callTool(server, name: target.tool, args: [
        "id": id, "content": "1\n00:00:00,000 --> 00:00:02,000\nYou: text\n", "model": "new-author"
    ])
    try? FileManager.default.setAttributes(repaired, ofItemAtPath: faulty)

    #expect(isError)
    #expect(reply.contains("nothing was replaced"))
    #expect(try String(contentsOfFile: path, encoding: .utf8) == current)
    #expect(try String(contentsOfFile: path + ".bak", encoding: .utf8) == "older version")
    let metadata = RecordingMetadataStore.load(from: "\(dir)/\(id)_meta.yaml")
    #expect(metadata?.stt?.model != "new-author")
    #expect(metadata?.summary?.model != "new-author")
}

@Test func mcpSetSummaryWritesNothingWhenTheRecordingIsDeletedMeanwhile() async throws {
    let dir = try makeRecordingFixture()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let (server, app) = makeServer(dir: dir)
    let pipeline = MockPostRecordingPipeline()
    app.pipeline = pipeline
    var deletion = ReversibleChange()
    pipeline.whileReadingStatus = {
        deletion.deleteRecording("\(dir)/2026-08-01_10-00-00_merged.m4a", pipeline: nil)
    }

    let (reply, isError) = await callTool(server, name: "set_summary", args: ["id": "2026-08-01_10-00-00", "content": "# Late summary"])
    let files = try FileManager.default.contentsOfDirectory(atPath: dir)
    _ = deletion.revert(registry: nil)

    #expect(isError)
    #expect(reply == "Unknown recording id: 2026-08-01_10-00-00")
    #expect(files.isEmpty)
}

@Test func mcpSetSummaryRefreshesTheStoredSummaryLanguage() async throws {
    let dir = try makeRecordingFixture()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let (server, app) = makeServer(dir: dir)
    defer { _ = app }
    let id = "2026-08-01_10-00-00"
    let metaPath = "\(dir)/\(id)_meta.yaml"

    RecordingMetadataStore.saveSummaryLanguage("ru", to: metaPath)

    let english = "The group agreed to ship the mobile beta to a small set of users before general "
        + "availability, and to revisit database query optimisation next week."
    let (_, error) = await callTool(server, name: "set_summary", args: ["id": id, "content": english])
    #expect(!error)
    #expect(RecordingMetadataStore.load(from: metaPath)?.summaryLanguage == "en")

    RecordingMetadataStore.saveSummaryLanguage("ru", to: metaPath)
    let (_, stubError) = await callTool(server, name: "set_summary", args: ["id": id, "content": "# TODO"])
    #expect(!stubError)
    #expect(RecordingMetadataStore.load(from: metaPath)?.summaryLanguage == "ru")
}

@Test func mcpHTTPRequestParsing() {
    let full = Data("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:45123\r\nContent-Length: 2\r\n\r\n{}".utf8)
    let request = MCPServer.parseHTTPRequest(full)
    #expect(request?.method == "POST")
    #expect(request?.headers["host"] == "127.0.0.1:45123")
    #expect(request?.body == Data("{}".utf8))

    let partial = Data("POST /mcp HTTP/1.1\r\nContent-Length: 10\r\n\r\n{}".utf8)
    #expect(MCPServer.parseHTTPRequest(partial) == nil)

    let negative = Data("POST /mcp HTTP/1.1\r\nContent-Length: -1\r\n\r\n{}".utf8)
    #expect(MCPServer.parseHTTPRequest(negative) == nil)
}

@Test func mcpRequestGate() {
    func request(host: String = "127.0.0.1:45123", origin: String? = nil, method: String = "POST",
                 contentType: String? = "application/json", auth: String? = "Bearer secret") -> MCPServer.HTTPRequest {
        var headers = ["host": host]
        headers["origin"] = origin
        headers["content-type"] = contentType
        headers["authorization"] = auth
        return MCPServer.HTTPRequest(method: method, headers: headers, body: Data())
    }
    #expect(MCPServer.gate(request(), token: "secret") == nil)
    #expect(MCPServer.gate(request(host: "evil.example"), token: "secret") == "403 Forbidden")
    #expect(MCPServer.gate(request(origin: "https://evil.example"), token: "secret") == "403 Forbidden")
    #expect(MCPServer.gate(request(origin: "http://localhost:3000"), token: "secret") == nil)
    #expect(MCPServer.gate(request(method: "GET"), token: "secret") == "405 Method Not Allowed")
    #expect(MCPServer.gate(request(contentType: "text/plain"), token: "secret") == "415 Unsupported Media Type")
    #expect(MCPServer.gate(request(auth: "Bearer wrong"), token: "secret") == "401 Unauthorized")
    #expect(MCPServer.gate(request(auth: nil), token: "secret") == "401 Unauthorized")
}

@Test func mcpSRTValidation() {
    #expect(MCPServer.isValidSRT("1\n00:00:00,000 --> 00:00:02,000\nYou: text\n"))
    #expect(!MCPServer.isValidSRT("plain prose without timecodes"))
    #expect(!MCPServer.isValidSRT("1\n00:00 --> 00:02\ntruncated timecodes"))
    #expect(!MCPServer.isValidSRT("ok line\nbroken --> arrow line\n00:00:00,000 --> 00:00:02,000\n"))
}
// swiftlint:enable force_unwrapping force_try force_cast

@Test func mcpSpeakerAssignmentPersistsAndLearnsOnlySafeSamples() async throws {
    let dir = try makeRecordingFixture()
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let registryPath = dir + "/persons.json"
    let registry = SpeakerRegistry(storagePath: registryPath, hostVoiceprintPath: dir + "/no-host.json")
    let pipeline = MockPostRecordingPipeline()
    pipeline.speakerRegistry = registry
    var config = Config(transcriptionEnabled: false, summaryEnabled: false)
    config.workdirOverride = dir
    let app = App(config: config, micMonitor: MockMicMonitor(), factory: MockRecordingFactory(), pipeline: pipeline)
    let server = MCPServer(app: app)
    defer { _ = app }
    let id = "2026-08-01_10-00-00"
    let metaPath = "\(dir)/\(id)_meta.yaml"
    let sample: [Float] = [1] + Array(repeating: 0, count: 255)
    var meta = RecordingMetadata()
    meta.speakers = ["You": .init(), "S1": .init(embedding: sample, noAuto: true)]
    meta.diarizerSlotsUsed = 2
    try RecordingMetadataStore.save(meta, to: metaPath)

    let (_, invalid) = await callTool(server, name: "assign_speaker", args: ["id": id, "speaker": "S9", "name": "Wrong"])
    #expect(invalid)
    #expect(registry.allSpeakers().isEmpty)
    let (_, host) = await callTool(server, name: "assign_speaker", args: ["id": id, "speaker": "You", "name": "Wrong"])
    #expect(host)
    #expect(registry.allSpeakers().isEmpty)

    let (_, failed) = await callTool(server, name: "assign_speaker", args: ["id": id, "speaker": "S1", "name": "Alex"])
    #expect(!failed)
    let personId = try #require(RecordingMetadataStore.load(from: metaPath)?.speakers?["S1"]?.registryId)
    #expect(RecordingMetadataStore.load(from: metaPath)?.speakers?["S1"]?.noAuto == false)
    let reloaded = SpeakerRegistry(storagePath: registryPath, hostVoiceprintPath: dir + "/no-host.json")
    #expect(reloaded.matchSpeaker(embedding: sample)?.entry.label == "Alex")
    #expect(reloaded.matchSpeaker(embedding: sample)?.entry.id == personId)
    let (speakers, _) = await callTool(server, name: "get_speakers", args: ["id": id])
    #expect(speakers.contains(personId.uuidString))
    #expect(speakers.contains("Alex"))

    let count = registry.speaker(byId: personId)?.updateCount
    let (_, repeated) = await callTool(server, name: "assign_speaker", args: ["id": id, "speaker": "S1", "name": "Alex"])
    #expect(!repeated)
    #expect(registry.allSpeakers().count == 1)
    #expect(registry.speaker(byId: personId)?.updateCount == count)

    meta.diarizerSlotsUsed = 8
    meta.diarizerSaturated = true
    try RecordingMetadataStore.save(meta, to: metaPath)
    let (unrecognized, _) = await callTool(server, name: "get_speakers", args: ["id": id])
    #expect(!unrecognized.contains("Alex"))
    #expect(unrecognized.contains("\"labels_may_mix_voices\" : true"))
    let (_, saturated) = await callTool(server, name: "assign_speaker", args: ["id": id, "speaker": "S1", "name": "Pat"])
    #expect(!saturated)
    let patId = try #require(RecordingMetadataStore.load(from: metaPath)?.speakers?["S1"]?.registryId)
    #expect(registry.speaker(byId: patId)?.label == "Pat")
    #expect(registry.speaker(byId: patId)?.fingerprints == [])
    #expect(registry.matchSpeaker(embedding: sample)?.entry.id == personId)
}
