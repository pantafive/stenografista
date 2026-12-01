import AppKit
import ServiceManagement

// MARK: - Settings Tab

public final class SettingsViewController: NSObject {
    public enum Section: Int, CaseIterable {
        case general, recognition, excludedApps, mcp, about

        var title: String {
            switch self {
            case .general: return "General"
            case .recognition: return "Recognition"
            case .excludedApps: return "Excluded Apps"
            case .mcp: return "MCP"
            case .about: return "About"
            }
        }

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .recognition: return "brain"
            case .excludedApps: return "nosign"
            case .mcp: return "point.3.connected.trianglepath.dotted"
            case .about: return "info.circle"
            }
        }
    }

    private static let formSize = NSSize(width: 500, height: 460)
    private static let sidebarWidth: CGFloat = 200

    public private(set) lazy var view: NSView = buildView()

    private let sectionsTable = NSTableView()
    private let paneContainer = NSView()
    private let aboutViewController = AboutViewController()
    private var activeSection = Section.general

    private weak var app: App?

    private var generalView: NSView?
    private var recognitionView: NSView?
    private var excludedAppsView: NSView?
    private var mcpView: NSView?

    private var launchAtLoginSwitch: NSSwitch?
    private var autoUpdateSwitch: NSSwitch?
    private var autoCleanPopup: NSPopUpButton?
    private var keepWAVSwitch: NSSwitch?
    private var saveSummaryDebugSwitch: NSSwitch?
    private var systemAudioStatusLabel: NSTextField?
    private var systemAudioTestButton: NSButton?
    private var systemAudioTestInFlight = false
    private var sttModelPopup: NSPopUpButton?
    private var sttLanguagePopup: NSPopUpButton?
    private var summaryCustomSwitch: NSSwitch?
    private var summaryCustomField: NSTextView?
    private var summaryModelPopup: NSPopUpButton?
    private var summaryLanguagePopup: NSPopUpButton?
    private var excludedAppsTable: NSTableView?
    private var excludedAppsScrollView: NSScrollView?
    private var removeExcludedButton: NSButton?
    private var mcpServerSwitch: NSSwitch?
    private var agentCheckboxes: [(agent: AgentRegistrar.Agent, checkbox: NSButton)] = []

    private let agentRegistrar: AgentRegistrar

    private var excludedAppsEntries: [(bundleID: String, name: String)] = []

    public init(app: App, agentRegistrar: AgentRegistrar = AgentRegistrar()) {
        self.agentRegistrar = agentRegistrar
        self.app = app
        super.init()
    }

    public func show(section: Section? = nil) {
        _ = view
        showSection(section ?? activeSection)
        reloadValues()
    }

    // MARK: - Construction

    private func buildView() -> NSView {
        generalView = buildGeneralView()
        recognitionView = buildRecognitionView()
        excludedAppsView = buildExcludedAppsView()
        mcpView = buildMCPView()
        sttModelPopup?.setAccessibilityLabel("Speech Recognition Model")
        sttLanguagePopup?.setAccessibilityLabel("Speech Recognition Language")
        summaryModelPopup?.setAccessibilityLabel("Summary Model")
        summaryLanguagePopup?.setAccessibilityLabel("Summary Language")
        autoCleanPopup?.setAccessibilityLabel("Auto-clean Audio")

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("section"))
        sectionsTable.addTableColumn(column)
        sectionsTable.headerView = nil
        sectionsTable.style = .sourceList
        sectionsTable.rowHeight = 30
        sectionsTable.allowsEmptySelection = false
        sectionsTable.dataSource = self
        sectionsTable.delegate = self

        let sidebar = NSScrollView()
        sidebar.documentView = sectionsTable
        sidebar.drawsBackground = false
        sidebar.hasVerticalScroller = false

        let divider = NSBox()
        divider.boxType = .separator

        let content = NSView()
        for sub in [sidebar, divider, paneContainer] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            sidebar.topAnchor.constraint(equalTo: content.topAnchor, constant: Spacing.small),
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sidebar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: Self.sidebarWidth),

            divider.topAnchor.constraint(equalTo: content.topAnchor),
            divider.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),

            paneContainer.topAnchor.constraint(equalTo: content.topAnchor),
            paneContainer.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            paneContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            paneContainer.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
        return content
    }

    // MARK: - Section Switching

    private func showSection(_ section: Section) {
        activeSection = section
        if sectionsTable.selectedRow != section.rawValue {
            sectionsTable.selectRowIndexes(IndexSet(integer: section.rawValue), byExtendingSelection: false)
        }
        paneContainer.subviews.forEach { $0.removeFromSuperview() }

        let pane: NSView?
        switch section {
        case .general: pane = generalView
        case .recognition: pane = recognitionView
        case .excludedApps:
            pane = excludedAppsView
            reloadExcludedApps()
        case .mcp: pane = mcpView
        case .about: pane = aboutViewController.view
        }
        guard let pane else { return }

        pane.translatesAutoresizingMaskIntoConstraints = false
        paneContainer.addSubview(pane)
        if section == .about {
            let width = pane.widthAnchor.constraint(equalTo: paneContainer.widthAnchor)
            width.priority = .defaultHigh
            NSLayoutConstraint.activate([
                pane.topAnchor.constraint(equalTo: paneContainer.topAnchor),
                pane.bottomAnchor.constraint(equalTo: paneContainer.bottomAnchor),
                pane.centerXAnchor.constraint(equalTo: paneContainer.centerXAnchor),
                pane.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
                width
            ])
        } else {
            NSLayoutConstraint.activate([
                pane.topAnchor.constraint(equalTo: paneContainer.topAnchor),
                pane.centerXAnchor.constraint(equalTo: paneContainer.centerXAnchor),
                pane.widthAnchor.constraint(equalToConstant: Self.formSize.width),
                pane.heightAnchor.constraint(equalToConstant: Self.formSize.height)
            ])
        }
    }

    // MARK: - General Tab

    private func buildGeneralView() -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 460))

        let padding: CGFloat = 20
        var yOffset = view.bounds.height - padding

        yOffset = addSectionHeader("General", to: view, yOffset: yOffset, padding: padding)

        let launchSwitch: NSSwitch
        (launchSwitch, yOffset) = addToggleRow(
            "Launch at Login", target: self, action: #selector(toggleLaunchAtLogin),
            to: view, yOffset: yOffset, padding: padding
        )
        self.launchAtLoginSwitch = launchSwitch

        let updateSwitch: NSSwitch
        (updateSwitch, yOffset) = addToggleRow(
            "Check for Updates Automatically", target: self, action: #selector(toggleAutoUpdate),
            to: view, yOffset: yOffset, padding: padding
        )
        self.autoUpdateSwitch = updateSwitch

        let rowHeight: CGFloat = 26
        let contentWidth = view.bounds.width - padding * 2

        let autoCleanLabel = NSTextField(labelWithString: "Auto-clean Audio")
        autoCleanLabel.font = NSFont.systemFont(ofSize: 13)
        autoCleanLabel.autoresizingMask = []
        autoCleanLabel.sizeToFit()
        autoCleanLabel.frame = NSRect(x: padding, y: yOffset - rowHeight, width: 140, height: rowHeight)
        view.addSubview(autoCleanLabel)

        let autoCleanPopup = NSPopUpButton(frame: NSRect(
            x: contentWidth - 200 + padding, y: yOffset - rowHeight, width: 200, height: rowHeight
        ))
        autoCleanPopup.autoresizingMask = []
        autoCleanPopup.addItem(withTitle: "Never")
        autoCleanPopup.lastItem?.representedObject = 0 as Int
        autoCleanPopup.addItem(withTitle: "Immediately")
        autoCleanPopup.lastItem?.representedObject = -1 as Int
        autoCleanPopup.addItem(withTitle: "After 7 days")
        autoCleanPopup.lastItem?.representedObject = 7 as Int
        autoCleanPopup.addItem(withTitle: "After 30 days")
        autoCleanPopup.lastItem?.representedObject = 30 as Int
        autoCleanPopup.addItem(withTitle: "After 90 days")
        autoCleanPopup.lastItem?.representedObject = 90 as Int
        autoCleanPopup.target = self
        autoCleanPopup.action = #selector(selectAutoClean(_:))
        view.addSubview(autoCleanPopup)
        self.autoCleanPopup = autoCleanPopup
        yOffset -= rowHeight + 16

        let testButton = NSButton(title: "Test System Audio", target: self, action: #selector(testSystemAudio))
        testButton.bezelStyle = .rounded
        testButton.autoresizingMask = []
        testButton.sizeToFit()
        let buttonWidth = testButton.frame.width
        testButton.frame = NSRect(
            x: padding + contentWidth - buttonWidth, y: yOffset - rowHeight - 6,
            width: buttonWidth, height: rowHeight + 4
        )
        view.addSubview(testButton)
        self.systemAudioTestButton = testButton

        let statusLabel = NSTextField(wrappingLabelWithString: "")
        statusLabel.font = NSFont.systemFont(ofSize: 13)
        statusLabel.autoresizingMask = []
        statusLabel.frame = NSRect(x: padding, y: yOffset - 40, width: contentWidth - buttonWidth - 12, height: 40)
        view.addSubview(statusLabel)
        self.systemAudioStatusLabel = statusLabel
        yOffset -= 40 + 16

        let separatorLine = NSBox()
        separatorLine.boxType = .separator
        separatorLine.frame = NSRect(x: padding, y: yOffset - 1, width: contentWidth, height: 1)
        separatorLine.autoresizingMask = [.width]
        view.addSubview(separatorLine)
        yOffset -= 14

        yOffset = addSectionHeader("Debug", to: view, yOffset: yOffset, padding: padding)

        let keepWAV: NSSwitch
        (keepWAV, yOffset) = addToggleRow(
            "Keep WAV Files", target: self, action: #selector(toggleKeepWAV),
            to: view, yOffset: yOffset, padding: padding
        )
        self.keepWAVSwitch = keepWAV

        let debugToggle: NSSwitch
        (debugToggle, _) = addToggleRow(
            "Save Summary Debug Log", target: self, action: #selector(toggleSaveSummaryDebug),
            to: view, yOffset: yOffset, padding: padding
        )
        self.saveSummaryDebugSwitch = debugToggle

        return view
    }

    // MARK: - Recognition Tab

    private func buildRecognitionView() -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 460))

        let padding: CGFloat = 20
        let labelWidth: CGFloat = 110
        let popupX = padding + labelWidth + 8
        let popupWidth: CGFloat = 260
        var yOffset = view.bounds.height - padding
        let rowHeight: CGFloat = 24

        yOffset = addSectionHeader("Speech Recognition", to: view, yOffset: yOffset, padding: padding)

        let sttModelLabel = NSTextField(labelWithString: "Model")
        sttModelLabel.font = NSFont.systemFont(ofSize: 13)
        sttModelLabel.sizeToFit()
        sttModelLabel.frame = NSRect(x: padding, y: yOffset - rowHeight, width: labelWidth, height: rowHeight)
        view.addSubview(sttModelLabel)

        let sttModelPopup = NSPopUpButton(frame: NSRect(x: popupX, y: yOffset - rowHeight, width: popupWidth, height: rowHeight))
        for model in STTModel.allCases {
            sttModelPopup.addItem(withTitle: model.displayName)
            sttModelPopup.lastItem?.representedObject = model.rawValue
        }
        sttModelPopup.target = self
        sttModelPopup.action = #selector(selectSTTModel(_:))
        view.addSubview(sttModelPopup)
        self.sttModelPopup = sttModelPopup
        yOffset -= rowHeight + 10

        let sttLangLabel = NSTextField(labelWithString: "Language")
        sttLangLabel.font = NSFont.systemFont(ofSize: 13)
        sttLangLabel.sizeToFit()
        sttLangLabel.frame = NSRect(x: padding, y: yOffset - rowHeight, width: labelWidth, height: rowHeight)
        view.addSubview(sttLangLabel)

        let sttLangPopup = NSPopUpButton(frame: NSRect(x: popupX, y: yOffset - rowHeight, width: popupWidth, height: rowHeight))
        for lang in Self.languages {
            // lang.code is checked non-nil in the ternary condition
            // swiftlint:disable:next force_unwrapping
            let title = lang.code != nil ? "\(lang.name) (\(lang.code!))" : lang.name
            sttLangPopup.addItem(withTitle: title)
            sttLangPopup.lastItem?.representedObject = lang.code as Any?
        }
        sttLangPopup.target = self
        sttLangPopup.action = #selector(selectSTTLanguage(_:))
        view.addSubview(sttLangPopup)
        self.sttLanguagePopup = sttLangPopup
        yOffset -= rowHeight + 16

        let separatorLine = NSBox()
        separatorLine.boxType = .separator
        separatorLine.frame = NSRect(x: padding, y: yOffset - 1, width: view.bounds.width - padding * 2, height: 1)
        separatorLine.autoresizingMask = [.width]
        view.addSubview(separatorLine)
        yOffset -= 14

        yOffset = addSectionHeader("Summarization", to: view, yOffset: yOffset, padding: padding)

        let cpLabel = NSTextField(labelWithString: "Custom prompt")
        cpLabel.font = NSFont.systemFont(ofSize: 13)
        cpLabel.sizeToFit()
        cpLabel.frame = NSRect(x: padding, y: yOffset - rowHeight, width: labelWidth + 80, height: rowHeight)
        view.addSubview(cpLabel)

        let cpSwitch = NSSwitch(frame: NSRect(x: popupX, y: yOffset - rowHeight, width: 40, height: rowHeight))
        cpSwitch.target = self
        cpSwitch.action = #selector(toggleSummaryCustomPrompt(_:))
        view.addSubview(cpSwitch)
        self.summaryCustomSwitch = cpSwitch
        yOffset -= rowHeight + 8

        let cpFieldHeight: CGFloat = 60
        let cpScrollFrame = NSRect(x: padding, y: yOffset - cpFieldHeight,
                                   width: view.bounds.width - padding * 2, height: cpFieldHeight)
        let cpScroll = NSScrollView(frame: cpScrollFrame)
        cpScroll.autoresizingMask = [.width]
        cpScroll.borderType = .lineBorder
        cpScroll.hasVerticalScroller = true
        let cpText = NSTextView(frame: NSRect(x: 0, y: 0, width: cpScroll.contentSize.width, height: cpFieldHeight))
        cpText.minSize = NSSize(width: 0, height: cpFieldHeight)
        cpText.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        cpText.isVerticallyResizable = true
        cpText.isHorizontallyResizable = false
        cpText.autoresizingMask = [.width]
        cpText.textContainerInset = NSSize(width: 4, height: 6)
        cpText.textContainer?.widthTracksTextView = true
        cpText.font = NSFont.systemFont(ofSize: 12)
        cpText.delegate = self
        cpScroll.documentView = cpText
        view.addSubview(cpScroll)
        self.summaryCustomField = cpText
        yOffset -= cpFieldHeight + 4

        let cpHelp = NSTextField(wrappingLabelWithString:
            "Added to the built-in summary — it extends it, never replaces it. "
            + "E.g. “focus on decisions and deadlines, and note who owns each task”.")
        cpHelp.font = NSFont.systemFont(ofSize: 11)
        cpHelp.textColor = .secondaryLabelColor
        cpHelp.frame = NSRect(x: padding, y: yOffset - 30, width: view.bounds.width - padding * 2, height: 30)
        cpHelp.autoresizingMask = [.width]
        view.addSubview(cpHelp)
        yOffset -= 30 + 12

        let summaryModelLabel = NSTextField(labelWithString: "Model")
        summaryModelLabel.font = NSFont.systemFont(ofSize: 13)
        summaryModelLabel.sizeToFit()
        summaryModelLabel.frame = NSRect(x: padding, y: yOffset - rowHeight, width: labelWidth, height: rowHeight)
        view.addSubview(summaryModelLabel)

        let summaryModelPopup = NSPopUpButton(frame: NSRect(x: popupX, y: yOffset - rowHeight, width: popupWidth, height: rowHeight))
        for model in Config.summaryModelChoices {
            summaryModelPopup.addItem(withTitle: model.name)
            summaryModelPopup.lastItem?.representedObject = model.id
        }
        summaryModelPopup.target = self
        summaryModelPopup.action = #selector(selectSummaryModel(_:))
        view.addSubview(summaryModelPopup)
        self.summaryModelPopup = summaryModelPopup
        yOffset -= rowHeight + 10

        let summaryLangLabel = NSTextField(labelWithString: "Language")
        summaryLangLabel.font = NSFont.systemFont(ofSize: 13)
        summaryLangLabel.sizeToFit()
        summaryLangLabel.frame = NSRect(x: padding, y: yOffset - rowHeight, width: labelWidth, height: rowHeight)
        view.addSubview(summaryLangLabel)

        let summaryLangPopup = NSPopUpButton(frame: NSRect(x: popupX, y: yOffset - rowHeight, width: popupWidth, height: rowHeight))
        for lang in Self.summaryLanguages {
            // lang.code is checked non-nil in the ternary condition
            // swiftlint:disable:next force_unwrapping
            let title = lang.code != nil ? "\(lang.name) (\(lang.code!))" : lang.name
            summaryLangPopup.addItem(withTitle: title)
            summaryLangPopup.lastItem?.representedObject = lang.code as Any?
        }
        summaryLangPopup.target = self
        summaryLangPopup.action = #selector(selectSummaryLanguage(_:))
        view.addSubview(summaryLangPopup)
        self.summaryLanguagePopup = summaryLangPopup

        return view
    }

    // MARK: - Excluded Apps Tab

    private func buildExcludedAppsView() -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 460))

        let padding: CGFloat = 20
        let buttonBarHeight: CGFloat = 26

        let descLabel = NSTextField(wrappingLabelWithString: "Audio from these apps will not trigger recording.")
        descLabel.font = NSFont.systemFont(ofSize: 12)
        descLabel.textColor = .secondaryLabelColor
        descLabel.frame = NSRect(
            x: padding,
            y: view.bounds.height - padding - 20,
            width: view.bounds.width - padding * 2,
            height: 16
        )
        descLabel.autoresizingMask = [.width, .minYMargin]
        view.addSubview(descLabel)

        let sep = NSBox()
        sep.boxType = .separator
        sep.frame = NSRect(x: 0, y: view.bounds.height - padding - 30, width: view.bounds.width, height: 1)
        sep.autoresizingMask = [.width, .minYMargin]
        view.addSubview(sep)

        let tableBottom = padding + buttonBarHeight + 6
        let tableTop = view.bounds.height - padding - 38
        let scrollView = NSScrollView(frame: NSRect(
            x: padding,
            y: tableBottom,
            width: view.bounds.width - padding * 2,
            height: tableTop - tableBottom
        ))
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let tableView = NSTableView(frame: scrollView.contentView.bounds)
        tableView.backgroundColor = .clear
        tableView.headerView = nil
        tableView.rowHeight = 28
        tableView.dataSource = self
        tableView.delegate = self
        tableView.allowsMultipleSelection = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("app"))
        column.title = "Application"
        column.isEditable = false
        tableView.addTableColumn(column)

        scrollView.documentView = tableView
        view.addSubview(scrollView)
        self.excludedAppsTable = tableView
        self.excludedAppsScrollView = scrollView

        let addButton = NSButton(frame: NSRect(x: padding, y: padding, width: 28, height: buttonBarHeight))
        addButton.title = "+"
        addButton.bezelStyle = .roundRect
        addButton.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        addButton.target = self
        addButton.action = #selector(addExcludedApp)
        view.addSubview(addButton)

        let removeButton = NSButton(frame: NSRect(x: padding + 32, y: padding, width: 28, height: buttonBarHeight))
        removeButton.title = "−"
        removeButton.bezelStyle = .roundRect
        removeButton.font = NSFont.systemFont(ofSize: 16, weight: .light)
        removeButton.target = self
        removeButton.action = #selector(removeExcludedApp)
        removeButton.isEnabled = false
        view.addSubview(removeButton)
        self.removeExcludedButton = removeButton

        return view
    }

    // MARK: - MCP Tab

    private func buildMCPView() -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 460))

        let padding: CGFloat = 20
        let contentWidth = view.bounds.width - padding * 2
        var yOffset = view.bounds.height - padding

        yOffset = addSectionHeader("MCP Server", to: view, yOffset: yOffset, padding: padding)

        let serverSwitch: NSSwitch
        (serverSwitch, yOffset) = addToggleRow(
            "Enable MCP Server", target: self, action: #selector(toggleMCPServer(_:)),
            to: view, yOffset: yOffset, padding: padding
        )
        self.mcpServerSwitch = serverSwitch

        let serverHelp = NSTextField(wrappingLabelWithString:
            "AI agents connect through this Mac's local MCP endpoint to read transcripts "
            + "and summaries. When off, nothing is served.")
        serverHelp.font = NSFont.systemFont(ofSize: 11)
        serverHelp.textColor = .secondaryLabelColor
        serverHelp.frame = NSRect(x: padding, y: yOffset - 28, width: contentWidth, height: 28)
        serverHelp.autoresizingMask = [.width]
        view.addSubview(serverHelp)
        yOffset -= 28 + 12

        let agentsSeparator = NSBox()
        agentsSeparator.boxType = .separator
        agentsSeparator.frame = NSRect(x: padding, y: yOffset - 1, width: contentWidth, height: 1)
        agentsSeparator.autoresizingMask = [.width]
        view.addSubview(agentsSeparator)
        yOffset -= 14

        yOffset = addSectionHeader("AI Agents", to: view, yOffset: yOffset, padding: padding)

        agentCheckboxes = []
        for agent in AgentRegistrar.Agent.allCases {
            let checkbox = NSButton(checkboxWithTitle: agent.rawValue, target: self, action: #selector(toggleAgent(_:)))
            checkbox.font = NSFont.systemFont(ofSize: 13)
            checkbox.frame = NSRect(x: padding, y: yOffset - 22, width: contentWidth, height: 22)
            view.addSubview(checkbox)
            agentCheckboxes.append((agent, checkbox))
            yOffset -= 22 + 4
        }

        let agentsHelp = NSTextField(wrappingLabelWithString:
            "Checked agents get this Mac's MCP endpoint written into their config; "
            + "enabling one turns the MCP server on.")
        agentsHelp.font = NSFont.systemFont(ofSize: 11)
        agentsHelp.textColor = .secondaryLabelColor
        agentsHelp.frame = NSRect(x: padding, y: yOffset - 28, width: contentWidth, height: 28)
        agentsHelp.autoresizingMask = [.width]
        view.addSubview(agentsHelp)
        yOffset -= 28 + 12

        let setupSeparator = NSBox()
        setupSeparator.boxType = .separator
        setupSeparator.frame = NSRect(x: padding, y: yOffset - 1, width: contentWidth, height: 1)
        setupSeparator.autoresizingMask = [.width]
        view.addSubview(setupSeparator)
        yOffset -= 14

        yOffset = addSectionHeader("Manual Setup", to: view, yOffset: yOffset, padding: padding)

        let rowHeight: CGFloat = 24
        let copyWidth: CGFloat = 60
        for (index, entry) in MCPServer.setupSnippets(token: "").enumerated() {
            let label = NSTextField(labelWithString: entry.label)
            label.font = NSFont.systemFont(ofSize: 13)
            label.lineBreakMode = .byTruncatingTail
            label.frame = NSRect(x: padding, y: yOffset - rowHeight,
                                 width: contentWidth - copyWidth - 8, height: rowHeight)
            view.addSubview(label)

            let copyButton = NSButton(title: "Copy", target: self, action: #selector(copyMCPSnippet(_:)))
            copyButton.bezelStyle = .roundRect
            copyButton.font = NSFont.systemFont(ofSize: 12)
            copyButton.frame = NSRect(x: padding + contentWidth - copyWidth, y: yOffset - rowHeight,
                                      width: copyWidth, height: rowHeight)
            copyButton.tag = index
            view.addSubview(copyButton)
            yOffset -= rowHeight + 6
        }

        let setupHelp = NSTextField(wrappingLabelWithString: "For agents not listed above.")
        setupHelp.font = NSFont.systemFont(ofSize: 11)
        setupHelp.textColor = .secondaryLabelColor
        setupHelp.frame = NSRect(x: padding, y: yOffset - 16, width: contentWidth, height: 16)
        setupHelp.autoresizingMask = [.width]
        view.addSubview(setupHelp)

        return view
    }

    // MARK: - Helpers

    @discardableResult
    private func addSectionHeader(_ title: String, to view: NSView, yOffset: CGFloat, padding: CGFloat) -> CGFloat {
        let label = NSTextField(labelWithString: title.uppercased())
        label.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.sizeToFit()
        label.frame = NSRect(
            x: padding,
            y: yOffset - 18,
            width: view.bounds.width - padding * 2,
            height: 18
        )
        label.autoresizingMask = [.width]
        view.addSubview(label)
        return yOffset - 18 - 8
    }

    private func addToggleRow( // swiftlint:disable:this function_parameter_count — layout helper, all params needed
        _ title: String, target: AnyObject, action: Selector,
        to view: NSView, yOffset: CGFloat, padding: CGFloat
    ) -> (NSSwitch, CGFloat) {
        let rowHeight: CGFloat = 26
        let contentWidth = view.bounds.width - padding * 2

        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 13)
        label.autoresizingMask = []
        label.sizeToFit()

        let toggle = NSSwitch()
        toggle.target = target
        toggle.action = action
        toggle.controlSize = .regular
        toggle.setAccessibilityLabel(title)
        toggle.autoresizingMask = []
        toggle.sizeToFit()

        let toggleWidth = toggle.fittingSize.width
        let toggleHeight = toggle.fittingSize.height
        let labelY = yOffset - rowHeight + (rowHeight - label.frame.height) / 2
        let toggleY = yOffset - rowHeight + (rowHeight - toggleHeight) / 2

        label.frame = NSRect(x: padding, y: labelY, width: contentWidth - toggleWidth - 8, height: label.frame.height)
        toggle.frame = NSRect(x: padding + contentWidth - toggleWidth, y: toggleY, width: toggleWidth, height: toggleHeight)

        let click = NSClickGestureRecognizer(target: toggle, action: #selector(NSSwitch.performClick(_:)))
        label.addGestureRecognizer(click)

        view.addSubview(label)
        view.addSubview(toggle)

        return (toggle, yOffset - rowHeight - 8)
    }

    // MARK: - Value Loading

    private func selectPopupItem(_ popup: NSPopUpButton?, matching value: String?) {
        guard let popup else { return }
        for i in 0..<popup.numberOfItems {
            let itemValue = popup.item(at: i)?.representedObject as? String
            if itemValue == value {
                popup.selectItem(at: i)
                return
            }
        }
    }

    private func reloadValues() {
        guard let app else { return }
        let config = app.config

        launchAtLoginSwitch?.state = SMAppService.mainApp.status == .enabled ? .on : .off
        autoUpdateSwitch?.state = (app.autoUpdater?.automaticallyChecksForUpdates ?? true) ? .on : .off
        if let popup = autoCleanPopup {
            for i in 0..<popup.numberOfItems {
                if let days = popup.item(at: i)?.representedObject as? Int, days == config.autoCleanAudioDays {
                    popup.selectItem(at: i)
                    break
                }
            }
        }
        refreshSystemAudioTest()
        keepWAVSwitch?.state = config.keepWAVFiles ? .on : .off
        saveSummaryDebugSwitch?.state = config.saveSummaryDebug ? .on : .off

        mcpServerSwitch?.state = config.mcpServerEnabled ? .on : .off
        for (agent, checkbox) in agentCheckboxes {
            let installed = agentRegistrar.isInstalled(agent)
            checkbox.isEnabled = installed
            checkbox.title = installed ? agent.rawValue : agent.rawValue + " (not installed)"
            checkbox.state = agentRegistrar.isRegistered(agent) ? .on : .off
        }

        selectPopupItem(sttModelPopup, matching: config.sttModel.rawValue)
        selectPopupItem(sttLanguagePopup, matching: config.sttLanguage)
        let isCustom = config.summaryPrompt == .custom
        summaryCustomSwitch?.state = isCustom ? .on : .off
        summaryCustomField?.string = config.summaryCustomPrompt ?? ""
        summaryCustomField?.isEditable = isCustom
        summaryCustomField?.textColor = isCustom ? .labelColor : .disabledControlTextColor
        selectPopupItem(summaryModelPopup, matching: config.summaryModel)
        selectPopupItem(summaryLanguagePopup, matching: config.summaryLanguage)
    }

    private func reloadExcludedApps() {
        guard let app else { return }
        excludedAppsEntries = app.blacklist.allEntries()
        excludedAppsTable?.reloadData()
        updateRemoveButton()
    }

    private func updateRemoveButton() {
        let row = excludedAppsTable?.selectedRow ?? -1
        removeExcludedButton?.isEnabled = row >= 0 && row < excludedAppsEntries.count
    }

    // MARK: - Static Data

    private static let languages: [SupportedLanguages.Entry] = SupportedLanguages.all

    private static let summaryLanguages: [SupportedLanguages.Entry] = SupportedLanguages.all

    // MARK: - Actions — General

    @objc private func toggleLaunchAtLogin() {
        if SMAppService.mainApp.status == .enabled {
            try? SMAppService.mainApp.unregister()
            launchAtLoginSwitch?.state = .off
        } else {
            try? SMAppService.mainApp.register()
            launchAtLoginSwitch?.state = .on
        }
    }

    @objc private func toggleAutoUpdate() {
        let enabled = autoUpdateSwitch?.state == .on
        app?.autoUpdater?.automaticallyChecksForUpdates = enabled
    }

    @objc private func selectAutoClean(_ sender: NSPopUpButton) {
        guard let days = sender.selectedItem?.representedObject as? Int else { return }
        app?.setAutoCleanAudioDays(days)
    }

    @objc private func toggleKeepWAV() {
        let current = keepWAVSwitch?.state == .on
        app?.setKeepWAVFiles(current)
    }

    @objc private func toggleSaveSummaryDebug() {
        let current = saveSummaryDebugSwitch?.state == .on
        app?.setSaveSummaryDebug(current)
    }

    // MARK: - Actions — System audio test

    private func refreshSystemAudioTest() {
        let record = ConfigStore.loadSystemAudioTest()
        systemAudioStatusLabel?.stringValue = SystemAudioTest.statusText(record)
        systemAudioStatusLabel?.textColor = SystemAudioTest.shouldSuggest(record) ? .systemOrange : .labelColor
        let canRun = (app?.canTestSystemAudio ?? false) && !systemAudioTestInFlight
        systemAudioTestButton?.isEnabled = canRun
        systemAudioTestButton?.toolTip = canRun ? nil : "Not available during a call or recording"
    }

    /// Returns at once; the test runs off the main thread and updates the label when done.
    @objc private func testSystemAudio() {
        guard let app else { return }
        systemAudioTestInFlight = true
        systemAudioTestButton?.isEnabled = false
        systemAudioStatusLabel?.stringValue = "System audio: testing… (a short tone plays)"
        systemAudioStatusLabel?.textColor = .labelColor
        app.testSystemAudio { [weak self] record in
            DispatchQueue.main.async {
                guard let self else { return }
                self.systemAudioTestInFlight = false
                self.refreshSystemAudioTest()
                if record == nil {
                    self.systemAudioStatusLabel?.stringValue = "System audio: not tested, a call or recording is active"
                }
            }
        }
    }

    // MARK: - Actions — MCP

    @objc private func toggleMCPServer(_ sender: NSSwitch) {
        let enable = sender.state == .on
        if enable, !StatusBarController.confirmMCPPrivacyNotice() {
            sender.state = .off
            return
        }
        app?.setMCPServerEnabled(enable)
    }

    @objc private func copyMCPSnippet(_ sender: NSButton) {
        let snippets = MCPServer.setupSnippets
        guard sender.tag >= 0, sender.tag < snippets.count else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(snippets[sender.tag].snippet, forType: .string)
    }

    @objc private func toggleAgent(_ sender: NSButton) {
        guard let agent = agentCheckboxes.first(where: { $0.checkbox === sender })?.agent else { return }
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

    // MARK: - Actions — Recognition

    @objc private func selectSTTModel(_ sender: NSPopUpButton) {
        guard let rawValue = sender.selectedItem?.representedObject as? String,
              let model = STTModel(rawValue: rawValue) else { return }
        app?.setSTTModel(model)
    }

    @objc private func selectSTTLanguage(_ sender: NSPopUpButton) {
        let code = sender.selectedItem?.representedObject as? String
        app?.setSTTLanguage(code)
    }

    @objc private func toggleSummaryCustomPrompt(_ sender: NSSwitch) {
        let on = sender.state == .on
        app?.setSummaryPrompt(on ? .custom : .meetingSummary)
        summaryCustomField?.isEditable = on
        summaryCustomField?.textColor = on ? .labelColor : .disabledControlTextColor
    }

    @objc private func selectSummaryModel(_ sender: NSPopUpButton) {
        guard let modelID = sender.selectedItem?.representedObject as? String else { return }
        app?.setSummaryModel(modelID)
    }

    @objc private func selectSummaryLanguage(_ sender: NSPopUpButton) {
        let code = sender.selectedItem?.representedObject as? String
        app?.setSummaryLanguage(code)
    }

    // MARK: - Actions — Excluded Apps

    @objc private func addExcludedApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Exclude"
        panel.message = "Choose an app to exclude from recording"

        guard let win = view.window else { return }
        panel.beginSheetModal(for: win) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }

            let bundleID: String
            if let bundle = Bundle(url: url) {
                bundleID = bundle.bundleIdentifier ?? url.deletingPathExtension().lastPathComponent
            } else {
                bundleID = url.deletingPathExtension().lastPathComponent
            }
            let name = url.deletingPathExtension().lastPathComponent
            self?.app?.addToBlacklist(bundleID: bundleID, name: name)

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                self?.reloadExcludedApps()
            }
        }
    }

    @objc private func removeExcludedApp() {
        guard let table = excludedAppsTable else { return }
        let row = table.selectedRow
        guard row >= 0, row < excludedAppsEntries.count else { return }
        let bundleID = excludedAppsEntries[row].bundleID
        app?.removeFromBlacklist(bundleID: bundleID)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.reloadExcludedApps()
        }
    }
}

