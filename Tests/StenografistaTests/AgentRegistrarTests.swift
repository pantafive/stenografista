import Foundation
import Testing

@testable import Stenografista

private func makeHome() throws -> String {
    let home = NSTemporaryDirectory() + "agent-registrar-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    return home
}

@Test func claudeCodeRegistrationPreservesExistingConfig() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(atPath: home) }
    try #"{"numStartups": 42, "mcpServers": {"other": {"type": "stdio"}}}"#
        .write(toFile: home + "/.claude.json", atomically: true, encoding: .utf8)
    let registrar = AgentRegistrar(home: home)

    #expect(registrar.isInstalled(.claudeCode))
    #expect(!registrar.isRegistered(.claudeCode))

    try registrar.setRegistered(true, .claudeCode)
    #expect(registrar.isRegistered(.claudeCode))
    let json = try JSONSerialization.jsonObject(
        with: Data(contentsOf: URL(fileURLWithPath: home + "/.claude.json"))) as? [String: Any]
    #expect(json?["numStartups"] as? Int == 42)
    let servers = json?["mcpServers"] as? [String: Any]
    #expect(servers?["other"] != nil)
    let entry = servers?["stenografista"] as? [String: Any]
    #expect(entry?["type"] as? String == "http")
    #expect((entry?["url"] as? String)?.contains("/mcp") == true)

    try registrar.setRegistered(false, .claudeCode)
    #expect(!registrar.isRegistered(.claudeCode))
    let after = try JSONSerialization.jsonObject(
        with: Data(contentsOf: URL(fileURLWithPath: home + "/.claude.json"))) as? [String: Any]
    #expect(after?["numStartups"] as? Int == 42)
}

@Test func codexTOMLRegistrationPreservesOtherSections() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(atPath: home) }
    try FileManager.default.createDirectory(atPath: home + "/.codex", withIntermediateDirectories: true)
    let existing = "model = \"gpt-5.4\"\n\n[mcp_servers.other]\nurl = \"http://example/mcp\"\n"
    try existing.write(toFile: home + "/.codex/config.toml", atomically: true, encoding: .utf8)
    let registrar = AgentRegistrar(home: home)

    try registrar.setRegistered(true, .codex)
    var toml = try String(contentsOfFile: home + "/.codex/config.toml", encoding: .utf8)
    #expect(toml.contains("model = \"gpt-5.4\""))
    #expect(toml.contains("[mcp_servers.other]"))
    #expect(toml.contains("[mcp_servers.stenografista]"))
    #expect(toml.contains("Bearer"))

    try registrar.setRegistered(true, .codex)
    toml = try String(contentsOfFile: home + "/.codex/config.toml", encoding: .utf8)
    #expect(toml.components(separatedBy: "[mcp_servers.stenografista]").count == 2)

    try registrar.setRegistered(false, .codex)
    toml = try String(contentsOfFile: home + "/.codex/config.toml", encoding: .utf8)
    #expect(!toml.contains("stenografista"))
    #expect(toml.contains("[mcp_servers.other]"))
}

@Test func codexBlockRemovalStopsAtNextSection() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(atPath: home) }
    try FileManager.default.createDirectory(atPath: home + "/.codex", withIntermediateDirectories: true)
    let existing = "[mcp_servers.stenografista]\nurl = \"http://old\"\n\n[projects]\ntrusted = true\n"
    try existing.write(toFile: home + "/.codex/config.toml", atomically: true, encoding: .utf8)
    let registrar = AgentRegistrar(home: home)

    try registrar.setRegistered(false, .codex)
    let toml = try String(contentsOfFile: home + "/.codex/config.toml", encoding: .utf8)
    #expect(!toml.contains("stenografista"))
    #expect(toml.contains("[projects]"))
    #expect(toml.contains("trusted = true"))
}

@Test func cursorRegistrationCreatesConfigFile() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(atPath: home) }
    try FileManager.default.createDirectory(atPath: home + "/.cursor", withIntermediateDirectories: true)
    let registrar = AgentRegistrar(home: home)

    #expect(registrar.isInstalled(.cursor))
    #expect(!registrar.isInstalled(.codex))

    try registrar.setRegistered(true, .cursor)
    #expect(registrar.isRegistered(.cursor))
    let json = try JSONSerialization.jsonObject(
        with: Data(contentsOf: URL(fileURLWithPath: home + "/.cursor/mcp.json"))) as? [String: Any]
    let entry = (json?["mcpServers"] as? [String: Any])?["stenografista"] as? [String: Any]
    #expect((entry?["headers"] as? [String: String])?["Authorization"]?.hasPrefix("Bearer ") == true)
}

@Test(arguments: [
    (AgentRegistrar.Agent.claudeCode, "/.claude.json", Data(#"{"mcpServers": {"other": "#.utf8)),
    (.cursor, "/.cursor/mcp.json", Data(#"["other"]"#.utf8)),
    (.codex, "/.codex/config.toml", Data("model = \"".utf8) + [0xFF])
])
func bug_registrationLeavesSettingsThatCannotBeReadAsTheyAre(agent: AgentRegistrar.Agent, path: String, unreadable: Data) throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(atPath: home) }
    let config = URL(fileURLWithPath: home + path)
    try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
    try unreadable.write(to: config)

    #expect(throws: (any Error).self) { try AgentRegistrar(home: home).setRegistered(true, agent) }

    #expect(try Data(contentsOf: config) == unreadable)
}

@Test func codexRegistrationCreatesConfigFile() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(atPath: home) }
    try FileManager.default.createDirectory(atPath: home + "/.codex", withIntermediateDirectories: true)
    let registrar = AgentRegistrar(home: home)

    try registrar.setRegistered(true, .codex)

    #expect(registrar.isRegistered(.codex))
}

