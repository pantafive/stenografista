import AppKit
import ServiceManagement

public final class SettingsViewController: NSObject {
    public enum Section: Int, CaseIterable {
        case general, recognition, excludedApps, mcp, browser

        var title: String {
            switch self {
            case .general: return "General"
            case .recognition: return "Recognition"
            case .excludedApps: return "Excluded Apps"
            case .mcp: return "AI Agents"
            case .browser: return "Browser"
            }
        }

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .recognition: return "waveform"
            case .excludedApps: return "nosign"
            case .mcp: return "point.3.connected.trianglepath.dotted"
            case .browser: return "globe"
            }
        }

        var toolbarID: NSToolbarItem.Identifier { NSToolbarItem.Identifier("settings.\(rawValue)") }
    }

    static let formWidth: CGFloat = 520
    private static let windowWidth: CGFloat = 680

    public private(set) lazy var view: NSView = NSView()

    private var activeSection = Section.general
    private weak var app: App?
    private weak var window: NSWindow?
    private var panes: [Section: NSView] = [:]

    private var launchAtLoginSwitch: NSSwitch?
    private var autoUpdateSwitch: NSSwitch?
    private var preventSleepSwitch: NSSwitch?
    private var autoCleanPopup: NSPopUpButton?
    private var keepWAVSwitch: NSSwitch?
    private var saveDebugFilesSwitch: NSSwitch?
    private var systemAudioStatusLabel: NSTextField?
    private var systemAudioTestButton: NSButton?
    private var systemAudioTestInFlight = false
    private var sttModelPopup: NSPopUpButton?
    private var sttLanguagePopup: NSPopUpButton?
    private var preciseWordTimingSwitch: NSSwitch?
    private var summaryEnabledSwitch: NSSwitch?
    private var summariesDetail: NSTextField?
    private var summaryCustomField: NSTextView?
    private var summaryModelPopup: NSPopUpButton?
    private var sttModelDetail: NSTextField?
    private var summaryModelDetail: NSTextField?
    private var summaryLanguagePopup: NSPopUpButton?
    private var excludedAppsTable: NSTableView?
    private var excludedAppsHeight: NSLayoutConstraint?
    private var removeExcludedButton: NSButton?
    private var mcpServerSwitch: NSSwitch?
    private var browserRows: [(browser: BrowserExtensionOffer.Browser, detail: NSTextField, button: NSButton)] = []
    private var agentSwitches: [(agent: AgentRegistrar.Agent, toggle: NSSwitch, detail: NSTextField)] = []
    private var claudeDesktopSwitch: NSSwitch?
    private var claudeDesktopUpdate: NSButton?
    private var claudeDesktopDetail: NSTextField?
    private var claudeDesktopInstalling = false
    private let claudeDesktopExtension: ClaudeDesktopExtension

    private let agentRegistrar: AgentRegistrar
    private var excludedAppsEntries: [(bundleID: String, name: String)] = []

    public init(app: App, agentRegistrar: AgentRegistrar = AgentRegistrar(),
                claudeDesktopExtension: ClaudeDesktopExtension = ClaudeDesktopExtension()) {
        self.agentRegistrar = agentRegistrar
        self.claudeDesktopExtension = claudeDesktopExtension
        self.app = app
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(applicationDidBecomeActive),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
    }

    public func show(section: Section? = nil) {
        if panes.isEmpty { buildPanes() }
        reloadValues()
        showSection(section ?? activeSection)
    }

    func attach(to window: NSWindow) {
        self.window = window
        let toolbar = NSToolbar(identifier: "SettingsToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .preference
        window.contentView = view
    }

    // MARK: - Construction

    private func buildPanes() {
        panes[.general] = buildGeneralView()
        panes[.recognition] = buildRecognitionView()
        panes[.excludedApps] = buildExcludedAppsView()
        panes[.mcp] = buildMCPView()
        panes[.browser] = buildBrowserView()
        NotificationCenter.default.addObserver(self, selector: #selector(browserExtensionChanged),
                                               name: BrowserExtensionOffer.changed, object: nil)
        sttModelPopup?.setAccessibilityLabel("Speech Recognition Model")
        sttLanguagePopup?.setAccessibilityLabel("Speech Recognition Language")
        summaryModelPopup?.setAccessibilityLabel("Summary Model")
        summaryLanguagePopup?.setAccessibilityLabel("Summary Language")
        autoCleanPopup?.setAccessibilityLabel("Delete Audio")
    }

    private func showSection(_ section: Section) {
        activeSection = section
        window?.toolbar?.selectedItemIdentifier = section.toolbarID
        window?.title = section.title
        view.subviews.forEach { $0.removeFromSuperview() }
        guard let pane = panes[section] else { return }
        if section == .excludedApps { reloadExcludedApps() }
        pane.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pane)
        NSLayoutConstraint.activate([
            pane.topAnchor.constraint(equalTo: view.topAnchor, constant: 22),
            pane.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            pane.widthAnchor.constraint(equalToConstant: Self.formWidth)
        ])
        fitWindow(to: pane)
    }

    private func fitWindow(to pane: NSView) {
        pane.layoutSubtreeIfNeeded()
        let height = max(pane.fittingSize.height + 22 + 36, 300)
        guard let window else { return }
        let content = NSSize(width: Self.windowWidth, height: height)
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: content))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: true, animate: window.isVisible)
    }

    // MARK: - General

    private func buildGeneralView() -> NSView {
        let launch = makeSwitch(#selector(toggleLaunchAtLogin), "Launch at login")
        let updates = makeSwitch(#selector(toggleAutoUpdate), "Check for updates automatically")
        let sleep = makeSwitch(#selector(togglePreventSleep), "Prevent sleep while processing")
        launchAtLoginSwitch = launch
        autoUpdateSwitch = updates
        preventSleepSwitch = sleep

        let clean = NSPopUpButton(frame: .zero, pullsDown: false)
        for (title, days) in [("Never", 0), ("Immediately", -1), ("After 7 days", 7), ("After 30 days", 30), ("After 90 days", 90)] {
            clean.addItem(withTitle: title)
            clean.lastItem?.representedObject = days
        }
        clean.target = self
        clean.action = #selector(selectAutoClean(_:))
        autoCleanPopup = clean

        let test = NSButton(title: "Test", target: self, action: #selector(testSystemAudio))
        Self.styleSecondary(test)
        systemAudioTestButton = test
        let audioRow = SettingsForm.row("System audio", detail: " ", control: test)
        systemAudioStatusLabel = audioRow.detail

        let keepWAV = makeSwitch(#selector(toggleKeepWAV), "Keep WAV files")
        let debug = makeSwitch(#selector(toggleSaveDebugFiles), "Save debug files")
        keepWAVSwitch = keepWAV
        saveDebugFilesSwitch = debug

        return SettingsForm.stack([
            SettingsForm.group([
                SettingsForm.row("Launch at login", control: launch).view,
                SettingsForm.row("Check for updates automatically", control: updates).view,
                SettingsForm.row("Prevent sleep while processing", detail: "Keeps the Mac awake until transcripts and summaries are done.",
                                 control: sleep).view
            ]),
            SettingsForm.group([
                SettingsForm.row("Delete audio", detail: "Transcripts, summaries and locked recordings stay.", control: clean).view,
                audioRow.view
            ]),
            SettingsForm.group([
                SettingsForm.row("Keep WAV files", control: keepWAV).view,
                SettingsForm.row("Save debug files", detail: "For troubleshooting. They contain the text of your calls.",
                                 control: debug).view
            ])
        ])
    }

    // MARK: - Recognition

    private func buildRecognitionView() -> NSView {
        let sttModel = Self.popup(STTModel.allCases.map { ($0.displayName, $0.rawValue) }, target: self, action: #selector(selectSTTModel(_:)))
        STTModelPopup.disableUnsupported(in: sttModel)
        let sttLanguage = Self.popup(SupportedLanguages.all.map { ($0.name, $0.code) }, target: self, action: #selector(selectSTTLanguage(_:)))
        let summaryModel = Self.popup(Config.summaryModelChoices.map { (Self.shortModelName($0.name), $0.id) },
                                      target: self, action: #selector(selectSummaryModel(_:)))
        let summaryLanguage = Self.popup(SupportedLanguages.all.map { ($0.code == nil ? "Same as the call" : $0.name, $0.code) },
                                         target: self, action: #selector(selectSummaryLanguage(_:)))
        let wordTiming = makeSwitch(#selector(togglePreciseWordTiming), "Precise word timing")
        let summaries = makeSwitch(#selector(toggleSummaryEnabled), "Summaries")
        sttModelPopup = sttModel
        sttLanguagePopup = sttLanguage
        preciseWordTimingSwitch = wordTiming
        summaryEnabledSwitch = summaries
        summaryModelPopup = summaryModel
        summaryLanguagePopup = summaryLanguage
        let sttModelRow = SettingsForm.row("Model", detail: Self.sttModelNote, control: sttModel)
        let summaryModelRow = SettingsForm.row("Model", detail: "", control: summaryModel)
        let summariesRow = SettingsForm.row("Summaries", detail: "", control: summaries)
        summariesDetail = summariesRow.detail
        sttModelDetail = sttModelRow.detail
        summaryModelDetail = summaryModelRow.detail
        return SettingsForm.stack([
            SettingsForm.section("Speech"),
            SettingsForm.group([
                sttModelRow.view,
                SettingsForm.row("Language", detail: "Pick one for single-language calls.", control: sttLanguage).view,
                SettingsForm.row("Precise word timing", detail: "Uses Qwen3-ForcedAligner-0.6B (Alibaba). Whisper models only.",
                                 control: wordTiming).view
            ]),
            SettingsForm.section("Summary"),
            SettingsForm.group([
                summariesRow.view,
                summaryModelRow.view,
                SettingsForm.row("Language", control: summaryLanguage).view,
                buildCustomPromptRow()
            ])
        ], spacing: 8, sectionGap: 20)
    }

    private static let sttModelNote = "Downloaded once, then works offline."

    private func refreshRecommendations() {
        let memory = ModelRecommendation.Memory.current()
        let language = sttLanguagePopup?.selectedItem?.representedObject as? String
        let speech = ModelRecommendation.speech(language: language, memory: memory)
        let summary = ModelRecommendation.summary(memory: memory)
        if let popup = sttModelPopup { speech.mark(popup) }
        if let popup = summaryModelPopup { summary.mark(popup) }
        sttModelDetail?.stringValue = Self.sttModelNote + "\n" + speech.detail
        summaryModelDetail?.stringValue = summary.detail
    }

    private func buildCustomPromptRow() -> NSView {
        let title = NSTextField(labelWithString: "Custom prompt")
        title.font = .systemFont(ofSize: 13)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 8
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = Palette.separator.cgColor
        let text = PlaceholderTextView()
        text.placeholder = "Optional. Leave empty for the built-in summary."
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.textContainerInset = NSSize(width: 6, height: 8)
        text.textContainer?.widthTracksTextView = true
        text.font = .systemFont(ofSize: 13)
        text.drawsBackground = true
        text.backgroundColor = .textBackgroundColor
        text.isRichText = false
        text.delegate = self
        scroll.documentView = text
        summaryCustomField = text
        let box = NSView()
        for sub in [title, scroll] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
            title.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 62),
            scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12)
        ])
        return box
    }

    // MARK: - Excluded apps

    private func buildExcludedAppsView() -> NSView {
        let table = NSTableView()
        table.style = .plain
        table.backgroundColor = .clear
        table.headerView = nil
        table.rowHeight = 48
        table.intercellSpacing = .zero
        table.gridStyleMask = .solidHorizontalGridLineMask
        table.gridColor = Palette.separator
        table.dataSource = self
        table.delegate = self
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("app")))
        excludedAppsTable = table
        let group = GroupBoxView()
        group.layer?.masksToBounds = true
        table.translatesAutoresizingMaskIntoConstraints = false
        group.addSubview(table)
        let height = table.heightAnchor.constraint(equalToConstant: 48)
        excludedAppsHeight = height
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: group.topAnchor),
            table.leadingAnchor.constraint(equalTo: group.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: group.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: group.bottomAnchor),
            height
        ])
        let add = Self.roundButton("plus", "Add an app", #selector(addExcludedApp), target: self)
        let remove = Self.roundButton("minus", "Remove the selected app", #selector(removeExcludedApp), target: self)
        remove.isEnabled = false
        removeExcludedButton = remove
        let buttons = NSStackView(views: [add, remove])
        buttons.spacing = 6
        return SettingsForm.stack([
            SettingsForm.note("These apps never start a recording, even when they use the microphone."),
            group,
            buttons
        ], spacing: 8)
    }

    // MARK: - AI agents

    private func buildMCPView() -> NSView {
        let server = makeSwitch(#selector(toggleMCPServer(_:)), "Let AI agents read recordings")
        mcpServerSwitch = server
        agentSwitches = []
        var agentRows: [NSView] = []
        for agent in AgentRegistrar.Agent.allCases {
            let toggle = makeSwitch(#selector(toggleAgent(_:)), agent.rawValue)
            let row = SettingsForm.row(agent.rawValue, detail: " ", control: toggle)
            agentSwitches.append((agent, toggle, row.detail))
            agentRows.append(row.view)
        }
        let copy = NSPopUpButton(frame: .zero, pullsDown: true)
        copy.addItem(withTitle: "Copy")
        for (index, entry) in MCPServer.setupSnippets(token: "").enumerated() {
            copy.addItem(withTitle: entry.label)
            copy.lastItem?.tag = index
            copy.lastItem?.target = self
            copy.lastItem?.action = #selector(copyMCPSnippet(_:))
        }
        let claudeToggle = makeSwitch(#selector(toggleClaudeDesktop(_:)), "Claude Desktop")
        claudeDesktopSwitch = claudeToggle
        let update = NSButton(title: "Update", target: self, action: #selector(updateClaudeDesktopExtension))
        update.controlSize = .small
        Self.styleSecondary(update)
        update.setAccessibilityLabel("Update the Claude Desktop extension")
        update.isHidden = true
        claudeDesktopUpdate = update
        let claudeControls = NSStackView(views: [update, claudeToggle])
        claudeControls.spacing = 8
        let claudeDesktop = SettingsForm.row("Claude Desktop", detail: " ", control: claudeControls)
        claudeDesktopDetail = claudeDesktop.detail
        agentRows.append(claudeDesktop.view)
        copy.setAccessibilityLabel("Copy setup")
        let endpoint = SettingsForm.row("Endpoint and token", detail: "http://127.0.0.1:\(MCPServer.port)/mcp", control: copy)
        endpoint.detail.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        return SettingsForm.stack([
            SettingsForm.group([
                SettingsForm.row("Let AI agents read recordings",
                                 detail: "Lets AI agents on this Mac read your transcripts and summaries. "
                                     + "An agent may send what it reads to its AI provider.",
                                 control: server).view
            ]),
            SettingsForm.section("Connected agents"),
            SettingsForm.group(agentRows),
            SettingsForm.note("Turning an agent on adds Stenografista to it. Claude Desktop asks you to confirm the install."),
            SettingsForm.section("Other agents"),
            SettingsForm.group([endpoint.view])
        ], spacing: 8, sectionGap: 20)
    }

    // MARK: - Browser

    private func buildBrowserView() -> NSView {
        let rows = BrowserExtensionOffer.Browser.allCases.map { browser in
            let button = NSButton(title: "Get Extension\u{2026}", target: self, action: #selector(openExtensionPage))
            let row = SettingsForm.row(browser.name, detail: " ", control: button)
            browserRows.append((browser, row.detail, button))
            return row.view
        }
        let intro = SettingsForm.row(
            "Names from browser calls",
            detail: "In Google Meet and Jitsi Meet, the Stenografista extension tells the app who speaks and what "
                + "each participant is called. Transcripts show names instead of Voice 1 and Voice 2.",
            control: NSView()
        )
        let voices = SettingsForm.row(
            "Voices only",
            detail: "The app tells voices apart and names the people you have linked to a voice. "
                + "Other participants stay Voice 1, Voice 2.",
            control: NSView()
        )
        return SettingsForm.stack([
            SettingsForm.group([intro.view] + rows),
            SettingsForm.note("Names and speaking times go only to this app. The extension sends nothing online."),
            SettingsForm.section("Without the extension"),
            SettingsForm.group([voices.view])
        ], spacing: 8, sectionGap: 20)
    }

    private func reloadBrowserState() {
        let connected = app?.browserBridge.connectedExtensions ?? [:]
        for row in browserRows {
            let seen = BrowserExtensionOffer.wasSeen(row.browser)
            if let version = connected[row.browser.rawValue] {
                row.detail.stringValue = version.isEmpty ? "Connected" : "Connected \u{00B7} version \(version)"
            } else {
                row.detail.stringValue = seen ? "Installed, not connected now" : "Not installed"
            }
            row.button.title = seen ? "Open Page" : "Get Extension\u{2026}"
            row.button.bezelColor = seen ? nil : BrandColors.accent
        }
    }

    @objc private func browserExtensionChanged() {
        reloadBrowserState()
    }

    @objc private func openExtensionPage() {
        BrowserExtensionOffer.openPage()
    }

    // MARK: - Helpers

    private func makeSwitch(_ action: Selector, _ label: String) -> NSSwitch {
        let toggle = NSSwitch()
        toggle.target = self
        toggle.action = action
        toggle.setAccessibilityLabel(label)
        return toggle
    }

    private static func popup(_ items: [(String, String?)], target: AnyObject, action: Selector) -> NSPopUpButton {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for (title, value) in items {
            popup.addItem(withTitle: title)
            popup.lastItem?.representedObject = value
        }
        popup.target = target
        popup.action = action
        return popup
    }

    private static func shortModelName(_ name: String) -> String {
        guard let paren = name.firstIndex(of: "(") else { return name }
        return name[..<paren].trimmingCharacters(in: .whitespaces)
    }

    static func styleSecondary(_ button: NSButton) {
        button.bezelStyle = .push
        if #available(macOS 26.0, *) { button.bezelStyle = .glass }
    }

    private static func roundButton(_ symbol: String, _ label: String, _ action: Selector, target: AnyObject) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(),
                              target: target, action: action)
        button.bezelStyle = .circular
        button.toolTip = label
        return button
    }

    private func selectPopupItem(_ popup: NSPopUpButton?, matching value: String?) {
        guard let popup else { return }
        for index in 0..<popup.numberOfItems where popup.item(at: index)?.representedObject as? String == value {
            popup.selectItem(at: index)
            return
        }
    }

    private func reloadValues() {
        guard let app else { return }
        let config = app.config
        launchAtLoginSwitch?.state = SMAppService.mainApp.status == .enabled ? .on : .off
        autoUpdateSwitch?.state = (app.autoUpdater?.automaticallyChecksForUpdates ?? true) ? .on : .off
        preventSleepSwitch?.state = config.preventSleepWhileProcessing ? .on : .off
        if let popup = autoCleanPopup,
           let index = (0..<popup.numberOfItems).first(where: { popup.item(at: $0)?.representedObject as? Int == config.autoCleanAudioDays }) {
            popup.selectItem(at: index)
        }
        refreshSystemAudioTest()
        keepWAVSwitch?.state = config.keepWAVFiles ? .on : .off
        saveDebugFilesSwitch?.state = config.saveDebugFiles ? .on : .off
        mcpServerSwitch?.state = config.mcpServerEnabled ? .on : .off
        for (agent, toggle, detail) in agentSwitches {
            let installed = agentRegistrar.isInstalled(agent)
            toggle.isEnabled = installed
            toggle.state = agentRegistrar.isRegistered(agent) ? .on : .off
            detail.stringValue = installed ? "" : "Not installed"
            detail.isHidden = installed
        }
        refreshClaudeDesktopExtension()
        selectPopupItem(sttModelPopup, matching: config.sttModel.rawValue)
        selectPopupItem(sttLanguagePopup, matching: config.sttLanguage)
        preciseWordTimingSwitch?.state = config.preciseWordTiming ? .on : .off
        updatePreciseWordTimingAvailability(for: config.sttModel)
        if let field = summaryCustomField, window?.firstResponder !== field {
            field.string = config.summaryPrompt == .custom ? (config.summaryCustomPrompt ?? "") : ""
        }
        selectPopupItem(summaryModelPopup, matching: config.summaryModel)
        selectPopupItem(summaryLanguagePopup, matching: config.summaryLanguage)
        summaryEnabledSwitch?.state = config.summaryEnabled ? .on : .off
        updateSummaryControls(enabled: config.summaryEnabled)
        refreshRecommendations()
        reloadBrowserState()
    }

    private func reloadExcludedApps() {
        guard let app else { return }
        excludedAppsEntries = app.blacklist.allEntries()
        excludedAppsTable?.reloadData()
        excludedAppsHeight?.constant = CGFloat(max(1, excludedAppsEntries.count)) * 48
        updateRemoveButton()
    }

    private func updateRemoveButton() {
        let row = excludedAppsTable?.selectedRow ?? -1
        removeExcludedButton?.isEnabled = row >= 0 && row < excludedAppsEntries.count
    }

    // MARK: - Actions

    @objc private func toggleLaunchAtLogin() {
        if SMAppService.mainApp.status == .enabled {
            try? SMAppService.mainApp.unregister()
        } else {
            try? SMAppService.mainApp.register()
        }
        launchAtLoginSwitch?.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func toggleAutoUpdate() {
        app?.autoUpdater?.automaticallyChecksForUpdates = autoUpdateSwitch?.state == .on
    }

    @objc private func togglePreventSleep() {
        app?.setPreventSleepWhileProcessing(preventSleepSwitch?.state == .on)
    }

    @objc private func selectAutoClean(_ sender: NSPopUpButton) {
        guard let days = sender.selectedItem?.representedObject as? Int else { return }
        app?.setAutoCleanAudioDays(days)
    }

    @objc private func toggleKeepWAV() {
        app?.setKeepWAVFiles(keepWAVSwitch?.state == .on)
    }

    @objc private func toggleSaveDebugFiles() {
        app?.setSaveDebugFiles(saveDebugFilesSwitch?.state == .on)
    }

    private func refreshSystemAudioTest() {
        let record = ConfigStore.loadSystemAudioTest()
        systemAudioStatusLabel?.stringValue = Self.audioStatus(SystemAudioTest.statusText(record))
        systemAudioStatusLabel?.textColor = SystemAudioTest.shouldSuggest(record) ? .controlAccentColor : .secondaryLabelColor
        let canRun = (app?.canTestSystemAudio ?? false) && !systemAudioTestInFlight
        systemAudioTestButton?.isEnabled = canRun
        systemAudioTestButton?.toolTip = canRun ? "Plays a short tone and checks that it is captured" : "Not available during a call or recording"
    }

    static func audioStatus(_ text: String) -> String {
        let prefix = "System audio: "
        let body = text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text
        return body.prefix(1).uppercased() + body.dropFirst()
    }

    @objc private func testSystemAudio() {
        guard let app else { return }
        systemAudioTestInFlight = true
        systemAudioTestButton?.isEnabled = false
        systemAudioStatusLabel?.stringValue = "Testing\u{2026} a short tone plays"
        systemAudioStatusLabel?.textColor = .secondaryLabelColor
        app.testSystemAudio { [weak self] record in
            DispatchQueue.main.async {
                guard let self else { return }
                self.systemAudioTestInFlight = false
                self.refreshSystemAudioTest()
                if record == nil {
                    self.systemAudioStatusLabel?.stringValue = "Not tested, a call or recording is active"
                }
            }
        }
    }

    @objc private func toggleMCPServer(_ sender: NSSwitch) {
        let enable = sender.state == .on
        if enable, !StatusBarController.confirmMCPPrivacyNotice() {
            sender.state = .off
            return
        }
        app?.setMCPServerEnabled(enable)
    }

    @objc private func copyMCPSnippet(_ sender: NSMenuItem) {
        let snippets = MCPServer.setupSnippets
        guard sender.tag >= 0, sender.tag < snippets.count else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippets[sender.tag].snippet, forType: .string)
    }

    @objc private func applicationDidBecomeActive() {
        claudeDesktopInstalling = false
        refreshClaudeDesktopExtension()
    }

    private func refreshClaudeDesktopExtension() {
        showClaudeDesktop(blocked: app?.config.claudeDesktopBlocked ?? false)
    }

    private func showClaudeDesktop(blocked: Bool) {
        guard let toggle = claudeDesktopSwitch, let detail = claudeDesktopDetail else { return }
        let row = ClaudeDesktopExtension.row(for: claudeDesktopExtension.state(), blocked: blocked,
                                             installing: claudeDesktopInstalling)
        toggle.state = row.isOn ? .on : .off
        toggle.isEnabled = row.isEnabled
        detail.stringValue = row.detail ?? ""
        detail.isHidden = row.detail == nil
        claudeDesktopUpdate?.isHidden = !row.showsUpdate
    }

    @objc private func toggleClaudeDesktop(_ sender: NSSwitch) {
        guard sender.state == .on else {
            app?.setClaudeDesktopBlocked(true)
            showClaudeDesktop(blocked: true)
            return
        }
        guard StatusBarController.confirmMCPPrivacyNotice() else {
            sender.state = .off
            return
        }
        _ = MCPServer.authToken()
        if let app, !app.config.mcpServerEnabled {
            app.setMCPServerEnabled(true)
            mcpServerSwitch?.state = .on
        }
        app?.setClaudeDesktopBlocked(false)
        switch claudeDesktopExtension.state() {
        case .notInstalled:
            claudeDesktopInstalling = true
            claudeDesktopExtension.openInstaller()
        case .installed(_, false, _):
            ClaudeDesktopExtension.openExtensionsSettings()
        default:
            break
        }
        showClaudeDesktop(blocked: false)
    }

    @objc private func updateClaudeDesktopExtension() {
        claudeDesktopExtension.openInstaller()
    }

    @objc private func toggleAgent(_ sender: NSSwitch) {
        guard let agent = agentSwitches.first(where: { $0.toggle === sender })?.agent else { return }
        let register = sender.state == .on
        if register, !StatusBarController.confirmMCPPrivacyNotice() {
            sender.state = .off
            return
        }
        do {
            try agentRegistrar.setRegistered(register, agent)
            if register, let app, !app.config.mcpServerEnabled {
                app.setMCPServerEnabled(true)
                mcpServerSwitch?.state = .on
            }
        } catch {
            sender.state = register ? .off : .on
        }
    }

    @objc private func selectSTTModel(_ sender: NSPopUpButton) {
        guard let rawValue = sender.selectedItem?.representedObject as? String,
              let model = STTModel(rawValue: rawValue) else { return }
        app?.setSTTModel(model)
        updatePreciseWordTimingAvailability(for: model)
    }

    @objc private func togglePreciseWordTiming() {
        app?.setPreciseWordTiming(preciseWordTimingSwitch?.state == .on)
    }

    private func updatePreciseWordTimingAvailability(for model: STTModel) {
        preciseWordTimingSwitch?.isEnabled = model.prefersMergedAudio
    }

    @objc private func toggleSummaryEnabled() {
        let enabled = summaryEnabledSwitch?.state == .on
        app?.setSummaryEnabled(enabled)
        updateSummaryControls(enabled: enabled)
        if let pane = panes[.recognition] { fitWindow(to: pane) }
        RecordingContentCache.invalidate()
    }

    private func updateSummaryControls(enabled: Bool) {
        summariesDetail?.isHidden = enabled
        summariesDetail?.stringValue = RecordingTitle.isAppleModelAvailable
            ? "Recordings still get a short title, written on this Mac by Apple Intelligence."
            : "Titles need Apple Intelligence. Without it, recordings are named after the people or the app."
        summaryModelPopup?.isEnabled = enabled
        summaryLanguagePopup?.isEnabled = enabled
        summaryCustomField?.isEditable = enabled
        summaryCustomField?.isSelectable = enabled
        summaryCustomField?.textColor = enabled ? .textColor : .disabledControlTextColor
        summaryCustomField?.enclosingScrollView?.alphaValue = enabled ? 1 : 0.5
    }

    @objc private func selectSTTLanguage(_ sender: NSPopUpButton) {
        app?.setSTTLanguage(sender.selectedItem?.representedObject as? String)
        refreshRecommendations()
        if let pane = panes[.recognition] { fitWindow(to: pane) }
    }

    @objc private func selectSummaryModel(_ sender: NSPopUpButton) {
        guard let modelID = sender.selectedItem?.representedObject as? String else { return }
        app?.setSummaryModel(modelID)
    }

    @objc private func selectSummaryLanguage(_ sender: NSPopUpButton) {
        app?.setSummaryLanguage(sender.selectedItem?.representedObject as? String)
    }

    @objc private func addExcludedApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Exclude"
        panel.message = "Choose an app that should never start a recording"
        guard let win = view.window else { return }
        panel.beginSheetModal(for: win) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            let bundleID = Bundle(url: url)?.bundleIdentifier ?? url.deletingPathExtension().lastPathComponent
            self?.app?.addToBlacklist(bundleID: bundleID, name: url.deletingPathExtension().lastPathComponent)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self?.reloadExcludedApps() }
        }
    }

    @objc private func removeExcludedApp() {
        guard let table = excludedAppsTable else { return }
        let row = table.selectedRow
        guard row >= 0, row < excludedAppsEntries.count else { return }
        app?.removeFromBlacklist(bundleID: excludedAppsEntries[row].bundleID)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.reloadExcludedApps() }
    }

    @objc private func toolbarSectionClicked(_ sender: NSToolbarItem) {
        guard let section = Section.allCases.first(where: { $0.toolbarID == sender.itemIdentifier }) else { return }
        reloadValues()
        showSection(section)
    }
}

// MARK: - Toolbar

extension SettingsViewController: NSToolbarDelegate {
    public func toolbar(_: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                        willBeInsertedIntoToolbar _: Bool) -> NSToolbarItem? {
        guard let section = Section.allCases.first(where: { $0.toolbarID == itemIdentifier }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = section.title
        item.image = NSImage(systemSymbolName: section.symbol, accessibilityDescription: section.title)
        item.target = self
        item.action = #selector(toolbarSectionClicked(_:))
        return item
    }

    public func toolbarDefaultItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        Section.allCases.map(\.toolbarID)
    }

    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    public func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }
}

// MARK: - Excluded apps table

extension SettingsViewController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in _: NSTableView) -> Int {
        max(1, excludedAppsEntries.count)
    }

    public func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        guard row < excludedAppsEntries.count else {
            return ExcludedAppCell(name: "No excluded apps", icon: nil, placeholder: true)
        }
        let entry = excludedAppsEntries[row]
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: entry.bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        return ExcludedAppCell(name: entry.name, icon: icon, placeholder: false)
    }

    public func tableView(_: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
        FlatSelectionRowView()
    }

    public func tableView(_: NSTableView, shouldSelectRow row: Int) -> Bool {
        row < excludedAppsEntries.count
    }

    public func tableViewSelectionDidChange(_: Notification) {
        updateRemoveButton()
    }
}

