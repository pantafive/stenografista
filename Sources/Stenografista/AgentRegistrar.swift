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
            return (readJSON(configPath(agent))?["mcpServers"] as? [String: Any])?["stenografista"] != nil
        case .codex:
            return ((try? String(contentsOfFile: configPath(agent), encoding: .utf8)) ?? "")
                .contains("[mcp_servers.stenografista]")
        case .cursor:
            return (readJSON(configPath(agent))?["mcpServers"] as? [String: Any])?["stenografista"] != nil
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

    private func readJSON(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func mutateJSONServers(at path: String, registered: Bool, entry: [String: Any]) throws {
        var obj = readJSON(path) ?? [:]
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

    private func mutateCodexTOML(at path: String, registered: Bool, token: String) throws {
        var text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        if let start = text.range(of: "[mcp_servers.stenografista]")?.lowerBound {
            let end = text.range(of: "\n[", range: text.index(after: start)..<text.endIndex)?.lowerBound
                ?? text.endIndex
            text.removeSubrange(start..<end)
        }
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
