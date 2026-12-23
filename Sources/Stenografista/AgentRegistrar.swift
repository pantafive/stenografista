import Foundation

public struct AgentRegistrar {
    public enum Agent: String, CaseIterable, Sendable {
        case claudeCode = "Claude Code"
        case codex = "Codex"
        case cursor = "Cursor"
    }

    private let home: String
    private var url: String { "http://127.0.0.1:\(MCPServer.port)/mcp" }

    public init(home: String = NSHomeDirectory()) {
        self.home = home
    }

    private func configPath(_ agent: Agent) -> String {
        switch agent {
        case .claudeCode: return home + "/.claude.json"
        case .codex: return home + "/.codex/config.toml"
        case .cursor: return home + "/.cursor/mcp.json"
        }
    }

    public func isInstalled(_ agent: Agent) -> Bool {
        let fm = FileManager.default
        switch agent {
        case .claudeCode: return fm.fileExists(atPath: home + "/.claude.json") || fm.fileExists(atPath: home + "/.claude")
        case .codex: return fm.fileExists(atPath: home + "/.codex")
        case .cursor: return fm.fileExists(atPath: home + "/.cursor")
        }
    }

    public func isRegistered(_ agent: Agent) -> Bool {
        switch agent {
        case .claudeCode:
            return ((try? readJSON(configPath(agent)))?["mcpServers"] as? [String: Any])?["stenografista"] != nil
        case .codex:
            let text = (try? String(contentsOfFile: configPath(agent), encoding: .utf8)) ?? ""
            return Self.codexTables(text).contains { $0.path == Self.codexServerPath }
        case .cursor:
            return ((try? readJSON(configPath(agent)))?["mcpServers"] as? [String: Any])?["stenografista"] != nil
        }
    }

    public func setRegistered(_ registered: Bool, _ agent: Agent) throws {
        let token = MCPServer.authToken()
        switch agent {
        case .claudeCode:
            try mutateJSONServers(at: configPath(agent), registered: registered, entry: [
                "type": "http", "url": url, "headers": ["Authorization": "Bearer \(token)"]
            ])
        case .cursor:
            try mutateJSONServers(at: configPath(agent), registered: registered, entry: [
                "url": url, "headers": ["Authorization": "Bearer \(token)"]
            ])
        case .codex:
            try mutateCodexTOML(at: configPath(agent), registered: registered, token: token)
        }
    }

    // MARK: - JSON configs (Claude Code, Cursor share the mcpServers shape)

    private func readJSON(_ path: String) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: path) else { return [:] }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        if String(bytes: data, encoding: .utf8)?.allSatisfy(\.isWhitespace) == true { return [:] }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
        return object
    }

    private func mutateJSONServers(at path: String, registered: Bool, entry: [String: Any]) throws {
        var obj = try readJSON(path)
        var servers = obj["mcpServers"] as? [String: Any] ?? [:]
        if registered {
            servers["stenografista"] = entry
        } else {
            servers.removeValue(forKey: "stenografista")
        }
        obj["mcpServers"] = servers
        try FileManager.default.createDirectory(
            atPath: URL(fileURLWithPath: path).deletingLastPathComponent().path, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    // MARK: - Codex TOML

    static let codexServerPath = ["mcp_servers", "stenografista"]

    struct CodexTable {
        let path: [String]?
        let lines: [Substring]
    }

    static func codexTables(_ text: String) -> [CodexTable] {
        var tables: [CodexTable] = []
        var path: [String]?
        var lines: [Substring] = []
        var openQuote: String?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if openQuote == nil, let header = tableHeader(line) {
                if path != nil || !lines.isEmpty { tables.append(CodexTable(path: path, lines: lines)) }
                path = header
                lines = []
            }
            lines.append(line)
            openQuote = multilineQuote(after: line, open: openQuote)
        }
        tables.append(CodexTable(path: path, lines: lines))
        return tables
    }

    private static func multilineQuote(after line: Substring, open: String?) -> String? {
        var quote = open
        var rest = line
        while !rest.isEmpty {
            if let current = quote {
                guard let close = rest.range(of: current) else { break }
                rest = rest[close.upperBound...]
                quote = nil
            } else {
                let next = ["\"\"\"", "'''"].compactMap { rest.range(of: $0) }.min { $0.lowerBound < $1.lowerBound }
                guard let next, !rest[..<next.lowerBound].contains("#") else { break }
                quote = String(rest[next])
                rest = rest[next.upperBound...]
            }
        }
        return quote
    }

    private static func tableHeader(_ line: Substring) -> [String]? {
        let trimmed = line.drop { $0 == " " || $0 == "\t" }
        guard trimmed.hasPrefix("[") else { return nil }
        let isArray = trimmed.hasPrefix("[[")
        var path: [String] = []
        var key = ""
        var quote: Character?
        var rest = trimmed.dropFirst(isArray ? 2 : 1)
        while let char = rest.popFirst() {
            if let open = quote {
                if char == open { quote = nil } else { key.append(char) }
            } else if char == "\"" || char == "'" {
                quote = char
            } else if char == "." || char == "]" {
                path.append(key.trimmingCharacters(in: .whitespaces))
                key = ""
                guard char == "]" else { continue }
                let tail = rest.dropFirst(isArray && rest.hasPrefix("]") ? 1 : 0).trimmingCharacters(in: .whitespaces)
                guard tail.isEmpty || tail.hasPrefix("#") else { return nil }
                return isArray ? [] : path
            } else if char.isASCII, char.isLetter || char.isNumber || "_- \t".contains(char) {
                key.append(char)
            } else {
                return nil
            }
        }
        return nil
    }

    private func mutateCodexTOML(at path: String, registered: Bool, token: String) throws {
        let server = Self.codexServerPath
        let stored = FileManager.default.fileExists(atPath: path) ? try String(contentsOfFile: path, encoding: .utf8) : ""
        let tables = Self.codexTables(stored)
        let kept = tables.filter { table in
            guard let tablePath = table.path, tablePath.starts(with: server) else { return true }
            return registered && tablePath.count > server.count && tablePath != server + ["http_headers"]
        }
        var text = kept.flatMap(\.lines).joined(separator: "\n")
        while text.hasSuffix("\n\n") { text.removeLast() }
        if registered {
            if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
            text += "\n[mcp_servers.stenografista]\nurl = \"\(url)\"\n"
                + "http_headers = { \"Authorization\" = \"Bearer \(token)\" }\n"
        }
        try FileManager.default.createDirectory(
            atPath: URL(fileURLWithPath: path).deletingLastPathComponent().path, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }
}