// MARK: - NSTableViewDataSource / NSTableViewDelegate

extension SettingsViewController: NSTableViewDataSource, NSTableViewDelegate {
    public func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === sectionsTable ? Section.allCases.count : excludedAppsEntries.count
    }

    public func tableView(_ tableView: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        guard tableView === sectionsTable else {
            let entry = excludedAppsEntries[row]
            let cell = NSTextField(labelWithString: entry.name)
            cell.font = NSFont.systemFont(ofSize: 13)
            cell.textColor = .labelColor
            return cell
        }
        guard let section = Section(rawValue: row) else { return nil }
        let cell = NSTableCellView()
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: section.symbol, accessibilityDescription: nil)
        let label = NSTextField(labelWithString: section.title)
        label.font = Typography.control
        cell.imageView = icon
        cell.textField = label
        for sub in [icon, label] as [NSView] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(sub)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: Spacing.xsmall),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Spacing.small),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    public func tableViewSelectionDidChange(_ notification: Notification) {
        guard notification.object as? NSTableView === sectionsTable else {
            updateRemoveButton()
            return
        }
        guard let section = Section(rawValue: sectionsTable.selectedRow), section != activeSection else { return }
        showSection(section)
        reloadValues()
    }
}

extension SettingsViewController: NSTextViewDelegate {
    public func textDidChange(_ notification: Notification) {
        guard let textView = notification.object as? NSTextView, textView === summaryCustomField else { return }
        app?.setSummaryCustomPrompt(textView.string)
    }
}
