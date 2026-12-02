#if DEBUG
import AppKit
import ScreenCaptureKit
import WebKit

struct ShotError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@preconcurrency @MainActor
public enum WebsiteShots {
    public static func render(demo: String, output: String, appearance: NSAppearance.Name) async throws {
        let directory = URL(fileURLWithPath: demo, isDirectory: true).standardizedFileURL
        let recording = directory.appendingPathComponent("2026-03-21_10-15-00_merged.m4a")
        guard FileManager.default.fileExists(atPath: recording.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        var config = Config(outputDirectory: directory.path, transcriptionEnabled: false, summaryEnabled: false,
                            hostName: "Alice", mcpServerEnabled: true)
        config.workdirOverride = directory.path
        let reporter = ErrorReporter()
        let pipeline = PostRecordingPipeline.make(config: config, errorReporter: reporter)
        let app = App(config: config, micMonitor: MicMonitor(config: config), factory: DefaultRecordingFactory(),
                      pipeline: pipeline, errorReporter: reporter)
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        for dir in [".codex", ".cursor"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(dir), withIntermediateDirectories: false)
        }
        try Data(#"{"mcpServers":{"stenografista":{}}}"#.utf8).write(to: home.appendingPathComponent(".claude.json"))
        try Data("[mcp_servers.stenografista]".utf8).write(to: home.appendingPathComponent(".codex/config.toml"))
        let library = RecordingManagerWindow(app: app)
        NSApp.appearance = NSAppearance(named: appearance)
        library.settings = SettingsViewController(app: app, agentRegistrar: AgentRegistrar(home: home.path))
        try await capture(library: library, recording: recording, output: output, appearance: appearance)
    }

    private static func capture(library: RecordingManagerWindow, recording: URL, output: String, appearance: NSAppearance.Name) async throws {
        let suffix = appearance == .aqua ? "-light" : ""
        library.buildWindow(tab: .recordings, present: false)
        guard let window = library.window, let frame = window.contentView?.superview else {
            throw CocoaError(.fileReadUnknown)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        try await wait { NSApp.isActive && window.isKeyWindow }
        try await wait { library.allItems.contains { $0.mergedPath == recording.path } }
        library.openRecording(recording.path)
        try await wait { library.selectedItem?.mergedPath == recording.path }
        func destination(_ name: String) -> URL {
            URL(fileURLWithPath: output).appendingPathComponent("shot-\(name)\(suffix).png")
        }
        try await captureDetail(library, segment: 0, marker: "five customers", destination: destination("summary"))
        try await captureDetail(library, segment: 1, marker: "Welcome everyone", destination: destination("transcript"))
        try await wait { library.speakerSidebarPath == recording.path }
        guard library.speakerSidebarModel?.recognizedCount == 3 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        library.showSpeakerInSidebar(label: "S1")
        library.showSpeakerInSidebar(label: "S2")
        try await captureDetail(library, segment: 1, marker: "Welcome everyone", destination: destination("speakers"))

        let imported = recording.deletingLastPathComponent().appendingPathComponent("2026-03-18_09-00-00_merged.m4a")
        library.openRecording(imported.path)
        try await wait { library.selectedItem?.mergedPath == imported.path }
        try await captureDetail(library, segment: 0, marker: "shorebirds", destination: destination("files"))
        library.select(.settings)
        library.settings?.show(section: .mcp)
        window.makeFirstResponder(nil)
        frame.layoutSubtreeIfNeeded()
        try await snapshot(window, to: destination("mcp"))
    }

    private static func captureDetail(_ library: RecordingManagerWindow, segment: Int, marker: String, destination: URL) async throws {
        library.segmentedControl.selectedSegment = segment
        library.loadContentForSelectedTab()
        guard let web = library.contentWebView else { throw CocoaError(.fileReadUnknown) }
        try await wait {
            let body = try? await web.evaluateJavaScript("document.body.innerText") as? String
            return body?.contains(marker) == true
        }
        guard let window = library.window else { throw CocoaError(.fileReadUnknown) }
        window.makeFirstResponder(library.tableView)
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        try await snapshot(window, to: destination)
    }

    private static func snapshot(_ window: NSWindow, to destination: URL) async throws {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        try await wait { NSApp.isActive && window.isKeyWindow }
        window.displayIfNeeded()
        try await Task.sleep(nanoseconds: 300_000_000)
        guard NSApp.isActive, window.isKeyWindow else { throw ShotError("lost focus before \(destination.lastPathComponent)") }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let target = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
            throw ShotError("window \(window.windowNumber) not among \(content.windows.count) shareable windows")
        }
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let config = SCStreamConfiguration()
        config.width = Int(filter.contentRect.width * CGFloat(filter.pointPixelScale))
        config.height = Int(filter.contentRect.height * CGFloat(filter.pointPixelScale))
        config.ignoreShadowsSingleWindow = true
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: destination, options: .atomic)
    }

    private static func wait(line: Int = #line, until ready: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(20)
        while !(await ready()) {
            guard Date() < deadline else { throw ShotError("timed out at line \(line)") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}
#endif
