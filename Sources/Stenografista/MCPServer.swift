import CoreFoundation
import Foundation
import Network

public final class MCPServer: @unchecked Sendable {
    public static let port: UInt16 = 45123

    private weak var app: App?
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.pantafive.stenografista.mcp")

    public init(app: App?) {
        self.app = app
    }

    // MARK: - Auth token

    public static func authToken() -> String {
        let dir = NSHomeDirectory() + "/Library/Application Support/Stenografista"
        let path = dir + "/mcp_token"
        if let existing = try? String(contentsOfFile: path, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !existing.isEmpty {
            return existing
        }
        let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600]
        )
        return token
    }

    // MARK: - Lifecycle

    public func start() {
        queue.async {
            guard self.listener == nil else { return }
            do {
                guard let port = NWEndpoint.Port(rawValue: Self.port) else { return }
                let params = NWParameters.tcp
                params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: port)
                params.allowLocalEndpointReuse = true
                let listener = try NWListener(using: params)
                listener.newConnectionHandler = { [weak self] conn in
                    guard let self else { conn.cancel(); return }
                    conn.start(queue: self.queue)
                    self.receive(conn, buffer: Data())
                }
                listener.stateUpdateHandler = { state in
                    if case .failed(let error) = state {
                        Log.info("MCP listener failed: \(error)", tag: "MCP")
                    }
                }
                listener.start(queue: self.queue)
                self.listener = listener
                Log.info("MCP server listening on 127.0.0.1:\(Self.port)", tag: "MCP")
            } catch {
                Log.info("MCP server failed to start: \(error)", tag: "MCP")
            }
        }
    }

    public func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
        }
    }

    // MARK: - HTTP (minimal: one request per connection, Connection: close)

    private func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if let request = Self.parseHTTPRequest(buf) {
                self.respond(conn, request: request)
            } else if error != nil || isComplete || buf.count > (4 << 20) {
                conn.cancel()
            } else {
                self.receive(conn, buffer: buf)
            }
        }
    }

    struct HTTPRequest {
        let method: String
        let headers: [String: String]
        let body: Data
    }

    static func parseHTTPRequest(_ data: Data) -> HTTPRequest? {
        guard let headerEnd = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: data[..<headerEnd.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let method = lines.first?.components(separatedBy: " ").first ?? ""
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let contentLength = Int(headers["content-length"] ?? "0"),
              (0...(4 << 20)).contains(contentLength) else { return nil }
        let body = data[headerEnd.upperBound...]
        guard body.count >= contentLength else { return nil }
        return HTTPRequest(method: method, headers: headers, body: Data(body.prefix(contentLength)))
    }

    static func gate(_ request: HTTPRequest, token: String) -> String? {
        let host = request.headers["host"] ?? ""
        guard ["127.0.0.1", "localhost", "[::1]"].contains(where: { host == $0 || host.hasPrefix($0 + ":") }) else {
            return "403 Forbidden"
        }
        if let origin = request.headers["origin"],
           !["http://127.0.0.1", "http://localhost"].contains(where: { origin == $0 || origin.hasPrefix($0 + ":") }) {
            return "403 Forbidden"
        }
        guard request.method == "POST" else { return "405 Method Not Allowed" }
        guard (request.headers["content-type"] ?? "").hasPrefix("application/json") else {
            return "415 Unsupported Media Type"
        }
        guard request.headers["authorization"] == "Bearer \(token)" else { return "401 Unauthorized" }
        return nil
    }

    static let claudeDesktopClient = "claude-desktop"
    static let claudeDesktopBlockedMessage = "Stenografista has Claude Desktop turned off. Turn it on in Stenografista "
        + "Settings \u{2192} AI Agents \u{2192} Claude Desktop, or remove the extension in Claude Desktop "
        + "Settings \u{2192} Extensions."

    static func refusal(_ request: HTTPRequest, claudeDesktopBlocked: Bool) -> Data? {
        guard claudeDesktopBlocked, request.headers["x-stenografista-client"] == claudeDesktopClient,
              let message = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any],
              message["method"] as? String == "tools/call", let id = message["id"] else { return nil }
        let result: [String: Any] = ["content": [["type": "text", "text": claudeDesktopBlockedMessage]], "isError": true]
        return try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func respond(_ conn: NWConnection, request: HTTPRequest) {
        if let rejection = Self.gate(request, token: Self.authToken()) {
            send(conn, status: rejection, body: Data())
            return
        }
        if let refusal = Self.refusal(request, claudeDesktopBlocked: app?.config.claudeDesktopBlocked ?? false) {
            send(conn, status: "200 OK", body: refusal, contentType: "application/json")
            return
        }
        handleMessage(request.body) { response in
            if let response {
                self.send(conn, status: "200 OK", body: response, contentType: "application/json")
            } else {
                self.send(conn, status: "202 Accepted", body: Data())
            }
        }
    }

    private func send(_ conn: NWConnection, status: String, body: Data, contentType: String? = nil) {
        var head = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if let contentType { head += "Content-Type: \(contentType)\r\n" }
        head += "\r\n"
        conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    // MARK: - JSON-RPC dispatch

    func handleMessage(_ body: Data, completion: @escaping @Sendable (Data?) -> Void) {
        guard let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            completion(encodeError(id: NSNull(), code: -32700, message: "Parse error"))
            return
        }
        let method = obj["method"] as? String ?? ""
        guard let id = obj["id"] else {
            completion(nil)
            return
        }
        let params = obj["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            completion(encodeResult(id: id, [
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "stenografista", "version": appVersion]
            ]))
        case "ping":
            completion(encodeResult(id: id, [String: Any]()))
        case "tools/list":
            completion(encodeResult(id: id, ["tools": Self.toolDefinitions]))
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            switch name {
            case "transcribe_file":
                let path = args["path"] as? String
                Task {
                    let output = await transcribeFile(path: path)
                    completion(encodeToolResult(id: id, output))
                }
            case "start_transcription":
                completion(startTranscription(requestID: id, path: args["path"] as? String))
            case "wait_for_transcript":
                let recordingID = args["id"] as? String
                let timeout = args["timeout_seconds"]
                Task {
                    completion(await waitForTranscript(requestID: id, recordingID: recordingID, timeout: timeout))
                }
            default:
                completion(encodeToolResult(id: id, callTool(name: name, args: args)))
            }
        default:
            completion(encodeError(id: id, code: -32601, message: "Method not found: \(method)"))
        }
    }

    private func encodeToolResult(id: Any, _ output: (text: String, isError: Bool)) -> Data {
        var result: [String: Any] = ["content": [["type": "text", "text": output.text]]]
        if output.isError { result["isError"] = true }
        return encodeResult(id: id, result)
    }

    private func encodeStructuredResult(id: Any, _ payload: [String: Any]) -> Data {
        encodeResult(id: id, [
            "content": [["type": "text", "text": Self.jsonText(payload)]],
            "structuredContent": payload
        ])
    }

    private func encodeResult(id: Any, _ result: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result])) ?? Data()
    }

    private func encodeError(id: Any, code: Int, message: String) -> Data {
        let obj: [String: Any] = ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
        return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
    }

    // MARK: - Tools

    private static let maximumWaitSeconds = 30
    private static let defaultWaitSeconds = 20
    private static let maximumInlineTranscriptBytes = 16_000

    static let toolDefinitions: [[String: Any]] = [
        [
            "name": "list_recordings",
            "description": "List recorded calls, newest first: id, date, title (shown_name while there is none), source app, "
                + "STT model used, which files exist (transcript/summary/audio), "
                + "whether the user locked it against deletion.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "days": ["type": "number", "description": "Only recordings from the last N days"],
                    "limit": ["type": "number", "description": "Max entries (default 20)"]
                ]
            ]
        ],
        [
            "name": "get_transcript",
            "description": "Read the speaker-labeled transcript (SRT). For pages, start at offset_bytes 0, "
                + "append text from each JSON response and continue at next_offset_bytes until it is absent.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "Recording id"],
                    "offset_bytes": ["type": "integer", "minimum": 0, "description": "Optional UTF-8 byte offset for paged reads"]
                ],
                "required": ["id"]
            ]
        ],
        [
            "name": "transcribe_file",
            "description": "Wait for file import and return a recording id for wait_for_transcript. "
                + "For podcasts and other long files, use start_transcription to receive a job id immediately.",
            "inputSchema": [
                "type": "object",
                "properties": ["path": ["type": "string", "description": "Absolute path on the Mac running Stenografista"]],
                "required": ["path"]
            ]
        ],
        [
            "name": "start_transcription",
            "description": "Start importing a local audio or video file for transcription without waiting for import. "
                + "Pass the returned job id to wait_for_transcript. If the job id expires before you receive a recording_id, "
                + "start again with the same path to recover an existing recording.",
            "inputSchema": [
                "type": "object",
                "properties": ["path": ["type": "string", "description": "Absolute path on the Mac running Stenografista"]],
                "required": ["path"]
            ]
        ],
        [
            "name": "wait_for_transcript",
            "description": "Wait for a transcript or terminal status. Repeat while terminal is false. "
                + "Use recording_id for subsequent waits as soon as it becomes available. Pending statuses: importing, queued, waiting_for_memory, "
                + "processing, retrying. Terminal statuses: ready, cancelled, failed, no_speech, not_found. "
                + "For a ready result without inline transcript, call get_transcript using recording_id and offset_bytes: 0. "
                + "Use the returned next_offset_bytes as offset_bytes for the following page.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "Job id from start_transcription or a recording id"],
                    "timeout_seconds": [
                        "type": "number", "minimum": 0, "maximum": maximumWaitSeconds, "default": defaultWaitSeconds,
                        "description": "Maximum wait in seconds. Use 0 for a status check."
                    ]
                ],
                "required": ["id"]
            ]
        ],
        [
            "name": "get_summary",
            "description": "Markdown summary of one recording.",
            "inputSchema": [
                "type": "object",
                "properties": ["id": ["type": "string", "description": "Recording id from list_recordings"]],
                "required": ["id"]
            ]
        ],
        [
            "name": "search_recordings",
            "description": "Case-insensitive text search across titles, summaries and transcripts. "
                + "Returns matching recording ids with a snippet.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "query": ["type": "string"],
                    "days": ["type": "number", "description": "Only search the last N days"],
                    "limit": ["type": "number", "description": "Max matches (default 10)"]
                ],
                "required": ["query"]
            ]
        ],
        [
            "name": "retranscribe",
            "description": "Re-transcribe recordings with a given STT model. Replaces the current transcript and speaker "
                + "assignments, and the summary when a new one follows, and keeps no copy; "
                + "summary and title regenerate automatically. "
                + "Target specific ids OR the newest N via last. Runs in background, one at "
                + "a time — poll get_status for progress.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "model": ["type": "string", "enum": STTModel.allCases.map { $0.rawValue }],
                    "ids": ["type": "array", "items": ["type": "string"]],
                    "last": ["type": "number", "description": "Re-transcribe the newest N recordings that still have audio"],
                    "language": ["type": "string", "description": "Language code, e.g. \"ru\". Omit for auto-detect"]
                ],
                "required": ["model"]
            ]
        ],
        [
            "name": "set_transcript",
            "description": "Replace a recording's transcript with a corrected version (e.g. fixed STT errors). "
                + "Content must be a full SRT document. Preserve the existing structure — sequence numbers, "
                + "`HH:MM:SS,mmm --> HH:MM:SS,mmm` timecodes, `Speaker: text` labels — and correct only the text; "
                + "never invent speakers or content not grounded in the original. The previous version is kept "
                + "as .bak. An existing summary becomes stale — follow up with set_summary.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "Recording id from list_recordings"],
                    "content": ["type": "string", "description": "Full SRT document"],
                    "model": ["type": "string", "description": "Name of the model/agent that produced this, stored in metadata"]
                ],
                "required": ["id", "content"]
            ]
        ],
        [
            "name": "set_summary",
            "description": "Replace a recording's summary with your own (markdown). Optionally set the title "
                + "(3-7 words; skipped if the user already edited it manually).",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "Recording id from list_recordings"],
                    "content": ["type": "string", "description": "Markdown summary"],
                    "title": ["type": "string", "description": "Short title, 3-7 words"],
                    "model": ["type": "string", "description": "Name of the model/agent that produced this, stored in metadata"]
                ],
                "required": ["id", "content"]
            ]
        ],
        [
            "name": "list_persons",
            "description": "List known people and their IDs for speaker assignment. Voiceprints stay private.",
            "inputSchema": ["type": "object", "properties": [String: Any]()]
        ],
        [
            "name": "get_speakers",
            "description": "Speaker labels, manual assignments and automatic matches as shown in the app. "
                + "Read the transcript before assigning a person; a label may contain several voices.",
            "inputSchema": [
                "type": "object",
                "properties": ["id": ["type": "string", "description": "Recording id"]],
                "required": ["id"]
            ]
        ],
        [
            "name": "assign_speaker",
            "description": "Manually assign one transcript speaker label to a person, as in the app. "
                + "Supply person_id from list_persons OR name to create/reuse a person. "
                + "Only assign when the entire label has an unambiguous identity supported by the conversation. "
                + "Learns the voiceprint when safe; saturated recordings never teach the voice registry. "
                + "Host assignment is not supported. Does not rewrite transcript text or summaries.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "Recording id"],
                    "speaker": ["type": "string", "description": "Exact transcript label from get_speakers, e.g. S2"],
                    "person_id": ["type": "string", "description": "Existing person UUID"],
                    "name": ["type": "string", "description": "Person name, only when person_id is omitted"]
                ],
                "required": ["id", "speaker"]
            ]
        ],
        [
            "name": "get_status",
            "description": "Pipeline status: what is being transcribed/summarized now and what is queued.",
            "inputSchema": ["type": "object", "properties": [String: Any]()]
        ]
    ]

    public static var setupSnippets: [(label: String, snippet: String)] {
        setupSnippets(token: authToken())
    }

    static func setupSnippets(token: String) -> [(label: String, snippet: String)] {
        let url = "http://127.0.0.1:\(port)/mcp"
        return [
            ("Claude Code",
             "claude mcp add --transport http stenografista \(url) --header \"Authorization: Bearer \(token)\""),
            ("Codex — add to ~/.codex/config.toml",
             "[mcp_servers.stenografista]\nurl = \"\(url)\"\nhttp_headers = { \"Authorization\" = \"Bearer \(token)\" }"),
            ("Cursor — add to ~/.cursor/mcp.json",
             "{\n  \"mcpServers\": {\n    \"stenografista\": {\n      \"url\": \"\(url)\",\n"
             + "      \"headers\": { \"Authorization\": \"Bearer \(token)\" }\n    }\n  }\n}"),
            ("Endpoint URL + token", "\(url)\nAuthorization: Bearer \(token)")
        ]
    }

    private func callTool(name: String, args: [String: Any]) -> (String, Bool) {
        guard let app else { return ("App is shutting down", true) }
        let dir = app.config.resolvedOutputDirectory
        switch name {
        case "list_recordings": return listRecordings(dir: dir, args: args)
        case "get_transcript":
            guard let offset = args["offset_bytes"] else { return readDerivedFile(dir: dir, args: args, suffix: "transcript.srt") }
            guard let id = args["id"] as? String, Self.validId(id) else { return ("Invalid or missing id", true) }
            return Self.transcriptPage(path: "\(dir)/\(id)_transcript.srt", offset: offset)
        case "get_summary": return readDerivedFile(dir: dir, args: args, suffix: "summary.md")
        case "search_recordings": return searchRecordings(dir: dir, args: args)
        case "retranscribe": return retranscribe(app: app, dir: dir, args: args)
        case "set_transcript": return setDerived(app: app, dir: dir, args: args, kind: .transcript)
        case "set_summary": return setDerived(app: app, dir: dir, args: args, kind: .summary)
        case "list_persons": return listPersons(app: app)
        case "get_speakers", "assign_speaker": return speakerTool(name: name, app: app, dir: dir, args: args)
        case "get_status": return status(app: app)
        default: return ("Unknown tool: \(name)", true)
        }
    }

    private func transcribeFile(path: String?) async -> (String, Bool) {
        guard let url = Self.localMediaURL(path) else {
            return ("path must be an absolute file path on the Mac running Stenografista", true)
        }
        guard let app else { return ("App is shutting down", true) }
        do {
            let id = try await app.importMediaFile(at: url)
            return (Self.jsonText(["id": id]), false)
        } catch {
            return (error.localizedDescription, true)
        }
    }

    private static func localMediaURL(_ path: String?) -> URL? {
        guard let path, path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        return URL(fileURLWithPath: path)
    }

    private func startTranscription(requestID: Any, path: String?) -> Data {
        guard let url = Self.localMediaURL(path) else {
            return encodeToolResult(id: requestID, ("path must be an absolute file path on the Mac running Stenografista", true))
        }
        guard let app else { return encodeToolResult(id: requestID, ("App is shutting down", true)) }
        do {
            let jobID = try app.mediaImportJobs.start(at: url) { url in try await app.importMediaForTranscription(at: url) }
            return encodeStructuredResult(id: requestID, ["id": jobID.uuidString, "status": "importing", "terminal": false])
        } catch {
            return encodeToolResult(id: requestID, (error.localizedDescription, true))
        }
    }

    private enum TranscriptStatus: String {
        case importing, queued, processing, retrying, ready, cancelled, failed
        case waitingForMemory = "waiting_for_memory"
        case noSpeech = "no_speech"
        case notFound = "not_found"

        var isPending: Bool {
            switch self {
            case .importing, .queued, .waitingForMemory, .processing, .retrying: return true
            case .ready, .cancelled, .failed, .noSpeech, .notFound: return false
            }
        }
    }

    private struct TranscriptSnapshot {
        let status: TranscriptStatus
        var recordingID: String?
        var transcript: String?
        var transcriptBytes: Int?
        var error: String?
        var progress: String?

        func payload(id: String) -> [String: Any] {
            var fields: [String: Any] = ["id": id, "status": status.rawValue, "terminal": !status.isPending]
            fields["recording_id"] = recordingID
            fields["transcript"] = transcript
            fields["transcript_bytes"] = transcriptBytes
            fields["error"] = error
            fields["progress"] = progress
            if status == .ready, transcript == nil {
                fields["retrieve_with"] = "get_transcript"
            }
            return fields
        }
    }

    private func waitForTranscript(requestID: Any, recordingID: String?, timeout: Any?) async -> Data {
        guard let id = recordingID, Self.validId(id) else {
            return encodeToolResult(id: requestID, ("Invalid or missing id", true))
        }
        let limit = Double(Self.maximumWaitSeconds)
        let rawTimeout = timeout ?? Double(Self.defaultWaitSeconds)
        guard CFGetTypeID(rawTimeout as CFTypeRef) != CFBooleanGetTypeID(),
              let seconds = rawTimeout as? Double, (0...limit).contains(seconds) else {
            return encodeToolResult(id: requestID, ("timeout_seconds must be a number between 0 and \(Self.maximumWaitSeconds)", true))
        }
        guard let app else { return encodeToolResult(id: requestID, ("App is shutting down", true)) }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(seconds)
        while true {
            let snapshot = Self.transcriptSnapshot(app: app, id: id)
            let remaining = clock.now.duration(to: deadline)
            if !snapshot.status.isPending || remaining <= .zero {
                return encodeStructuredResult(id: requestID, snapshot.payload(id: id))
            }
            do {
                try await clock.sleep(for: min(remaining, .milliseconds(250)))
            } catch {
                return encodeToolResult(id: requestID, ("Transcript wait was cancelled", true))
            }
        }
    }

    private static func transcriptSnapshot(app: App, id: String) -> TranscriptSnapshot {
        guard let jobID = UUID(uuidString: id) else { return recordingTranscriptSnapshot(app: app, id: id) }
        switch app.mediaImportJobs.status(of: jobID) {
        case .importing:
            return TranscriptSnapshot(status: .importing)
        case .imported(let recordingID):
            return recordingTranscriptSnapshot(app: app, id: recordingID)
        case .failed(let message):
            return TranscriptSnapshot(status: .failed, error: message)
        case nil:
            return TranscriptSnapshot(status: .notFound, error: "Import job not found")
        }
    }

    private static func recordingTranscriptSnapshot(app: App, id: String) -> TranscriptSnapshot {
        let mergedPath = "\(app.config.resolvedOutputDirectory)/\(id)_merged.m4a"
        let transcriptPath = PathUtils.transcriptPath(for: mergedPath)
        let pipeline = app.pipeline?.cachedStatus
        let metadata = RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))
        let state = transcriptStatus(
            mergedPath: mergedPath, transcriptPath: transcriptPath, pipeline: pipeline,
            metadata: metadata, enabled: app.config.transcriptionEnabled
        )
        var snapshot = state
        snapshot.recordingID = id
        return snapshot
    }

    private static func transcriptStatus(
        mergedPath: String, transcriptPath: String, pipeline: PostRecordingPipeline.Status?,
        metadata: RecordingMetadata?, enabled: Bool
    ) -> TranscriptSnapshot {
        if let snapshot = readTranscriptSnapshot(path: transcriptPath, noSpeechReason: metadata?.processing?.lastReason) {
            return snapshot
        }
        if pipeline?.currentMergedPath == mergedPath, pipeline?.isTranscribing == true || pipeline?.isMerging == true {
            return TranscriptSnapshot(status: .processing, progress: pipeline?.progressStatus?.compactText)
        }
        if metadata?.pipelineCancelled == true || pipeline?.cancelledPaths.contains(mergedPath) == true {
            return TranscriptSnapshot(status: .cancelled, error: "Transcription was cancelled")
        }
        if metadata?.processing?.terminal == .noSpeech {
            return TranscriptSnapshot(status: .noSpeech, error: metadata?.processing?.lastReason ?? "No speech detected")
        }
        if metadata?.processing?.terminal == .failed {
            return TranscriptSnapshot(status: .failed, error: metadata?.processing?.lastReason ?? "Transcription failed")
        }
        guard FileManager.default.fileExists(atPath: mergedPath) else {
            return TranscriptSnapshot(status: .notFound, error: "Recording not found")
        }
        if !enabled {
            return TranscriptSnapshot(status: .failed, error: "Transcription is disabled")
        }
        if pipeline?.memoryDeferredPaths.contains(mergedPath) == true || pipeline?.transcriptionMemoryAvailable == false {
            return TranscriptSnapshot(status: .waitingForMemory)
        }
        if pipeline?.failedPaths.contains(mergedPath) == true {
            return TranscriptSnapshot(status: .retrying, error: "The latest transcription attempt failed")
        }
        return TranscriptSnapshot(status: .queued)
    }

    private static func readTranscriptSnapshot(path: String, noSpeechReason: String?) -> TranscriptSnapshot? {
        let file = URL(fileURLWithPath: path)
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize else { return nil }
        if size > maximumInlineTranscriptBytes {
            return TranscriptSnapshot(status: .ready, transcriptBytes: size)
        }
        guard let data = try? Data(contentsOf: file), let text = String(data: data, encoding: .utf8) else {
            return TranscriptSnapshot(status: .failed, error: "Could not read the transcript")
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return TranscriptSnapshot(status: .noSpeech, error: noSpeechReason ?? "No speech detected")
        }
        let inlineText = data.count <= maximumInlineTranscriptBytes ? text : nil
        return TranscriptSnapshot(status: .ready, transcript: inlineText, transcriptBytes: data.count)
    }

    private static func validId(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private static func intArg(_ args: [String: Any], _ key: String) -> Int? {
        (args[key] as? Int) ?? (args[key] as? Double).map(Int.init)
    }

    static func isValidSRT(_ content: String) -> Bool {
        let timecode = #"^\d{2}:\d{2}:\d{2},\d{3} --> \d{2}:\d{2}:\d{2},\d{3}"#
        let arrowLines = content.components(separatedBy: .newlines).filter { $0.contains("-->") }
        guard !arrowLines.isEmpty else { return false }
        return arrowLines.allSatisfy {
            $0.trimmingCharacters(in: .whitespaces).range(of: timecode, options: .regularExpression) != nil
        }
    }

    private func scan(dir: String, args: [String: Any]) -> [RecordingItem] {
        var items = RecordingItem.scanDirectory(dir, registry: app?.pipeline?.speakerRegistry)
        if let days = (args["days"] as? Double) ?? (args["days"] as? Int).map(Double.init) {
            let cutoff = Date().addingTimeInterval(-days * 86400)
            items = items.filter { $0.timestamp >= cutoff }
        }
        return items
    }

    private func listRecordings(dir: String, args: [String: Any]) -> (String, Bool) {
        let limit = Self.intArg(args, "limit") ?? 20
        let items = scan(dir: dir, args: args).prefix(max(1, limit))
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        let list: [[String: Any]] = items.map { item in
            let meta = RecordingMetadataStore.load(from: PathUtils.metaPath(for: item.mergedPath))
            var entry: [String: Any] = [
                "id": item.timestampString,
                "date": fmt.string(from: item.timestamp),
                "has_transcript": item.hasTranscript,
                "has_summary": item.hasSummary,
                "has_audio": item.hasAudio,
                "locked": item.isLocked
            ]
            entry["title"] = meta?.title
            entry["shown_name"] = item.title == nil ? item.name : nil
            entry["date_source"] = item.dateSource?.rawValue
            entry["source_app"] = meta?.sourceApp?.displayName
            entry["stt_model"] = meta?.stt?.model
            return entry
        }
        return (Self.jsonText(list), false)
    }

    private func readDerivedFile(dir: String, args: [String: Any], suffix: String) -> (String, Bool) {
        guard let id = args["id"] as? String, Self.validId(id) else {
            return ("Invalid or missing id", true)
        }
        let path = "\(dir)/\(id)_\(suffix)"
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else {
            return ("No \(suffix) for recording \(id)", true)
        }
        return (content, false)
    }

    private func searchRecordings(dir: String, args: [String: Any]) -> (String, Bool) {
        guard let query = (args["query"] as? String)?.lowercased(), !query.isEmpty else {
            return ("Missing query", true)
        }
        let limit = Self.intArg(args, "limit") ?? 10
        var matches: [[String: Any]] = []
        for item in scan(dir: dir, args: args) {
            guard matches.count < limit else { break }
            let sources: [(String, String?)] = [
                ("title", item.name),
                ("summary", try? String(contentsOfFile: item.summaryPath, encoding: .utf8)),
                ("transcript", try? String(contentsOfFile: item.transcriptPath, encoding: .utf8))
            ]
            for (label, text) in sources {
                guard let text, let range = text.lowercased().range(of: query) else { continue }
                let lower = text.index(range.lowerBound, offsetBy: -120, limitedBy: text.startIndex) ?? text.startIndex
                let upper = text.index(range.upperBound, offsetBy: 120, limitedBy: text.endIndex) ?? text.endIndex
                var entry: [String: Any] = [
                    "id": item.timestampString,
                    "matched_in": label,
                    "snippet": String(text[lower..<upper])
                ]
                entry["title"] = item.title
                entry["shown_name"] = item.title == nil ? item.name : nil
                matches.append(entry)
                break
            }
        }
        return (matches.isEmpty ? "No matches for \"\(query)\"" : Self.jsonText(matches), false)
    }

    private func retranscribe(app: App, dir: String, args: [String: Any]) -> (String, Bool) {
        guard let requested = args["model"] as? String, let model = STTModel(storedValue: requested) else {
            let valid = STTModel.allCases.map { $0.rawValue }.joined(separator: ", ")
            return ("Invalid model. Valid models: \(valid)", true)
        }
        if let reason = model.unsupportedReason() { return (reason, true) }
        let modelRaw = model.rawValue
        let language = args["language"] as? String

        var targets: [RecordingItem] = []
        let all = RecordingItem.scanDirectory(dir)
        if let ids = args["ids"] as? [String] {
            let byId = Dictionary(uniqueKeysWithValues: all.map { ($0.timestampString, $0) })
            for id in ids {
                guard Self.validId(id), let item = byId[id] else { return ("Unknown recording id: \(id)", true) }
                guard item.hasAudio else { return ("Recording \(id) has no audio file — cannot re-transcribe", true) }
                targets.append(item)
            }
        } else if let last = Self.intArg(args, "last"), last > 0 {
            targets = Array(all.filter { $0.hasAudio }.prefix(last))
        }
        guard !targets.isEmpty else {
            return ("Nothing to re-transcribe: pass ids or last (recordings must still have audio)", true)
        }

        for item in targets {
            app.retranscribeRecording(
                mergedPath: item.mergedPath,
                settings: RecordingMetadata.STTSettings(model: modelRaw, language: language)
            )
            // Main-thread-only cache (asserts otherwise); we're on the MCP queue.
            DispatchQueue.main.async { RecordingContentCache.invalidate(for: item.mergedPath) }
        }
        let ids = targets.map { $0.timestampString }.joined(separator: ", ")
        let followUp = app.config.summaryEnabled
            ? "Summaries and titles regenerate after each"
            : "Summaries are turned off in settings, so no summaries are written"
        return ("Queued \(targets.count) recording(s) for re-transcription with \(modelRaw): \(ids). "
            + "\(followUp); poll get_status for progress. Note: the queue "
            + "is in-memory — if the app quits before a recording is processed, it will be re-transcribed "
            + "with the app's default model instead.", false)
    }

    private enum DerivedKind {
        case transcript, summary
    }

    static func detectedSummaryLanguage(of content: String) -> String? {
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 40 else { return nil }
        return SummaryPipeline.detectLanguage(text)
    }

    private func setDerived(app: App, dir: String, args: [String: Any], kind: DerivedKind) -> (String, Bool) {
        guard let id = args["id"] as? String, Self.validId(id) else { return ("Invalid or missing id", true) }
        guard let content = args["content"] as? String, !content.isEmpty else { return ("Missing content", true) }
        let mergedPath = "\(dir)/\(id)_merged.m4a"
        let targetPath = kind == .transcript
            ? PathUtils.transcriptPath(for: mergedPath)
            : PathUtils.summaryPath(for: mergedPath)
        guard FileManager.default.fileExists(atPath: mergedPath)
                || FileManager.default.fileExists(atPath: PathUtils.transcriptPath(for: mergedPath)) else {
            return ("Unknown recording id: \(id)", true)
        }
        if let status = app.pipeline?.cachedStatus,
           status.currentMergedPath == mergedPath
            || status.queuedRetranscribePaths.contains(mergedPath)
            || status.queuedResummarizePaths.contains(mergedPath) {
            return ("Recording \(id) is being processed by the pipeline — retry when get_status shows it idle", true)
        }
        if kind == .transcript, !Self.isValidSRT(content) {
            return ("content must be a full SRT document: every timecode line matching "
                + "`HH:MM:SS,mmm --> HH:MM:SS,mmm`, at least one present", true)
        }

        var keptNote = ""
        do {
            try RecordingFiles.write(to: targetPath) {
                if FileManager.default.fileExists(atPath: targetPath) {
                    try Data(contentsOf: URL(fileURLWithPath: targetPath))
                        .write(to: URL(fileURLWithPath: targetPath + ".bak"), options: .atomic)
                    keptNote = " Previous version kept as .bak."
                }
                try content.write(toFile: targetPath, atomically: true, encoding: .utf8)
            }
        } catch is CancellationError {
            return ("Unknown recording id: \(id)", true)
        } catch {
            return ("Failed to write file, nothing was replaced: \(error.localizedDescription)", true)
        }

        let model = args["model"] as? String ?? "external-agent"
        let metaPath = PathUtils.metaPath(for: mergedPath)
        var titleNote = ""
        switch kind {
        case .transcript:
            RecordingMetadataStore.setSTTSettings(
                RecordingMetadata.STTSettings(model: model, language: nil), at: metaPath)
            RecordingMetadataStore.setCallNames(nil, at: metaPath)
            CallIdentityMatcher.apply(mergedPath: mergedPath)
        case .summary:
            RecordingMetadataStore.setSummarySettings(
                RecordingMetadata.SummarySettings(model: model, language: nil, customPrompt: nil), at: metaPath)
            if let language = Self.detectedSummaryLanguage(of: content) {
                RecordingMetadataStore.saveSummaryLanguage(language, to: metaPath)
            }
            if let title = args["title"] as? String, !title.isEmpty {
                let written = RecordingMetadataStore.savePipelineTitle(title, to: metaPath)
                titleNote = written ? " Title updated." : " Existing title kept."
            }
        }

        // Main-thread-only cache (asserts otherwise); the notification refreshes open windows.
        DispatchQueue.main.async { RecordingContentCache.invalidate(for: mergedPath) }
        NotificationCenter.default.post(name: App.pipelineDidCompleteWorkNotification, object: nil)
        let what = kind == .transcript ? "Transcript" : "Summary"
        var staleNote = ""
        if kind == .transcript, FileManager.default.fileExists(atPath: PathUtils.summaryPath(for: mergedPath)) {
            staleNote = " The existing summary was built from the old transcript and is now stale — "
                + "write a corrected one with set_summary."
        }
        return ("\(what) for \(id) replaced (author: \(model)).\(keptNote)\(titleNote)\(staleNote)", false)
    }

    private func listPersons(app: App) -> (String, Bool) {
        guard let registry = app.pipeline?.speakerRegistry else { return ("Speaker registry unavailable", true) }
        let people: [[String: Any]] = registry.allSpeakers()
            .filter { !$0.isHost && $0.label != nil }
            .sorted { ($0.label ?? "") < ($1.label ?? "") }
            .map { ["id": $0.id.uuidString, "name": $0.label ?? "", "voice_samples": $0.fingerprints.count] }
        return (Self.jsonText(people), false)
    }

    private static func speakerInfo(_ pill: RecordingManagerWindow.PillModel) -> [String: Any] {
        var row: [String: Any] = [
            "labels": pill.transcriptLabels, "display_name": pill.displayName,
            "is_host": pill.isHost, "auto_match_vetoed": pill.noAuto,
            "labels_may_mix_voices": pill.labelsMayMixVoices,
            "has_voice_sample": pill.embedding?.isEmpty == false
        ]
        row["person_id"] = pill.registryId?.uuidString
        if let match = pill.autoMatch {
            row["auto_match"] = ["person_id": match.id.uuidString, "similarity": match.confidence]
        }
        return row
    }

    private func speakerTool(name: String, app: App, dir: String, args: [String: Any]) -> (String, Bool) {
        guard let id = args["id"] as? String, Self.validId(id),
              let item = RecordingItem.scanDirectoryFast(dir).first(where: { $0.timestampString == id }) else {
            return ("Unknown recording id", true)
        }
        guard let registry = app.pipeline?.speakerRegistry else { return ("Speaker registry unavailable", true) }
        let metaPath = PathUtils.metaPath(for: item.mergedPath)
        guard let metadata = RecordingMetadataStore.load(from: metaPath), item.hasTranscript else {
            return ("Recording has no completed transcript or metadata", true)
        }
        let pills = RecordingManagerWindow.buildPillModels(
            metadata: metadata, transcriptPath: item.transcriptPath, registry: registry, hostName: app.config.hostName
        )
        if name == "get_speakers" {
            return (Self.jsonText(["id": id, "speakers": pills.map(Self.speakerInfo)]), false)
        }
        let status = app.pipeline?.cachedStatus
        guard status?.currentMergedPath != item.mergedPath,
              !(status?.queuedRetranscribePaths.contains(item.mergedPath) ?? false) else {
            return ("Recording is being processed or queued; wait before assigning speakers", true)
        }
        guard let label = args["speaker"] as? String,
              let pill = pills.first(where: { $0.transcriptLabels.contains(label) }), !pill.isHost else {
            return ("Unknown or host speaker label; use get_speakers", true)
        }
        guard (args["person_id"] != nil) != (args["name"] != nil) else {
            return ("Supply exactly one of person_id or name", true)
        }
        let existingId: UUID?
        let newName: String
        switch Self.chosenPerson(args: args, registry: registry) {
        case .failure(let message): return (message.text, true)
        case .success(let person): (existingId, newName) = person
        }
        let embedding = metadata.allowsAutomaticNames ? metadata.speakers?[label]?.embedding : nil
        var assignedId: UUID?
        let change = ReversibleChange.record(registry: registry) { change in
            let personId = existingId ?? registry.addSpeaker(embedding: [], label: newName, isHost: false)
            let alreadyAssigned = metadata.speakers?[label]?.registryId == personId
            guard RecordingMetadataStore.mutateSpeakers(at: metaPath, { speakers in
                var speaker = speakers[label] ?? RecordingMetadata.SpeakerMeta()
                speaker.registryId = personId
                speaker.noAuto = false
                speakers[label] = speaker
            }) else {
                if existingId == nil { registry.removeSpeaker(id: personId) }
                return
            }
            if !alreadyAssigned, let embedding, !embedding.isEmpty {
                registry.addFingerprint(id: personId, embedding: embedding)
            }
            CallVoiceEnrollment.linkAssignedLabels(
                [label], mergedPath: item.mergedPath, personId: personId, registry: registry, recordingsDirectory: dir
            )
            change.actionName = "Assign Speaker"
            change.title = "Assigned \(label) in \(id) to \(registry.speaker(byId: personId)?.label ?? "")."
            assignedId = personId
        }
        if !change.isEmpty { ChangeJournal(directory: dir).append(.done, change, source: "mcp") }
        guard let personId = assignedId else { return ("Could not save speaker assignment", true) }
        registry.flushPendingSaves()
        DispatchQueue.main.async {
            RecordingContentCache.invalidate(for: item.mergedPath)
            NotificationCenter.default.post(name: SpeakerRegistry.didChangeNotification, object: nil)
        }
        return (Self.jsonText([
            "id": id, "speaker": label, "person_id": personId.uuidString,
            "name": registry.speaker(byId: personId)?.label ?? "",
            "voice_sample_eligible": embedding?.isEmpty == false
        ]), false)
    }

    private struct ToolError: Error {
        let text: String
    }

    private static func chosenPerson(
        args: [String: Any], registry: SpeakerRegistering
    ) -> Result<(existingId: UUID?, newName: String), ToolError> {
        if let rawId = args["person_id"] as? String {
            guard let uuid = UUID(uuidString: rawId), let entry = registry.speaker(byId: uuid),
                  !entry.isHost, entry.label != nil else { return .failure(ToolError(text: "Unknown person_id or host person")) }
            return .success((uuid, ""))
        }
        guard let rawName = args["name"] as? String else { return .failure(ToolError(text: "name must be a string")) }
        let personName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !personName.isEmpty else { return .failure(ToolError(text: "name must not be empty")) }
        let matches = registry.allSpeakers().filter { !$0.isHost && $0.label == personName }
        guard matches.count <= 1 else { return .failure(ToolError(text: "Several people have that name; supply person_id")) }
        return .success((matches.first?.id, personName))
    }

    private func status(app: App) -> (String, Bool) {
        let pipelineStatus = app.pipeline?.cachedStatus
        var info: [String: Any] = [
            "recording": app.state == .recording || app.state == .stopping,
            "transcribing": pipelineStatus?.isTranscribing ?? false,
            "summarizing": pipelineStatus?.isSummarizing ?? false,
            "merging": pipelineStatus?.isMerging ?? false,
            "queued_retranscribe": (pipelineStatus?.queuedRetranscribePaths ?? [])
                .map { PathUtils.timestampPrefix(fromMergedFilename: URL(fileURLWithPath: $0).lastPathComponent) },
            "memory_deferred_count": pipelineStatus?.memoryDeferredCount ?? 0
        ]
        if let current = pipelineStatus?.currentMergedPath {
            info["current"] = PathUtils.timestampPrefix(fromMergedFilename: URL(fileURLWithPath: current).lastPathComponent)
        }
        return (Self.jsonText(info), false)
    }

    static func jsonText(_ obj: Any) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]
        ) else { return "{}" }
        return String(bytes: data, encoding: .utf8) ?? "{}"
    }
}

// MARK: - App integration

extension App {
    public func setMCPServerEnabled(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self._config.mcpServerEnabled = enabled
            self._cachedConfig = self._config
            ConfigStore.save(self._config)
            if enabled {
                self.startMCPServerIfNeeded()
            } else {
                self.mcpServer?.stop()
                self.mcpServer = nil
            }
            self.notifyStateChange()
        }
    }

    public func setClaudeDesktopBlocked(_ blocked: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self._config.claudeDesktopBlocked = blocked
            self._cachedConfig = self._config
            ConfigStore.save(self._config)
            self.notifyStateChange()
        }
    }

    /// Must be called on `queue`.
    func startMCPServerIfNeeded() {
        guard mcpServer == nil, _config.mcpServerEnabled else { return }
        let server = MCPServer(app: self)
        server.start()
        mcpServer = server
    }
}
