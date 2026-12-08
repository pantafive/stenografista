#if DEBUG
import AppKit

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
        for entry in app.blacklist.allEntries() { app.blacklist.remove(bundleID: entry.bundleID) }
        for (bundleID, name) in [("com.apple.VoiceMemos", "Voice Memos"), ("com.superduper.superwhisper", "Superwhisper"),
                                 ("com.apple.garageband10", "GarageBand")] {
            app.blacklist.add(bundleID: bundleID, name: name)
        }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        for dir in [".codex", ".cursor"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(dir), withIntermediateDirectories: false)
        }
        try Data(#"{"mcpServers":{"stenografista":{}}}"#.utf8).write(to: home.appendingPathComponent(".claude.json"))
        try Data("[mcp_servers.stenografista]".utf8).write(to: home.appendingPathComponent(".codex/config.toml"))
        let library = RecordingManagerWindow(app: app)
        let card = StatusItemController(actions: nil)
        card.update(state: demoState(.idle, config: config), consentAppName: nil, recordingStartedAt: nil)
        library.callStatus = card
        NSApp.appearance = NSAppearance(named: appearance)
        let claudeDesktop = ClaudeDesktopExtension(home: home.path, claudeApp: { URL(fileURLWithPath: "/Applications/Claude.app") },
                                                   package: { URL(fileURLWithPath: "/dev/null") })
        for (path, json) in [(claudeDesktop.installedManifestPath, #"{"version":"\#(ClaudeDesktopExtension.version)"}"#),
                             (claudeDesktop.settingsPath, #"{"isEnabled":true}"#)] {
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(json.utf8).write(to: url)
        }
        library.settings = SettingsViewController(app: app, agentRegistrar: AgentRegistrar(home: home.path),
                                                  claudeDesktopExtension: claudeDesktop)
        try await capture(library: library, recording: recording, output: output, appearance: appearance)
    }

    private static func capture(library: RecordingManagerWindow, recording: URL, output: String, appearance: NSAppearance.Name) async throws {
        let suffix = appearance == .aqua ? "-light" : ""
        library.buildWindow(tab: .recordings, present: false)
        guard let window = library.window else {
            throw CocoaError(.fileReadUnknown)
        }
        window.setContentSize(NSSize(width: 1160, height: 720))
        window.contentView?.layoutSubtreeIfNeeded()
        library.librarySplit?.splitView.setPosition(Metrics.listWidth, ofDividerAt: 0)
        library.capturesSheets = true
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
        window.setContentSize(NSSize(width: 1160, height: 720))
        library.librarySplit?.splitView.setPosition(476, ofDividerAt: 0)
        try await captureDetail(library, segment: 1, marker: "Welcome everyone", destination: destination("speakers"))
        library.segmentedControl.selectedSegment = 0
        library.showInfo(nil)
        try await captureDetail(library, segment: 0, marker: "five customers", destination: destination("info"))
        library.retranscribe()
        guard let sheet = library.capturedSheet else { throw ShotError("transcribe sheet missing") }
        try await snapshot(window, to: destination("sheet"), sheet: sheet)
        library.capturedSheet = nil
        window.setContentSize(NSSize(width: 1160, height: 720))
        library.librarySplit?.splitView.setPosition(Metrics.listWidth, ofDividerAt: 0)

        let imported = recording.deletingLastPathComponent().appendingPathComponent("2026-03-18_09-00-00_merged.m4a")
        library.openRecording(imported.path)
        try await wait { library.selectedItem?.mergedPath == imported.path }
        try await captureDetail(library, segment: 0, marker: "shorebirds", destination: destination("files"))
        library.importingFileName = "interview-march.mp4"
        library.rebuildSections()
        library.tableView.reloadData()
        if let row = library.tableRowForMergedPath(imported.path) {
            library.tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        try await snapshot(window, to: destination("importing"))
        library.importingFileName = nil
        library.rebuildSections()
        library.tableView.reloadData()
        if let row = library.tableRowForMergedPath(imported.path) {
            library.tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        library.tableView.deselectAll(nil)
        try await wait { library.importDockView?.isHidden == false }
        try await snapshot(window, to: destination("drop"))
        library.select(.people)
        guard let bob = library.personRows.indices.first(where: { library.personEntry(at: $0)?.label == "Bob" }) else {
            throw ShotError("Bob missing from people")
        }
        library.personsTableView?.selectRowIndexes(IndexSet(integer: bob), byExtendingSelection: false)
        try await Task.sleep(nanoseconds: 1_200_000_000)
        try await snapshot(window, to: destination("people"))
        if let charlie = library.personRows.indices.first(where: { library.personEntry(at: $0)?.label == "Charlie" }) {
            library.personsTableView?.selectRowIndexes(IndexSet([bob, charlie]), byExtendingSelection: false)
            try await Task.sleep(nanoseconds: 1_200_000_000)
            try await snapshot(window, to: destination("people-multi"))
        }
        try await snapshot(statesWindow(config: library.cachedConfig), to: destination("states"))
        for section in SettingsViewController.Section.allCases {
            guard let settingsWindow = library.prepareSettings(section: section) else { throw ShotError("settings window missing") }
            settingsWindow.contentView?.layoutSubtreeIfNeeded()
            try await snapshot(settingsWindow, to: destination(section == .mcp ? "mcp" : "settings-\(section.rawValue)"))
        }
        let prompt = ConfirmationPanel(timeout: 600, triggeringApp: TriggeringApp(bundleID: "us.zoom.xos", name: "Zoom"))
        try await snapshot(prompt, to: destination("prompt"))
        prompt.dismiss()
    }

    static func demoState(
        _ state: App.State, config: Config, errors: [AppError] = [], decision: AutoRecordDecision? = nil,
        appName: String? = nil, holding: Bool = false, transcribing: Bool = false
    ) -> AppState {
        AppState(
            state: state, isMonitoring: true, isMicActive: state != .idle, isTranscribing: transcribing, isSummarizing: false,
            isMerging: false, progressStatus: transcribing ? .transcribingPercent(42) : nil, recordingConfirmed: true, transcriptionModelsReady: true,
            fileQueueCurrent: transcribing ? 1 : 0, fileQueueTotal: transcribing ? 2 : 0, errors: errors, errorCount: errors.count,
            config: config, retryCountdownText: nil, memoryDeferredCount: 0, lastDecision: decision,
            recordingAppName: appName, isHoldingAfterMicRelease: holding, processingPath: transcribing ? "demo" : nil
        )
    }

    private static func statesWindow(config: Config) -> NSWindow {
        let decision = AutoRecordDecision(text: "mic held by Voice Memos, excluded app",
                                          date: Calendar.current.date(bySettingHour: 10, minute: 2, second: 0, of: Date()) ?? Date())
        let silent = AppError(kind: .farEndSilent, message: FarEndSilenceWatch.message)
        let denied = AppError(kind: .missingPermissions, message: "Audio Capture is off for Stenografista.")
        let longAgo = Date().addingTimeInterval(-4770)
        let cases: [(String, AppState, String?, Date?)] = [
            ("Waiting for calls", demoState(.idle, config: config, decision: decision), nil, nil),
            ("Call detected", demoState(.pendingConsent, config: config), "Zoom", nil),
            ("Recording", demoState(.recording, config: config, appName: "Zoom"), nil, longAgo),
            ("Microphone released, call still playing",
             demoState(.recording, config: config, appName: "Google Meet", holding: true), nil, longAgo),
            ("No sound from the other side", demoState(.recording, config: config, errors: [silent], appName: "Zoom"), nil, longAgo),
            ("Missing permission", demoState(.idle, config: config, errors: [denied]), nil, nil),
            ("Processing", demoState(.idle, config: config, transcribing: true), nil, nil),
            ("Recording, narrow detail column", demoState(.recording, config: config, appName: "Zoom"), nil, longAgo)
        ]
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 40, left: 12, bottom: 16, right: 12)
        for (label, appState, consentApp, startedAt) in cases {
            let caption = NSTextField(labelWithString: label)
            caption.font = Typography.sectionHeader
            caption.textColor = .tertiaryLabelColor
            stack.addArrangedSubview(caption)
            let card = StatusItemController(actions: nil)
            card.titleForPath = { _ in "Современное искусство и ИИ" }
            card.update(state: appState, consentAppName: consentApp, recordingStartedAt: startedAt)
            if label.hasSuffix("narrow detail column") { card.view.availableWidth = 100 }
            demoCards.append(card)
            stack.addArrangedSubview(card.view)
        }
        let background = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor)
        ])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 900),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.backgroundColor = Palette.window
        window.title = "States"
        window.titleVisibility = .hidden
        window.contentView = background
        window.setContentSize(background.fittingSize)
        window.center()
        return window
    }

    private static var demoCards: [StatusItemController] = []

    private static func captureDetail(_ library: RecordingManagerWindow, segment: Int, marker: String, destination: URL) async throws {
        library.segmentedControl.selectedSegment = segment
        library.loadContentForSelectedTab()
        try await wait { library.contentTextView.string.contains(marker) }
        guard let window = library.window else { throw CocoaError(.fileReadUnknown) }
        window.makeFirstResponder(library.tableView)
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        try await snapshot(window, to: destination)
    }

    private static func snapshot(_ window: NSWindow, to destination: URL, sheet: NSWindow? = nil) async throws {
        try await Task.sleep(nanoseconds: 300_000_000)
        guard let frameView = window.contentView?.superview else { throw ShotError("no frame view") }
        var image = render(frameView)
        if let sheet, let sheetView = sheet.contentView {
            let overlay = render(sheetView)
            let bounds = frameView.bounds
            let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: image.pixelsWide, pixelsHigh: image.pixelsHigh,
                                          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                          colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            guard let canvas, let context = NSGraphicsContext(bitmapImageRep: canvas) else { throw CocoaError(.fileWriteUnknown) }
            canvas.size = bounds.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            image.draw(in: bounds)
            let size = sheetView.bounds.size
            let top = bounds.height - window.contentLayoutRect.maxY
            let rect = NSRect(x: (bounds.width - size.width) / 2, y: bounds.height - top - 12 - size.height,
                              width: size.width, height: size.height)
            let shape = NSBezierPath(roundedRect: rect, xRadius: 16, yRadius: 16)
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
            shadow.shadowBlurRadius = 24
            shadow.shadowOffset = NSSize(width: 0, height: -8)
            NSGraphicsContext.saveGraphicsState()
            shadow.set()
            var fill = NSColor.windowBackgroundColor.cgColor
            window.effectiveAppearance.performAsCurrentDrawingAppearance { fill = NSColor.windowBackgroundColor.cgColor }
            (NSColor(cgColor: fill) ?? .windowBackgroundColor).setFill()
            shape.fill()
            NSGraphicsContext.restoreGraphicsState()
            shape.addClip()
            overlay.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
            image = canvas
        }
        guard let png = image.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: destination, options: .atomic)
    }

    private static func render(_ view: NSView) -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return NSBitmapImageRep() }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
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
