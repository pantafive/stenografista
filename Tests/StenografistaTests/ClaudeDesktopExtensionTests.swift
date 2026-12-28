import Foundation
@testable import MCPBridge
import Network
import Testing

@testable import Stenografista

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [[String: Any]] = []

    func append(_ data: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        lock.withLock { items.append(object) }
    }

    var all: [[String: Any]] { lock.withLock { items } }
}

private func run(_ bridge: MCPBridge, _ message: String) async {
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        bridge.handle(line: Data(message.utf8)) { done.resume() }
    }
}

private func makeDirectory() throws -> String {
    let path = NSTemporaryDirectory() + "claude-desktop-extension-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    return path
}

@Test func bridgeAnswersHandshakeAndReportsToolErrorsWhenAppIsDown() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let tokenPath = directory + "/mcp_token"
    try "secret".write(toFile: tokenPath, atomically: true, encoding: .utf8)
    let lines = Lines()
    let closedPort = try #require(URL(string: "http://127.0.0.1:9/mcp"))
    let bridge = MCPBridge(endpoint: closedPort, tokenPath: tokenPath,
                           offlineTools: [["name": "list_recordings"]]) { lines.append($0) }

    await run(bridge, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#)
    await run(bridge, #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
    await run(bridge, #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
    await run(bridge, #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_recordings"}}"#)

    let replies = lines.all
    #expect(replies.count == 3)
    let initialize = replies.first { $0["id"] as? Int == 1 }?["result"] as? [String: Any]
    #expect(initialize?["protocolVersion"] as? String == "2025-03-26")
    let tools = replies.first { $0["id"] as? Int == 2 }?["result"] as? [String: Any]
    #expect((tools?["tools"] as? [[String: Any]])?.first?["name"] as? String == "list_recordings")
    let call = replies.first { $0["id"] as? Int == 3 }?["result"] as? [String: Any]
    #expect(call?["isError"] as? Bool == true)
    let text = (call?["content"] as? [[String: Any]])?.first?["text"] as? String
    #expect(text == MCPBridge.Failure.unreachable.message)
}

@Test func bridgeDoesNotCreateMissingToken() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let tokenPath = directory + "/mcp_token"
    let lines = Lines()
    let bridge = MCPBridge(tokenPath: tokenPath, offlineTools: []) { lines.append($0) }

    await run(bridge, #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"get_status"}}"#)

    let call = lines.all.first?["result"] as? [String: Any]
    let text = (call?["content"] as? [[String: Any]])?.first?["text"] as? String
    #expect(text == MCPBridge.Failure.missingToken.message)
    #expect(!FileManager.default.fileExists(atPath: tokenPath))
}

@Test func bridgeMapsHTTPStatuses() throws {
    let url = try #require(URL(string: "http://127.0.0.1:45123/mcp"))
    func outcome(_ status: Int, _ body: String = "") -> MCPBridge.Outcome {
        MCPBridge.outcome(data: Data(body.utf8),
                          response: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil),
                          error: nil)
    }
    guard case .response = outcome(200, "{}") else { Issue.record("200 with body"); return }
    guard case .accepted = outcome(202) else { Issue.record("202"); return }
    guard case .failure(.rejected(401)) = outcome(401) else { Issue.record("401"); return }
    guard case .failure(.unreachable) = MCPBridge.outcome(data: nil, response: nil, error: URLError(.cannotConnectToHost)) else {
        Issue.record("refused")
        return
    }
}

@Test func extensionPackageFilesMatchServerTools() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(atPath: directory) }
    try ClaudeDesktopExtension.writePackageFiles(to: directory)

    let manifest = try #require(JSONSerialization.jsonObject(
        with: Data(contentsOf: URL(fileURLWithPath: directory + "/manifest.json"))) as? [String: Any])
    #expect(manifest["version"] as? String == ClaudeDesktopExtension.version)
    #expect(manifest["name"] as? String == ClaudeDesktopExtension.name)
    #expect((manifest["author"] as? [String: Any])?["name"] as? String == ClaudeDesktopExtension.authorName)
    let server = try #require(manifest["server"] as? [String: Any])
    #expect(server["type"] as? String == "binary")
    let names = MCPServer.toolDefinitions.compactMap { $0["name"] as? String }
    #expect((manifest["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == names)
    let offline = MCPBridge.loadTools(from: URL(fileURLWithPath: directory + "/server/mcp-tools.json"))
    #expect(offline.compactMap { ($0 as? [String: Any])?["name"] as? String } == names)
}

