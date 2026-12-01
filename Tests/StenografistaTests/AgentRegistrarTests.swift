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
