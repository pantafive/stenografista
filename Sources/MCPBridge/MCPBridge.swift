import Foundation

public final class MCPBridge: @unchecked Sendable {
    public enum Failure: Equatable, Sendable {
        case unreachable
        case missingToken
        case rejected(Int)
        case unexpected(Int)

        public var message: String {
            let enable = "Open Stenografista and turn on Settings \u{2192} AI Agents \u{2192} "
                + "Let AI agents read recordings, then try again."
            switch self {
            case .unreachable:
                return "Stenografista is not running, or agent access is turned off. " + enable
            case .missingToken:
                return "Stenografista has not set up agent access on this Mac yet. " + enable
            case .rejected(let status):
                return "Stenografista rejected the request (HTTP \(status)). Quit and reopen Stenografista, then try again."
            case .unexpected(let status):
                return "Stenografista returned an unexpected response (HTTP \(status))."
            }
        }
    }

    public enum Outcome: Sendable {
        case response(Data)
        case accepted
        case failure(Failure)
    }

    public static let defaultEndpoint = URL(string: "http://127.0.0.1:45123/mcp") ?? URL(fileURLWithPath: "/")
    public static let clientHeader = "X-Stenografista-Client"
    public static let claudeDesktopClient = "claude-desktop"
    public static var defaultTokenPath: String {
        NSHomeDirectory() + "/Library/Application Support/Stenografista/mcp_token"
    }

    private let endpoint: URL
    private let tokenPath: String
    private let offlineTools: [Any]
    private let startedByClaudeDesktopExtension: Bool
    private var clientName: String?
    private let session: URLSession
    private let output: @Sendable (Data) -> Void

    @preconcurrency public init(
        endpoint: URL = MCPBridge.defaultEndpoint,
        tokenPath: String = MCPBridge.defaultTokenPath,
        offlineTools: [Any],
        launchPaths: [String] = [],
        requestTimeout: TimeInterval = 1800,
        output: @escaping @Sendable (Data) -> Void
    ) {
        self.endpoint = endpoint
        self.tokenPath = tokenPath
        self.offlineTools = offlineTools
        startedByClaudeDesktopExtension = launchPaths.contains { $0.contains("/Claude Extensions/") }
        self.output = output
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    public static func loadTools(from url: URL) -> [Any] {
        guard let data = try? Data(contentsOf: url),
              let tools = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
        return tools
    }

    @preconcurrency public func handle(line: Data, completion: @escaping @Sendable () -> Void) {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else {
            emit(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
            completion()
            return
        }
        let request = Request(message)
        if request.method == "initialize" {
            clientName = (request.params["clientInfo"] as? [String: Any])?["name"] as? String
        }
        forward(line) { outcome in
            switch outcome {
            case .response(let data):
                self.emitLine(data)
            case .accepted:
                break
            case .failure(let failure):
                if let reply = self.fallback(for: request, failure: failure) { self.emit(reply) }
            }
            completion()
        }
    }

    private var isClaudeDesktop: Bool {
        guard !startedByClaudeDesktopExtension, let clientName else { return true }
        return ["claude-ai", "claude-desktop-3p"].contains(clientName) || clientName.hasPrefix("local-agent-mode-")
    }

    struct Request: @unchecked Sendable {
        let id: Any?
        let method: String
        let params: [String: Any]

        init(_ message: [String: Any]) {
            id = message["id"]
            method = message["method"] as? String ?? ""
            params = message["params"] as? [String: Any] ?? [:]
        }
    }

    func fallback(for request: Request, failure: Failure) -> [String: Any]? {
        guard let id = request.id else { return nil }
        let result: [String: Any]
        switch request.method {
        case "initialize":
            result = [
                "protocolVersion": request.params["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": "stenografista", "version": "offline"]
            ]
        case "tools/list":
            result = ["tools": offlineTools]
        case "ping":
            result = [:]
        case "tools/call":
            result = ["content": [["type": "text", "text": failure.message]], "isError": true]
        default:
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": failure.message]]
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    func readToken() -> String? {
        guard let token = try? String(contentsOfFile: tokenPath, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else { return nil }
        return token
    }

    func forward(_ body: Data, completion: @escaping @Sendable (Outcome) -> Void) {
        guard let token = readToken() else {
            completion(.failure(.missingToken))
            return
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if isClaudeDesktop { request.setValue(Self.claudeDesktopClient, forHTTPHeaderField: Self.clientHeader) }
        session.dataTask(with: request) { data, response, error in
            completion(Self.outcome(data: data, response: response, error: error))
        }.resume()
    }

    static func outcome(data: Data?, response: URLResponse?, error: Error?) -> Outcome {
        guard error == nil, let http = response as? HTTPURLResponse else { return .failure(.unreachable) }
        switch http.statusCode {
        case 200:
            guard let data, !data.isEmpty else { return .accepted }
            return .response(data)
        case 202, 204:
            return .accepted
        case 401, 403:
            return .failure(.rejected(http.statusCode))
        default:
            return .failure(.unexpected(http.statusCode))
        }
    }

    private func emit(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        emitLine(data)
    }

    private func emitLine(_ data: Data) {
        var line = data
        if line.contains(UInt8(ascii: "\n")),
           let object = try? JSONSerialization.jsonObject(with: data),
           let compact = try? JSONSerialization.data(withJSONObject: object) {
            line = compact
        }
        line.append(UInt8(ascii: "\n"))
        output(line)
    }
}