@Test func cursorRegistrationFillsAnEmptyFile() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(atPath: home) }
    try FileManager.default.createDirectory(atPath: home + "/.cursor", withIntermediateDirectories: true)
    try "\n".write(toFile: home + "/.cursor/mcp.json", atomically: true, encoding: .utf8)
    let registrar = AgentRegistrar(home: home)

    try registrar.setRegistered(true, .cursor)

    #expect(registrar.isRegistered(.cursor))
}

private func codexConfig(home: String) throws -> String {
    try String(contentsOfFile: home + "/.codex/config.toml", encoding: .utf8)
}

private func writeCodexConfig(_ text: String, home: String) throws {
    try FileManager.default.createDirectory(atPath: home + "/.codex", withIntermediateDirectories: true)
    try text.write(toFile: home + "/.codex/config.toml", atomically: true, encoding: .utf8)
}

private func occurrences(_ needle: String, in text: String) -> Int {
    text.components(separatedBy: needle).count - 1
}

private let otherServer = "[mcp_servers.other]\nurl = \"http://example/mcp\"\nhttp_headers = { \"X-Key\" = \"other\" }\n"

@Test func codexRegistrationReplacesSplitHeadersTable() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(atPath: home) }
    try writeCodexConfig("""
        model = "example"

        [mcp_servers.stenografista.http_headers]
        Authorization = "Bearer fake-old-token"

        \(otherServer)
        [mcp_servers.stenografista]
        url = "http://127.0.0.1:1/mcp"
        matrix = [
          [1, 2],
          [3, 4]
        ]
        """, home: home)
    let registrar = AgentRegistrar(home: home)

    try registrar.setRegistered(true, .codex)
    let toml = try codexConfig(home: home)
    #expect(registrar.isRegistered(.codex))
    #expect(!toml.contains("matrix"))
    #expect(!toml.contains("[1, 2]"))
    #expect(!toml.contains("[3, 4]"))
    #expect(!toml.contains("fake-old-token"))
    #expect(!toml.contains("stenografista.http_headers"))
    #expect(occurrences("[mcp_servers.stenografista]", in: toml) == 1)
    #expect(occurrences("http_headers", in: toml) == 2)
    #expect(toml.contains(otherServer))
    #expect(toml.contains("model = \"example\""))
}

@Test func codexRegistrationKeepsToolApprovals() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(atPath: home) }
    let approvals = "[mcp_servers.stenografista.tools.get_status]\napproval_mode = \"approve\"\n"
    try writeCodexConfig("""
        [mcp_servers.stenografista]
        url = "http://127.0.0.1:1/mcp"

        [mcp_servers.stenografista.http_headers]
        Authorization = "Bearer fake-old-token"

        \(approvals)
        [mcp_servers."stenografista".tools.list_recordings]
        approval_mode = "approve"
        """, home: home)
    let registrar = AgentRegistrar(home: home)

    try registrar.setRegistered(true, .codex)
    let toml = try codexConfig(home: home)
    #expect(toml.contains(approvals))
    #expect(toml.contains("[mcp_servers.\"stenografista\".tools.list_recordings]"))
    #expect(!toml.contains("fake-old-token"))
    #expect(occurrences("[mcp_servers.stenografista]", in: toml) == 1)
    #expect(occurrences("http_headers", in: toml) == 1)
}

@Test func codexUnregisterRemovesEveryStenografistaTable() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(atPath: home) }
    try writeCodexConfig("""
        [mcp_servers.stenografista.http_headers]
        Authorization = "Bearer fake-old-token"

        \(otherServer)
        [ mcp_servers . stenografista ] # registered by the app
        url = "http://127.0.0.1:1/mcp"

        [mcp_servers.stenografista.tools.get_status]
        approval_mode = "approve"

        [projects."/tmp/example"]
        trust_level = "trusted"
        """, home: home)
    let registrar = AgentRegistrar(home: home)

    try registrar.setRegistered(false, .codex)
    let toml = try codexConfig(home: home)
    #expect(!registrar.isRegistered(.codex))
    #expect(!toml.contains("stenografista"))
    #expect(toml.contains(otherServer))
    #expect(toml.contains("[projects.\"/tmp/example\"]\ntrust_level = \"trusted\""))
}

@Test func codexRegisterTwiceIsIdempotent() throws {
    let home = try makeHome()
    defer { try? FileManager.default.removeItem(atPath: home) }
    try writeCodexConfig("""
        developer_instructions = \"\"\"
        [mcp_servers.stenografista]
        \"\"\"

        \(otherServer)
        [mcp_servers.stenografista.tools.get_status]
        approval_mode = "approve"
        """, home: home)
    let registrar = AgentRegistrar(home: home)

    try registrar.setRegistered(true, .codex)
    let first = try codexConfig(home: home)
    try registrar.setRegistered(true, .codex)
    let second = try codexConfig(home: home)
    #expect(first == second)
    #expect(occurrences("[mcp_servers.stenografista]", in: second) == 2)
    #expect(second.contains("developer_instructions = \"\"\"\n[mcp_servers.stenografista]\n\"\"\""))
    #expect(second.contains("[mcp_servers.stenografista.tools.get_status]"))
}