extension SettingsViewController: NSTextViewDelegate {
    public func textDidChange(_ notification: Notification) {
        guard let textView = notification.object as? NSTextView, textView === summaryCustomField else { return }
        let isCustom = !textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        app?.setSummaryCustomPrompt(isCustom ? textView.string : nil)
        if isCustom != (app?.config.summaryPrompt == .custom) {
            app?.setSummaryPrompt(isCustom ? .custom : .meetingSummary)
        }
    }
}

// MARK: - Form building

enum SettingsForm {
    struct Row {
        let view: NSView
        let detail: NSTextField
    }

    static func row(_ title: String, detail: String? = nil, control: NSView) -> Row {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13)
        let detailLabel = NSTextField(wrappingLabelWithString: detail ?? "")
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.isHidden = detail == nil
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let text = NSStackView(views: [titleLabel, detailLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        let row = NSView()
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        control.setContentHuggingPriority(.required, for: .horizontal)
        for view in [text, control] {
            view.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(view)
        }
        NSLayoutConstraint.activate([
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            text.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            text.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 8),
            text.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            control.leadingAnchor.constraint(greaterThanOrEqualTo: text.trailingAnchor, constant: 16),
            control.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor)
        ])
        return Row(view: row, detail: detailLabel)
    }

    static func group(_ rows: [NSView]) -> NSView {
        let box = GroupBoxView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        for (index, row) in rows.enumerated() {
            if index > 0 { stack.addArrangedSubview(hairline()) }
            stack.addArrangedSubview(row)
        }
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -12)
        ])
        return box
    }

    static func hairline() -> NSView {
        let line = NSBox()
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = Palette.separator
        line.translatesAutoresizingMaskIntoConstraints = false
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return line
    }

    static func section(_ title: String) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = Typography.sectionHeader
        label.textColor = .tertiaryLabelColor
        return label
    }

    static func note(_ text: String) -> NSView {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        return label
    }

    static func stack(_ views: [NSView], spacing: CGFloat = 16, sectionGap: CGFloat? = nil) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        for (index, view) in views.enumerated() {
            view.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(view)
            if !(view is NSStackView) || views.count == 1 {
                view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            if let sectionGap, index + 1 < views.count, views[index + 1] is NSTextField,
               (views[index + 1] as? NSTextField)?.font == Typography.sectionHeader {
                stack.setCustomSpacing(sectionGap, after: view)
            }
        }
        return stack
    }
}

