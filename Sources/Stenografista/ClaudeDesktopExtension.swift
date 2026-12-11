import AppKit
import Foundation

public struct ClaudeDesktopExtension {
    public enum State: Equatable {
        case claudeMissing
        case packageMissing
        case notInstalled
        case installed(version: String, enabledInClaude: Bool, update: String?)
    }

    public struct Row: Equatable {
        public let isOn: Bool
        public let isEnabled: Bool
        public let detail: String?
        public let showsUpdate: Bool
    }

    public static let name = "stenografista"
    public static let version = "1.0.0"
    public static let authorName = "pantafive"
    public static let extensionID = "local.mcpb.\(authorName).\(name)"
    public static let claudeBundleID = "com.anthropic.claudefordesktop"
    public static let helperName = "stenografista-mcp"
    public static let extensionsSettingsURL = URL(string: "claude://claude.ai/settings/desktop/extensions")

    private let home: String
    private let findClaudeApp: () -> URL?
    private let findPackage: () -> URL?

    public init(home: String = NSHomeDirectory(), claudeApp: @escaping () -> URL? = { Self.claudeAppURL },
                package: @escaping () -> URL? = { Self.bundledPackage }) {
        self.home = home
        findClaudeApp = claudeApp
        findPackage = package
    }

    public var claudeApp: URL? { findClaudeApp() }
    public var package: URL? { findPackage() }

    private var claudeSupport: String {
        home + "/Library/Application Support/Claude"
    }

    public var installedManifestPath: String {
        claudeSupport + "/Claude Extensions/\(Self.extensionID)/manifest.json"
    }

    public var settingsPath: String {
        claudeSupport + "/Claude Extensions Settings/\(Self.extensionID).json"
    }

    public var installedVersion: String? {
        Self.jsonObject(at: installedManifestPath)?["version"] as? String
    }

    public var isEnabledInClaude: Bool {
        guard let settings = Self.jsonObject(at: settingsPath) else { return false }
        return settings["isEnabled"] as? Bool == true && settings["orgBlockedReason"] == nil
    }

    private static func jsonObject(at path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    public static var bundledPackage: URL? {
        Bundle.main.url(forResource: "Stenografista", withExtension: "mcpb")
    }

    public static var claudeAppURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: claudeBundleID)
    }

    public func state(bundledVersion: String = Self.version) -> State {
        guard claudeApp != nil else { return .claudeMissing }
        let hasPackage = package != nil
        guard let installed = installedVersion else { return hasPackage ? .notInstalled : .packageMissing }
        let update = hasPackage && Self.isVersion(bundledVersion, newerThan: installed) ? bundledVersion : nil
        return .installed(version: installed, enabledInClaude: isEnabledInClaude, update: update)
    }

    public static func row(for state: State, blocked: Bool, installing: Bool) -> Row {
        switch state {
        case .claudeMissing:
            return Row(isOn: false, isEnabled: false, detail: "Not installed", showsUpdate: false)
        case .packageMissing:
            return Row(isOn: false, isEnabled: false, detail: "This build has no Claude Desktop extension", showsUpdate: false)
        case .notInstalled:
            return Row(isOn: false, isEnabled: true, detail: installing ? "Finish the install in Claude Desktop" : nil,
                       showsUpdate: false)
        case let .installed(version, enabledInClaude, update):
            if blocked {
                return Row(isOn: false, isEnabled: true,
                           detail: "Blocked. To remove it, open Claude Desktop Settings \u{2192} Extensions",
                           showsUpdate: false)
            }
            if !enabledInClaude {
                return Row(isOn: false, isEnabled: true,
                           detail: "Turned off in Claude Desktop Settings \u{2192} Extensions", showsUpdate: false)
            }
            return Row(isOn: true, isEnabled: true,
                       detail: update.map { "Version \(version) installed, \($0) available" }, showsUpdate: update != nil)
        }
    }

    public static func isVersion(_ candidate: String, newerThan base: String) -> Bool {
        let parse = { (version: String) in version.split(separator: ".").map { Int($0) ?? 0 } }
        let lhs = parse(candidate)
        let rhs = parse(base)
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    public func openInstaller() {
        guard let package, let claudeApp else { return }
        NSWorkspace.shared.open([package], withApplicationAt: claudeApp, configuration: NSWorkspace.OpenConfiguration())
    }

    public static func openExtensionsSettings() {
        guard let url = extensionsSettingsURL else { return }
        NSWorkspace.shared.open(url)
    }

    static func manifest() -> [String: Any] {
        let command = "${__dirname}/server/\(helperName)"
        return [
            "manifest_version": "0.3",
            "name": name,
            "display_name": "Stenografista",
            "version": version,
            "description": "Read and search the call recordings, transcripts and summaries Stenografista keeps on this Mac.",
            "long_description": "Connects Claude to the Stenografista app on this Mac. Stenografista must be running, "
                + "with Settings \u{2192} AI Agents \u{2192} Let AI agents read recordings turned on.",
            "author": ["name": authorName, "url": "https://github.com/\(authorName)"],
            "homepage": "https://stenografista.com",
            "repository": ["type": "git", "url": "https://github.com/pantafive/stenografista"],
            "support": "https://github.com/pantafive/stenografista/issues",
            "license": "MIT",
            "icon": "icon.png",
            "keywords": ["transcripts", "meetings", "recordings", "calls"],
            "server": [
                "type": "binary",
                "entry_point": "server/\(helperName)",
                "mcp_config": ["command": command, "args": [String](), "env": [String: String]()]
            ],
            "tools": MCPServer.toolDefinitions.map { ["name": $0["name"] ?? "", "description": $0["description"] ?? ""] },
            "compatibility": ["platforms": ["darwin"]]
        ]
    }

    public static func writePackageFiles(to directory: String) throws {
        let root = URL(fileURLWithPath: directory)
        let server = root.appendingPathComponent("server")
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        let options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try JSONSerialization.data(withJSONObject: manifest(), options: options)
            .write(to: root.appendingPathComponent("manifest.json"))
        try JSONSerialization.data(withJSONObject: MCPServer.toolDefinitions, options: [.sortedKeys])
            .write(to: server.appendingPathComponent("mcp-tools.json"))
    }
}