@Test func extensionStateReadsInstallAndSettings() throws {
    let home = try makeDirectory()
    defer { try? FileManager.default.removeItem(atPath: home) }
    let claude = URL(fileURLWithPath: "/Applications/Claude.app")
    let package = URL(fileURLWithPath: "/tmp/Stenografista.mcpb")
    let installer = ClaudeDesktopExtension(home: home, claudeApp: { claude }, package: { package })

    #expect(ClaudeDesktopExtension(home: home, claudeApp: { nil }, package: { package }).state() == .claudeMissing)
    #expect(ClaudeDesktopExtension(home: home, claudeApp: { claude }, package: { nil }).state() == .packageMissing)
    #expect(installer.state() == .notInstalled)

    let folder = URL(fileURLWithPath: installer.installedManifestPath).deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try #"{"version":"1.9.0"}"#.write(toFile: installer.installedManifestPath, atomically: true, encoding: .utf8)
    #expect(installer.state(bundledVersion: "1.9.0") == .installed(version: "1.9.0", enabledInClaude: false, update: nil))

    let settings = URL(fileURLWithPath: installer.settingsPath)
    try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
    try #"{"isEnabled":true}"#.write(to: settings, atomically: true, encoding: .utf8)
    #expect(installer.state(bundledVersion: "1.10.0") == .installed(version: "1.9.0", enabledInClaude: true, update: "1.10.0"))
    #expect(ClaudeDesktopExtension(home: home, claudeApp: { claude }, package: { nil }).state(bundledVersion: "1.10.0")
        == .installed(version: "1.9.0", enabledInClaude: true, update: nil))

    try #"{"isEnabled":true,"orgBlockedReason":"policy"}"#.write(to: settings, atomically: true, encoding: .utf8)
    #expect(!installer.isEnabledInClaude)
    #expect(ClaudeDesktopExtension.extensionID == "local.mcpb.pantafive.stenografista")
}

@Test func extensionRowFollowsInstallAndBlock() {
    let current = ClaudeDesktopExtension.State.installed(version: "1.0.0", enabledInClaude: true, update: nil)
    let outdated = ClaudeDesktopExtension.State.installed(version: "1.0.0", enabledInClaude: true, update: "1.1.0")
    let disabled = ClaudeDesktopExtension.State.installed(version: "1.0.0", enabledInClaude: false, update: nil)

    #expect(ClaudeDesktopExtension.row(for: current, blocked: false, installing: false)
        == .init(isOn: true, isEnabled: true, detail: nil, showsUpdate: false))
    #expect(ClaudeDesktopExtension.row(for: outdated, blocked: false, installing: false)
        == .init(isOn: true, isEnabled: true, detail: "Version 1.0.0 installed, 1.1.0 available", showsUpdate: true))

    let blocked = ClaudeDesktopExtension.row(for: outdated, blocked: true, installing: false)
    #expect(!blocked.isOn && !blocked.showsUpdate)
    #expect(blocked.detail?.contains("Extensions") == true)
    #expect(!ClaudeDesktopExtension.row(for: disabled, blocked: false, installing: false).isOn)

    #expect(ClaudeDesktopExtension.row(for: .notInstalled, blocked: false, installing: true)
        == .init(isOn: false, isEnabled: true, detail: "Finish the install in Claude Desktop", showsUpdate: false))
    #expect(ClaudeDesktopExtension.row(for: .notInstalled, blocked: false, installing: false).detail == nil)
    #expect(!ClaudeDesktopExtension.row(for: .claudeMissing, blocked: false, installing: false).isEnabled)
}