private final class PlaceholderTextView: NSTextView {
    var placeholder = ""

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        let origin = NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0), y: textContainerInset.height)
        NSAttributedString(string: placeholder, attributes: [
            .font: font ?? .systemFont(ofSize: 13), .foregroundColor: NSColor.placeholderTextColor
        ]).draw(at: origin)
    }
}

private final class ExcludedAppCell: NSTableCellView {
    init(name: String, icon: NSImage?, placeholder: Bool) {
        super.init(frame: .zero)
        let label = NSTextField(labelWithString: name)
        label.font = .systemFont(ofSize: 13)
        label.textColor = placeholder ? .tertiaryLabelColor : .labelColor
        textField = label
        let image = NSImageView()
        image.image = icon ?? Self.letterTile(name)
        image.isHidden = placeholder
        imageView = image
        for view in [image, label] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 24),
            image.heightAnchor.constraint(equalToConstant: 24),
            label.leadingAnchor.constraint(equalTo: placeholder ? leadingAnchor : image.trailingAnchor, constant: placeholder ? 12 : 10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("ExcludedAppCell is built in code only")
    }

    private static func letterTile(_ name: String) -> NSImage {
        let color = BrandColors.speakerColor(nil, index: name.unicodeScalars.reduce(0) { $0 + Int($1.value) })
        let letter = String(name.prefix(1)).uppercased()
        return NSImage(size: NSSize(width: 24, height: 24), flipped: false) { rect in
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
            let text = NSAttributedString(string: letter, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white
            ])
            let size = text.size()
            text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            return true
        }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { textField?.textColor = backgroundStyle == .emphasized ? .white : .labelColor }
    }
}

private final class FlatSelectionRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set { _ = newValue }
    }

    override func drawSelection(in _: NSRect) {
        Palette.accent.setFill()
        bounds.fill()
    }
}
