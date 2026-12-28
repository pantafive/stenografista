import AppKit
import Foundation
import MCPBridge

let appBundleID = "com.pantafive.stenografista"
let helperName = "stenografista-mcp"
let handoffKey = "STENOGRAFISTA_MCP_HANDOFF"

let selfURL = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]))
    .resolvingSymlinksInPath()

func appHelperCandidates() -> [URL] {
    var apps = NSRunningApplication.runningApplications(withBundleIdentifier: appBundleID).compactMap(\.bundleURL)
    if let registered = NSWorkspace.shared.urlForApplication(withBundleIdentifier: appBundleID) {
        apps.append(registered)
    }
    return apps.map { $0.appendingPathComponent("Contents/Helpers/\(helperName)").resolvingSymlinksInPath() }
}

func handOffToAppHelper() {
    guard ProcessInfo.processInfo.environment[handoffKey] == nil else { return }
    for candidate in appHelperCandidates() where candidate.path != selfURL.path {
        guard FileManager.default.isExecutableFile(atPath: candidate.path) else { continue }
        setenv(handoffKey, selfURL.path, 1)
        execv(candidate.path, CommandLine.unsafeArgv)
        fputs("\(helperName): could not start \(candidate.path): \(String(cString: strerror(errno)))\n", stderr)
        unsetenv(handoffKey)
    }
}

if CommandLine.arguments.dropFirst().first == "--which" {
    print(selfURL.path)
    for candidate in appHelperCandidates() {
        print("candidate \(candidate.path) executable=\(FileManager.default.isExecutableFile(atPath: candidate.path))")
    }
    exit(0)
}

handOffToAppHelper()

if let origin = ProcessInfo.processInfo.environment[handoffKey] {
    fputs("\(helperName): running \(selfURL.path), started from \(origin)\n", stderr)
} else {
    fputs("\(helperName): running \(selfURL.path)\n", stderr)
}

let directory = selfURL.deletingLastPathComponent()
let toolsFile = [
    directory.appendingPathComponent("mcp-tools.json"),
    directory.deletingLastPathComponent().appendingPathComponent("Resources/mcp-tools.json")
].first { FileManager.default.fileExists(atPath: $0.path) }

let stdoutQueue = DispatchQueue(label: "stenografista-mcp.stdout")
let pending = DispatchGroup()
let launchPaths = [selfURL.path, ProcessInfo.processInfo.environment[handoffKey]].compactMap { $0 }
let bridge = MCPBridge(offlineTools: toolsFile.map(MCPBridge.loadTools(from:)) ?? [], launchPaths: launchPaths) { data in
    stdoutQueue.sync { FileHandle.standardOutput.write(data) }
}

while let line = readLine(strippingNewline: true) {
    guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
    pending.enter()
    bridge.handle(line: Data(line.utf8)) { pending.leave() }
}
pending.wait()
exit(0)