@Test func serverRefusesBlockedClaudeDesktopToolCalls() throws {
    func request(_ method: String, client: String?) -> MCPServer.HTTPRequest {
        var headers = ["content-type": "application/json"]
        headers[MCPBridge.clientHeader.lowercased()] = client
        let body = #"{"jsonrpc":"2.0","id":7,"method":"\#(method)","params":{}}"#
        return MCPServer.HTTPRequest(method: "POST", headers: headers, body: Data(body.utf8))
    }

    let refusal = try #require(MCPServer.refusal(request("tools/call", client: "claude-desktop"), claudeDesktopBlocked: true))
    let message = try #require(try JSONSerialization.jsonObject(with: refusal) as? [String: Any])
    let result = try #require(message["result"] as? [String: Any])
    #expect(message["id"] as? Int == 7)
    #expect(result["isError"] as? Bool == true)
    #expect(MCPServer.refusal(request("tools/call", client: "claude-desktop"), claudeDesktopBlocked: false) == nil)
    #expect(MCPServer.refusal(request("tools/call", client: nil), claudeDesktopBlocked: true) == nil)
    #expect(MCPServer.refusal(request("tools/list", client: "claude-desktop"), claudeDesktopBlocked: true) == nil)
}

private final class AppWithClaudeDesktopBlocked: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "claude-desktop-extension-tests.app")

    init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> URL {
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            Self.answer(connection, received: Data())
        }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready, .failed:
                    listener.stateUpdateHandler = nil
                    ready.resume()
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        let port = try #require(listener.port?.rawValue)
        return try #require(URL(string: "http://127.0.0.1:\(port)/mcp"))
    }

    func stop() { listener.cancel() }

    private static func answer(_ connection: NWConnection, received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, isComplete, error in
            let received = received + (data ?? Data())
            guard let request = MCPServer.parseHTTPRequest(received) else {
                if isComplete || error != nil { connection.cancel() } else { answer(connection, received: received) }
                return
            }
            let body = MCPServer.refusal(request, claudeDesktopBlocked: true)
                ?? Data(#"{"jsonrpc":"2.0","id":2,"result":{"content":[]}}"#.utf8)
            let head = "HTTP/1.1 200 OK\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

private func isRefusedWhileClaudeDesktopIsBlocked(clientInfo: String, launchPaths: [String]) async throws -> Bool {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let tokenPath = directory + "/mcp_token"
    try "secret".write(toFile: tokenPath, atomically: true, encoding: .utf8)
    let app = try AppWithClaudeDesktopBlocked()
    defer { app.stop() }
    let lines = Lines()
    let bridge = MCPBridge(endpoint: try await app.start(), tokenPath: tokenPath, offlineTools: [],
                           launchPaths: launchPaths) { lines.append($0) }

    await run(bridge, #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{\#(clientInfo)}}"#)
    await run(bridge, #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_status"}}"#)

    try #require(lines.all.count == 2)
    let result = try #require(lines.all[1]["result"] as? [String: Any])
    let text = (result["content"] as? [[String: Any]])?.first?["text"] as? String
    try #require(text == nil || text == MCPServer.claudeDesktopBlockedMessage)
    return text != nil
}

private let appHelper = "/Applications/Stenografista.app/Contents/Helpers/stenografista-mcp"
private let extensionHelper = "/Users/alice/Library/Application Support/Claude/Claude Extensions/"
    + "local.mcpb.pantafive.stenografista/server/stenografista-mcp"

@Test(arguments: ["cursor-vscode", "claude-code", "codex-mcp-client"])
func blockingClaudeDesktopLeavesOtherClientsOfTheBridgeAlone(name: String) async throws {
    #expect(try await !isRefusedWhileClaudeDesktopIsBlocked(clientInfo: #""clientInfo":{"name":"\#(name)"}"#,
                                                            launchPaths: [appHelper]))
}

@Test(arguments: ["claude-ai", "claude-desktop-3p", "local-agent-mode-Stenografista"])
func blockHoldsForEveryNameOfClaudeDesktop(name: String) async throws {
    #expect(try await isRefusedWhileClaudeDesktopIsBlocked(clientInfo: #""clientInfo":{"name":"\#(name)"}"#,
                                                           launchPaths: [appHelper]))
}

@Test func blockHoldsForTheExtensionUnderAnyName() async throws {
    #expect(try await isRefusedWhileClaudeDesktopIsBlocked(clientInfo: #""clientInfo":{"name":"claude-code"}"#,
                                                           launchPaths: [appHelper, extensionHelper]))
}

@Test func blockHoldsForAClientWithoutAName() async throws {
    #expect(try await isRefusedWhileClaudeDesktopIsBlocked(clientInfo: "", launchPaths: [appHelper]))
}
