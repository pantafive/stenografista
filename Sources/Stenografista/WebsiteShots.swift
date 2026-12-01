#if DEBUG
import AppKit
import WebKit

@preconcurrency @MainActor
public enum WebsiteShots {
    public static func render(demo: String, output: String) async throws {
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
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let library = RecordingManagerWindow(app: app)
            NSApp.appearance = NSAppearance(named: appearance)
            library.settings = SettingsViewController(app: app, agentRegistrar: AgentRegistrar(home: home.path))
            try await capture(library: library, recording: recording, output: output, appearance: appearance)
        }
    }

    private static func capture(library: RecordingManagerWindow, recording: URL, output: String, appearance: NSAppearance.Name) async throws {
        let suffix = appearance == .aqua ? "-light" : ""
        library.buildWindow(tab: .recordings, present: false)
        guard let window = library.window, let frame = window.contentView?.superview else {
            throw CocoaError(.fileReadUnknown)
        }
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
        frame.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        guard let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("shot-mcp\(suffix).png"), options: .atomic)
    }

    private static func captureDetail(_ library: RecordingManagerWindow, segment: Int, marker: String, destination: URL) async throws {
        library.segmentedControl.selectedSegment = segment
        library.loadContentForSelectedTab()
        guard let web = library.contentWebView else { throw CocoaError(.fileReadUnknown) }
        try await wait {
            let body = try? await web.evaluateJavaScript("document.body.innerText") as? String
            return body?.contains(marker) == true
        }
        guard let window = library.window, let frame = window.contentView?.superview else {
            throw CocoaError(.fileReadUnknown)
        }
        window.displayIfNeeded()
        frame.layoutSubtreeIfNeeded()
        let document = try await web.takeSnapshot(configuration: nil)
        guard let bitmap = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        frame.cacheDisplay(in: frame.bounds, to: bitmap)
        let image = NSImage(size: frame.bounds.size)
        image.lockFocus()
        bitmap.draw(in: frame.bounds)
        document.draw(in: web.convert(web.bounds, to: frame))
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: destination, options: .atomic)
    }

    private static func wait(until ready: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(20)
        while !(await ready()) {
            guard Date() < deadline else { throw CocoaError(.fileReadUnknown) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}
#endif
