import AppKit
import AVFoundation
import FluidAudio

// MARK: - RecordingManagerWindow

public final class RecordingManagerWindow: NSObject, NSWindowDelegate, NSMenuDelegate {
    public enum Tab: Int, CaseIterable {
        case recordings, imported, people

        var showsMediaDetail: Bool { self == .recordings || self == .imported }

        var title: String {
            switch self {
            case .recordings: return "Recordings"
            case .imported: return "Imported"
            case .people: return "People"
            }
        }

        var symbol: String {
            switch self {
            case .recordings: return "waveform"
            case .imported: return "tray.and.arrow.down"
            case .people: return "person.2"
            }
        }
    }

    private(set) var currentTab = Tab.recordings
    private var renderedTab: Tab?
    private var searchByTab: [Tab: String] = [:]
    private var selectionByTab: [Tab: String] = [:]
    private var scanGeneration = UUID()
    private var filterGeneration = UUID()
    private var recordingIDToOpen: String?
    private var mediaPathToOpen: String?
    private var mediaBytes: (recordings: Int64, files: Int64) = (0, 0)
    var isReloadingMediaList = false
    var callStatus: StatusItemController?
    var settings: SettingsViewController?
    var settingsWindow: NSWindow?
    var capturesSheets = false
    var isTitleModelAvailable = { RecordingTitle.isAppleModelAvailable }
    var personInitials: [UUID: String] = [:]
    var personIndex: PersonIndex?
    var personIndexGeneration = UUID()
    var capturedSheet: NSWindow?
    private var aboutWindow: NSWindow?
    private var aboutController: AboutViewController?
    var librarySplit: NSSplitViewController?
    let navigationControl = NSSegmentedControl(labels: Tab.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    let countLabel = NSTextField(labelWithString: "")
    private var detailFrameObserver: NSObjectProtocol?
    var detailToolbarItems: [NSToolbarItem] = []

    // MARK: - Properties

    weak var app: App?
    var window: NSWindow?
    var keyMonitor: Any?

    // swiftlint:disable implicitly_unwrapped_optional
    // Outlet-style: assigned once in buildSplitViewController() before any other method reads them.
    var tableView: NSTableView!
    var searchField: NSSearchField!

    var headerLabel: NSTextField!
    let headerLockButton = CircleButton(side: 46, style: .neutral, symbolPointSize: 18, weight: .medium)
    var headerRoundButtons: [NSButton] = []
    var titleButtonsAtEdge: NSLayoutConstraint!
    var durationLabel: NSTextField!

    var titleSaveWorkItem: DispatchWorkItem?
    var titleApplyButton: NSButton!
    var titleResetButton: NSButton!
    var titleRegenerateButton: NSButton!
    var processSkipButton: NSButton!
    var processButtonUnSkips = false
    var headerClickGesture: NSClickGestureRecognizer!
    var isEditingTitle = false
    var preTitleEditValue: String = ""
    var segmentedControl: NSSegmentedControl!
    var contentScrollView: NSScrollView!
    var contentTextView: DetailTextView!
    var isImportingMedia = false

    var audioPlayerView: AudioPlayerView!
    var transcriptFollower: TranscriptFollower?
    lazy var settingsButton: NSButton = {
        let symbol = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 16, weight: .regular))
        let button = NSButton(image: symbol ?? NSImage(), target: self, action: #selector(openSettingsFromToolbar))
        button.isBordered = false
        button.toolTip = "Settings (\u{2318},)"
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 30),
            button.heightAnchor.constraint(equalToConstant: 30)
        ])
        return button
    }()

    // swiftlint:enable implicitly_unwrapped_optional

    var recordingHeaderView: NSView?
    var speakerSidebarView: NSView?
    var speakerSidebarScrollView: NSScrollView?
    var speakerSidebarStack: NSStackView?
    var speakerSidebarModel: SpeakerSidebar?
    var speakerSidebarPath: String?
    var speakerLoadGeneration = UUID()
    var pendingSpeakerJump: String?
    var contentAnchors: [String: NSRange] = [:]
    var shownContentKey: String?
    var inspectorItem: NSSplitViewItem?
    var inspectorTabs: NSSegmentedControl?
    var infoPaneView: NSView?
    var infoStack: NSStackView?
    var importDockView: NSView?
    var listAboveDock: NSLayoutConstraint?
    var listAboveBottom: NSLayoutConstraint?
    var speakerRowViews: [String: NSView] = [:]
    let undoBanner = UndoBanner()
    let changeUndoManager = UndoManager()
    let changeQueue = DispatchQueue(label: "com.pantafive.stenografista.changes", qos: .userInitiated)
    var speakerOtherLabels: [String] = []
    var silentSpeakersExpanded = false
    var personChooserPopover: NSPopover?

    var recordingsScrollView: NSScrollView?

    // swiftlint:disable implicitly_unwrapped_optional
    // Outlet-style: assigned once in buildRightPanel() before any other method reads them.
    var recordingDetailContainer: NSView!
    var personsContainer: NSView!
    // swiftlint:enable implicitly_unwrapped_optional
    var personsScrollView: NSScrollView?
    var personsTableView: NSTableView?
    var personDetailView: PersonDetailView?
    var personScanGeneration = UUID()
    var personEntries: [SpeakerEntry] = []
    var personRows: [PersonRow] = []
    var unnamedExpanded = false

    enum PersonRow {
        case section(String)
        case host(SpeakerEntry)
        case named(SpeakerEntry)
        case unnamedHeader(count: Int)
        case unnamed(SpeakerEntry)
    }

    var rerunModelPopup: NSPopUpButton?
    var rerunLanguagePopup: NSPopUpButton?

    var allItems: [RecordingItem] = []
    var filteredItems: [RecordingItem] = []
    var cachedSections: [(header: String, items: [RecordingItem])] = []
    var cachedRows: [RowContent] = []
    var importingFileName: String?
    var selectedItem: RecordingItem?

    private var pendingDurationUpdates: [(mergedPath: String, duration: TimeInterval)] = []
    private var knownDurations: [String: TimeInterval] = [:]
    private var durationsLoading: Set<String> = []
    private var durationFlushTimer: Timer?

    private var pipelineObserver: NSObjectProtocol?
    private var pipelineStatusObserver: NSObjectProtocol?
    private var speakerRegistryObserver: NSObjectProtocol?
    private var pendingStatusRefresh: DispatchWorkItem?
    private var pendingRowRefresh: DispatchWorkItem?
    var lastPipelineProcessingThis: Bool = false

    private var lastPipelineQueuedThis: Bool = false
    private var lastPendingMessage: String?

    var cachedConfig: Config

    // MARK: - Init

    public init(app: App) {
        self.app = app
        self.cachedConfig = app.config
        super.init()
    }

    // MARK: - Show

    public func show(tab: Tab? = nil) {
        if let existing = window {
            if let tab { select(tab) }
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            if let app {
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let freshConfig = app.config
                    DispatchQueue.main.async { [weak self] in
                        self?.cachedConfig = freshConfig
                        self?.refreshListPreservingSelection()
                    }
                }
            }
            return
        }

        buildWindow(tab: tab, present: true)
    }

    func buildWindow(tab: Tab?, present: Bool) {
        let win = HideOnCloseWindow(
            contentRect: NSRect(origin: .zero, size: Metrics.windowDefault),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "Stenografista"
        currentTab = tab ?? .recordings
        win.isReleasedWhenClosed = false
        win.delegate = self

        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.backgroundColor = Palette.window
        win.contentViewController = buildSplitViewController()
        win.setContentSize(Metrics.windowDefault)
        win.minSize = Metrics.windowMin
        win.center()

        callStatus?.titleForPath = { [weak self] path in
            guard let item = self?.allItems.first(where: { $0.mergedPath == path }) else { return nil }
            return item.name
        }

        let toolbar = NSToolbar(identifier: "LibraryToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        win.toolbar = toolbar
        win.toolbarStyle = .unified

        self.window = win
        win.contentView?.layoutSubtreeIfNeeded()
        librarySplit?.splitView.setPosition(Metrics.listWidth, ofDividerAt: 0)
        navigationControl.selectedSegment = currentTab.rawValue
        topLevelModeChanged()
        updateStatusLayout()
        reloadPersons()
        if present {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }

        installDeleteShortcut()

        pipelineObserver = NotificationCenter.default.addObserver(
            forName: App.pipelineDidCompleteWorkNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self, let app = self.app else { return }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let freshConfig = app.config
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.cachedConfig = freshConfig
                    self.refreshListPreservingSelection()
                    if let item = self.selectedItem {
                        RecordingContentCache.invalidate(for: item.mergedPath)
                        self.updateResummarizeButton(for: item)
                        self.updateRebuildButton(for: item)
                        self.loadContentForSelectedTab()
                    }
                    self.refreshSpeakerBar()
                }
            }
        }

        pipelineStatusObserver = NotificationCenter.default.addObserver(
            forName: App.pipelineDidChangeStatusNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.isVisible == true else { return }
                self.scheduleVisibleRowRefresh()
                guard let item = self.selectedItem else { return }
                let status = self.app?.pipeline?.cachedStatus
                let processingThis = status?.currentMergedPath == item.mergedPath
                let queuedThis = status?.queuedResummarizePaths.contains(item.mergedPath) ?? false
                let message = self.pendingMessage(for: item, tab: self.detailTab, status: status)
                guard processingThis != self.lastPipelineProcessingThis
                    || queuedThis != self.lastPipelineQueuedThis
                    || message != self.lastPendingMessage else { return }
                self.lastPipelineProcessingThis = processingThis
                self.lastPipelineQueuedThis = queuedThis
                self.lastPendingMessage = message
                guard self.pendingStatusRefresh == nil else { return }
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pendingStatusRefresh = nil
                    guard let item = self.selectedItem else { return }
                    RecordingContentCache.invalidate(for: item.mergedPath)
                    self.loadContentForSelectedTab()
                    self.updateProcessButton()
                }
                self.pendingStatusRefresh = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
            }
        }

        speakerRegistryObserver = NotificationCenter.default.addObserver(
            forName: SpeakerRegistry.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshSpeakerBar()
            self?.reloadPersons()
            RecordingContentCache.invalidate()
            self?.loadContentForSelectedTab()
            self?.refreshList()
        }

        refreshList()
    }

    private func installDeleteShortcut() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, self.currentTab.showsMediaDetail else { return event }
            if event.window?.firstResponder is NSText { return event }
            if event.modifierFlags.contains(.command), event.keyCode == 51 {
                if self.selectedItem != nil { self.deleteRecording() }
                return nil
            }
            return event
        }
    }

    public func pausePlayback() {
        audioPlayerView?.pause()
    }

    // MARK: - NSWindowDelegate

    public func windowWillClose(_: Notification) {
        audioPlayerView?.stop()
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    // MARK: - Context Menu

    private func buildRecordingsContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self

        let rename = NSMenuItem(title: "Rename\u{2026}", action: #selector(contextRename), keyEquivalent: "\r")
        rename.keyEquivalentModifierMask = []
        menu.addItem(rename)
        menu.addItem(NSMenuItem(title: "Show Info", action: #selector(contextShowInfo), keyEquivalent: ""))
        menu.addItem(revealFileMenuItem())

        menu.addItem(.separator())

        menu.addItem(NSMenuItem(title: "Summarize Again\u{2026}", action: #selector(contextResummarize), keyEquivalent: ""))

        let cancelProcessing = NSMenuItem(title: "Cancel", action: #selector(contextCancelProcessing), keyEquivalent: "")
        cancelProcessing.isHidden = true
        menu.addItem(cancelProcessing)

        menu.addItem(NSMenuItem(title: "Transcribe Again\u{2026}", action: #selector(contextRetranscribe), keyEquivalent: ""))

        let debugItem = NSMenuItem(title: "Debug", action: nil, keyEquivalent: "")
        let debugMenu = NSMenu()
        debugMenu.addItem(NSMenuItem(title: "Copy Path", action: #selector(contextCopyPath), keyEquivalent: ""))
        debugMenu.addItem(NSMenuItem(title: "Show in Finder", action: #selector(contextShowInFinder), keyEquivalent: ""))
        debugItem.submenu = debugMenu
        menu.addItem(debugItem)

        menu.addItem(.separator())

        menu.addItem(NSMenuItem(title: "Lock Recording", action: #selector(lockRecording), keyEquivalent: ""))
        let deleteAudio = NSMenuItem(title: "Delete Audio\u{2026}", action: #selector(contextDeleteAudio), keyEquivalent: "")
        menu.addItem(deleteAudio)

        menu.addItem(.separator())

        let deleteRec = NSMenuItem(title: "Delete Recording\u{2026}", action: #selector(contextDeleteRecording), keyEquivalent: "\u{8}")
        deleteRec.keyEquivalentModifierMask = .command
        menu.addItem(deleteRec)

        return menu
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === personsTableView?.menu {
            fillPersonActionsMenu(menu)
            return
        }
        if let reveal = menu.items.first(where: { $0.action == #selector(revealFile(_:)) }) {
            let item = menu === durationLabel?.menu ? selectedItem : contextMenuItem()
            let source = item?.importedPath.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
            let path = source ?? item.flatMap { $0.hasAudio ? $0.mergedPath : nil }
            reveal.title = source != nil ? "Show Original in Finder" : "Show Audio Copy in Finder"
            reveal.representedObject = path
            reveal.isHidden = item?.isImported != true || path == nil
        }
        guard menu == tableView?.menu else { return }
        let hasItem = tableView.clickedRow >= 0
        for item in menu.items where !item.isSeparatorItem {
            item.isEnabled = hasItem
            if let sub = item.submenu {
                for subItem in sub.items { subItem.isEnabled = hasItem }
            }
        }
        menu.items.first { $0.action == #selector(contextResummarize) }?.isEnabled = hasItem && app?.config.summaryEnabled != false
        if let cancelItem = menu.items.first(where: { $0.action == #selector(contextCancelProcessing) }) {
            let cancellable: Bool
            if let item = contextMenuItem() {
                switch pipelineState(for: item) {
                case .queuedTranscription, .transcribing, .queuedSummary, .summarizing, .waitingForMemory:
                    cancellable = true
                default: cancellable = false
                }
            } else {
                cancellable = false
            }
            cancelItem.isHidden = !cancellable
        }
        menu.items.first { $0.action == #selector(contextDeleteRecording) }?.isEnabled =
            contextMenuItem().map(canDelete) ?? false
        let lockActions = [#selector(lockRecording), #selector(unlockRecording)]
        if let lockItem = menu.items.first(where: { $0.action.map(lockActions.contains) ?? false }), let item = contextMenuItem() {
            (lockItem.title, lockItem.action) = Self.lockAction(for: item)
            lockItem.isEnabled = canDelete(item)
        }
        if let retranscribeItem = menu.items.first(where: { $0.action == #selector(contextRetranscribe) }) {
            retranscribeItem.isEnabled = hasItem && (contextMenuItem()?.hasAudio ?? false)
        }
    }

    private func revealFileMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Show Original in Finder", action: #selector(revealFile(_:)), keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func revealFile(_ sender: NSMenuItem) {
        guard let path = sender.representedObject as? String else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func contextMenuItem() -> RecordingItem? {
        item(atRow: tableView.clickedRow)
    }

    @objc private func contextRename(_ _: Any?) {
        guard contextMenuItem() != nil else { return }
        let row = tableView.clickedRow
        if row >= 0 {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            enterTitleEditMode()
        }
    }

    @objc private func contextShowInfo(_ _: Any?) {
        guard let item = contextMenuItem() else { return }
        tableView.selectRowIndexes(IndexSet(integer: tableView.clickedRow), byExtendingSelection: false)
        updateSelection(itemIndex: filteredItems.firstIndex(where: { $0.mergedPath == item.mergedPath }) ?? 0)
        showInfo(nil)
    }

    @objc private func contextResummarize(_ _: Any?) {
        guard let item = contextMenuItem() else { return }
        tableView.selectRowIndexes(IndexSet(integer: tableView.clickedRow), byExtendingSelection: false)
        updateSelection(itemIndex: filteredItems.firstIndex(where: { $0.mergedPath == item.mergedPath }) ?? 0)
        resummarize()
    }

    @objc private func contextCancelProcessing(_ _: Any?) {
        guard let item = contextMenuItem(), let app else { return }
        let mergedPath = item.mergedPath
        app.cancelProcessing(mergedPath: mergedPath)
        tableView.selectRowIndexes(IndexSet(integer: tableView.clickedRow), byExtendingSelection: false)
        updateSelection(itemIndex: filteredItems.firstIndex(where: { $0.mergedPath == mergedPath }) ?? 0)
        RecordingContentCache.invalidate(for: mergedPath)
        loadContentForSelectedTab()
        reloadVisibleRecordingRows()
    }

    @objc private func contextRetranscribe(_ _: Any?) {
        guard let item = contextMenuItem() else { return }
        tableView.selectRowIndexes(IndexSet(integer: tableView.clickedRow), byExtendingSelection: false)
        updateSelection(itemIndex: filteredItems.firstIndex(where: { $0.mergedPath == item.mergedPath }) ?? 0)
        retranscribe()
    }

    @objc private func contextCopyPath(_ _: Any?) {
        guard let item = contextMenuItem() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.mergedPath, forType: .string)
    }

    @objc private func contextShowInFinder(_ _: Any?) {
        guard let item = contextMenuItem() else { return }
        NSWorkspace.shared.selectFile(item.mergedPath, inFileViewerRootedAtPath: "")
    }

    @objc private func contextDeleteAudio(_ _: Any?) {
        guard let item = contextMenuItem() else { return }
        tableView.selectRowIndexes(IndexSet(integer: tableView.clickedRow), byExtendingSelection: false)
        updateSelection(itemIndex: filteredItems.firstIndex(where: { $0.mergedPath == item.mergedPath }) ?? 0)
        deleteAudioOnly()
    }

    @objc private func contextDeleteRecording(_ _: Any?) {
        guard let item = contextMenuItem() else { return }
        tableView.selectRowIndexes(IndexSet(integer: tableView.clickedRow), byExtendingSelection: false)
        updateSelection(itemIndex: filteredItems.firstIndex(where: { $0.mergedPath == item.mergedPath }) ?? 0)
        deleteRecording()
    }

    // MARK: - NSToolbarDelegate

    private static let navigationID = NSToolbarItem.Identifier("Navigation")
    private static let statusID = NSToolbarItem.Identifier("Status")
    private static let listSeparatorID = NSToolbarItem.Identifier("ListSeparator")
    private static let settingsID = NSToolbarItem.Identifier("Settings")
    private static let detailTabsID = NSToolbarItem.Identifier("DetailTabs")

    // MARK: - Build UI

    private func buildSplitViewController() -> NSSplitViewController {
        let split = LibrarySplitViewController()
        let splitView = LibrarySplitView()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        split.splitView = splitView
        navigationControl.target = self
        navigationControl.action = #selector(navigationChanged(_:))
        navigationControl.setAccessibilityLabel("Library")

        let listVC = NSViewController()
        listVC.view = buildLeftPanel()
        let listItem = NSSplitViewItem(viewController: listVC)
        listItem.minimumThickness = Metrics.listMinWidth
        listItem.maximumThickness = 720
        listItem.holdingPriority = NSLayoutConstraint.Priority(260)

        let detailVC = NSViewController()
        detailVC.view = buildRightPanel()
        detailVC.view.postsFrameChangedNotifications = true
        detailFrameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: detailVC.view, queue: .main
        ) { [weak self] _ in self?.updateStatusLayout() }
        let detailItem = NSSplitViewItem(viewController: detailVC)
        detailItem.minimumThickness = 380
        let detailWidth = detailVC.view.widthAnchor.constraint(greaterThanOrEqualToConstant: 600)
        detailWidth.priority = NSLayoutConstraint.Priority(490)
        detailWidth.isActive = true
        split.widthUntilDragged = detailWidth

        let inspectorVC = NSViewController()
        inspectorVC.view = buildInspectorPanel()
        let inspector = NSSplitViewItem(inspectorWithViewController: inspectorVC)
        inspector.minimumThickness = Metrics.inspectorWidth
        inspector.maximumThickness = 340
        inspector.canCollapse = true
        inspector.isCollapsed = true
        inspectorItem = inspector

        split.splitViewItems = [listItem, detailItem, inspector]
        librarySplit = split
        return split
    }

    // MARK: - Left Panel

    private func buildLeftPanel() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        searchField = NSSearchField()
        searchField.placeholderString = "Search"
        searchField.controlSize = .large
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.target = self
        searchField.action = #selector(searchChanged)
        (searchField.cell as? NSSearchFieldCell)?.sendsSearchStringImmediately = false
        (searchField.cell as? NSSearchFieldCell)?.sendsWholeSearchString = true
        container.addSubview(searchField)

        let recScrollView = NSScrollView()
        recScrollView.translatesAutoresizingMaskIntoConstraints = false
        recScrollView.hasVerticalScroller = true
        recScrollView.autohidesScrollers = true
        recScrollView.borderType = .noBorder
        recScrollView.drawsBackground = false

        tableView = NSTableView()
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.headerView = nil
        tableView.rowHeight = Metrics.rowItem
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.selectionHighlightStyle = .regular
        tableView.floatsGroupRows = false
        tableView.gridStyleMask = []

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("recording"))
        column.width = 220
        tableView.addTableColumn(column)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.menu = buildRecordingsContextMenu()
        tableView.registerForDraggedTypes([.fileURL])
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)

        countLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        countLabel.lineBreakMode = .byTruncatingTail
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(countLabel)

        recScrollView.documentView = tableView
        container.addSubview(recScrollView)
        recordingsScrollView = recScrollView
        let peopleScroll = buildPeopleList()
        peopleScroll.isHidden = true
        container.addSubview(peopleScroll)
        let dock = buildImportDock()
        dock.isHidden = true
        container.addSubview(dock)
        importDockView = dock
        let aboveDock = recScrollView.bottomAnchor.constraint(equalTo: dock.topAnchor, constant: -Spacing.medium)
        let aboveBottom = recScrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        listAboveDock = aboveDock
        listAboveBottom = aboveBottom

        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            searchField.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Spacing.medium),
            searchField.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Spacing.medium),

            countLabel.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: Spacing.small),
            countLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
            countLabel.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -20),

            recScrollView.topAnchor.constraint(equalTo: countLabel.bottomAnchor, constant: 2),
            recScrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            recScrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            aboveBottom,
            dock.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Spacing.medium),
            dock.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Spacing.medium),
            dock.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Spacing.medium),

            peopleScroll.topAnchor.constraint(equalTo: recScrollView.topAnchor),
            peopleScroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            peopleScroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            peopleScroll.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        return container
    }

    // MARK: - Right Panel

    private func buildRightPanel() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let detailContainer = NSView()
        detailContainer.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(detailContainer)
        recordingDetailContainer = detailContainer

        let headerArea = buildRightHeader()
        recordingHeaderView = headerArea
        detailContainer.addSubview(headerArea)

        segmentedControl = NSSegmentedControl(
            labels: ["Summary", "Transcript"],
            trackingMode: .selectOne,
            target: self,
            action: #selector(tabChanged)
        )
        segmentedControl.selectedSegment = 0
        segmentedControl.setAccessibilityLabel("Content")

        let scroll = FollowScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 16, right: 0)
        let textView = DetailTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 36, height: 4)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = false
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        textView.delegate = self
        textView.setAccessibilityLabel("Recording content")
        scroll.documentView = textView
        contentScrollView = scroll
        contentTextView = textView
        detailContainer.addSubview(scroll)

        audioPlayerView = AudioPlayerView()
        audioPlayerView.translatesAutoresizingMaskIntoConstraints = false
        audioPlayerView.isHidden = true
        detailContainer.addSubview(audioPlayerView)
        transcriptFollower = TranscriptFollower(textView: textView, scrollView: scroll, player: audioPlayerView)

        let scrollAboveContainer = scroll.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor)
        let scrollAbovePlayer = scroll.bottomAnchor.constraint(equalTo: audioPlayerView.topAnchor)
        audioPlayerView.onVisibilityChange = { [weak self] visible in
            scrollAboveContainer.isActive = !visible
            scrollAbovePlayer.isActive = visible
            self?.transcriptFollower?.refresh()
        }
        NSLayoutConstraint.activate([
            headerArea.topAnchor.constraint(equalTo: detailContainer.safeAreaLayoutGuide.topAnchor),
            headerArea.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            headerArea.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),

            scroll.topAnchor.constraint(equalTo: headerArea.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
            scrollAboveContainer,

            audioPlayerView.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            audioPlayerView.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
            audioPlayerView.heightAnchor.constraint(equalToConstant: 52),
            audioPlayerView.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor)
        ])

        let persContainer = buildPersonsPanel()
        persContainer.isHidden = true
        container.addSubview(persContainer)
        personsContainer = persContainer
        container.addSubview(undoBanner)

        NSLayoutConstraint.activate([
            undoBanner.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            undoBanner.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
            undoBanner.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: Spacing.large),
            undoBanner.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -(52 + Spacing.medium)),

            detailContainer.topAnchor.constraint(equalTo: container.topAnchor),
            detailContainer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            detailContainer.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            detailContainer.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            persContainer.topAnchor.constraint(equalTo: container.topAnchor),
            persContainer.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            persContainer.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            persContainer.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        return container
    }

    func select(_ tab: Tab) {
        currentTab = tab
        navigationControl.selectedSegment = tab.rawValue
        topLevelModeChanged()
    }

    @objc private func navigationChanged(_ sender: NSSegmentedControl) {
        guard let tab = Tab(rawValue: sender.selectedSegment) else { return }
        select(tab)
    }

    func updateStatusLayout() {
        guard let view = callStatus?.view else { return }
        view.hostWindow = window
        view.companions = [settingsButton]
        view.scheduleFit()
    }

    public func showSettings(section: SettingsViewController.Section? = nil) {
        guard let win = prepareSettings(section: section) else { return }
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func prepareSettings(section: SettingsViewController.Section?) -> NSWindow? {
        guard let settings else { return nil }
        let win = settingsWindow ?? makeSettingsWindow(settings)
        settingsWindow = win
        settings.show(section: section)
        return win
    }

    private func makeSettingsWindow(_ settings: SettingsViewController) -> NSWindow {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 420),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        settings.attach(to: win)
        win.center()
        return win
    }

    public func showAbout() {
        let win = aboutWindow ?? makeAboutWindow()
        aboutWindow = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeAboutWindow() -> NSWindow {
        let about = AboutViewController()
        aboutController = about
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 560),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "About Stenografista"
        win.isReleasedWhenClosed = false
        win.contentView = about.view
        win.center()
        return win
    }

    func openRecording(_ mergedPath: String) {
        guard let item = allItems.first(where: { $0.mergedPath == mergedPath }) else { return }
        select(item.isImported ? .imported : .recordings)
        mediaPathToOpen = mergedPath
        applyFilter()
    }

    private func topLevelModeChanged() {
        let tab = currentTab
        guard renderedTab != tab else { return }
        if let previous = renderedTab {
            searchByTab[previous] = searchField.stringValue
            if previous.showsMediaDetail {
                selectionByTab[previous] = selectedItem?.mergedPath
            }
        }
        renderedTab = tab
        filterGeneration = UUID()
        mediaPathToOpen = nil
        window?.title = tab.title
        updateDetailToolbar()

        updateSpeakerBarConstraints(visible: true)
        let showsDock = tab == .imported
        importDockView?.isHidden = !showsDock
        listAboveBottom?.isActive = !showsDock
        listAboveDock?.isActive = showsDock
        let isPersons = tab == .people
        recordingDetailContainer.isHidden = isPersons
        personsContainer.isHidden = !isPersons
        recordingsScrollView?.isHidden = isPersons
        personsScrollView?.isHidden = !isPersons
        searchField.stringValue = searchByTab[tab] ?? ""

        if isPersons {
            reloadPersons()
        }
        if !searchField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty {
            displayMediaList([], selectedPath: nil)
        }
        applyFilter()
    }

    private func buildRightHeader() -> NSView {
        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false

        headerLabel = NSTextField()
        headerLabel.stringValue = "No recording selected"
        headerLabel.font = NSFont.systemFont(ofSize: 24, weight: .bold)
        headerLabel.textColor = .labelColor
        headerLabel.placeholderString = "Untitled Recording"
        headerLabel.isBordered = false
        headerLabel.isBezeled = false
        headerLabel.drawsBackground = false
        headerLabel.focusRingType = .none
        headerLabel.isEditable = false
        headerLabel.isSelectable = true
        headerLabel.lineBreakMode = .byTruncatingTail
        headerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        headerLabel.delegate = self
        headerLabel.translatesAutoresizingMaskIntoConstraints = false
        headerClickGesture = NSClickGestureRecognizer(target: self, action: #selector(headerLabelClicked(_:)))
        headerLabel.addGestureRecognizer(headerClickGesture)
        header.addSubview(headerLabel)

        titleApplyButton = NSButton(title: "Save", target: self, action: #selector(applyTitleClicked(_:)))
        titleApplyButton.bezelStyle = .recessed
        titleApplyButton.controlSize = .small
        titleApplyButton.keyEquivalent = "\r"
        titleApplyButton.isHidden = true

        titleResetButton = NSButton(title: "Discard", target: self, action: #selector(resetTitleClicked(_:)))
        titleResetButton.bezelStyle = .recessed
        titleResetButton.controlSize = .small
        titleResetButton.isHidden = true

        titleRegenerateButton = NSButton(title: "Regenerate", target: self, action: #selector(regenerateTitleClicked(_:)))
        titleRegenerateButton.bezelStyle = .recessed
        titleRegenerateButton.controlSize = .small
        titleRegenerateButton.isHidden = true

        processSkipButton = NSButton(title: "", target: self, action: #selector(processSkipClicked(_:)))
        processSkipButton.bezelStyle = .push
        processSkipButton.controlSize = .small
        processSkipButton.isHidden = true

        let titleButtons = NSStackView(views: [titleApplyButton, titleResetButton, titleRegenerateButton, processSkipButton])
        titleButtons.spacing = 4
        titleButtons.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(titleButtons)

        durationLabel = NSTextField(labelWithString: "")
        durationLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        durationLabel.textColor = .secondaryLabelColor
        durationLabel.lineBreakMode = .byTruncatingTail
        durationLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let fileMenu = NSMenu()
        fileMenu.delegate = self
        fileMenu.addItem(revealFileMenuItem())
        durationLabel.menu = fileMenu
        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(durationLabel)

        let share = CircleButton(side: 46, style: .neutral, symbolPointSize: 18, weight: .medium)
        share.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
        share.target = self
        share.action = #selector(shareClicked(_:))
        share.toolTip = "Share"
        share.setAccessibilityLabel("Share")
        header.addSubview(share)
        headerLockButton.target = self
        headerLockButton.ignoresMultiClick = true
        header.addSubview(headerLockButton)
        headerRoundButtons = [headerLockButton, share]
        titleButtonsAtEdge = titleButtons.trailingAnchor.constraint(equalTo: share.trailingAnchor)
        let titleButtonsBesideLock = titleButtons.trailingAnchor.constraint(equalTo: headerLockButton.leadingAnchor, constant: -8)
        titleButtonsBesideLock.priority = .init(999)
        let titleBlock = NSLayoutGuide()
        header.addLayoutGuide(titleBlock)

        NSLayoutConstraint.activate([
            titleBlock.topAnchor.constraint(equalTo: headerLabel.topAnchor),
            titleBlock.bottomAnchor.constraint(equalTo: durationLabel.bottomAnchor),
            headerLabel.topAnchor.constraint(equalTo: header.topAnchor, constant: 12),
            headerLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 34),
            headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: titleButtons.leadingAnchor, constant: -8),

            titleButtons.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),
            titleButtonsBesideLock,

            share.centerYAnchor.constraint(equalTo: titleBlock.centerYAnchor),
            share.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -24),
            headerLockButton.centerYAnchor.constraint(equalTo: share.centerYAnchor),
            headerLockButton.trailingAnchor.constraint(equalTo: share.leadingAnchor, constant: -8),

            durationLabel.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 4),
            durationLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 36),
            durationLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerLockButton.leadingAnchor, constant: -12),
            durationLabel.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -22)
        ])

        return header
    }

    @objc private func shareClicked(_ sender: NSButton) {
        guard let item = selectedItem, let text = shareText(for: item), !text.isEmpty else {
            NSSound.beep()
            return
        }
        NSSharingServicePicker(items: [text]).show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }

    private func setProcessButtonTitle(_ text: String) {
        processSkipButton.title = text
    }

    // MARK: - Data Loading

    func refreshListPreservingSelection(openingRecordingID: String? = nil) {
        if let openingRecordingID { recordingIDToOpen = openingRecordingID }
        refreshList()
    }

    func reloadVisibleRecordingRows() {
        guard let tableView, window?.isVisible == true else { return }
        guard !isEditingTitle else { return }
        let visible = tableView.rows(in: tableView.visibleRect)
        guard visible.length > 0 else { return }
        let selectedRow = tableView.selectedRow
        let cols = IndexSet(integersIn: 0..<max(tableView.numberOfColumns, 1))
        tableView.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<(visible.location + visible.length)), columnIndexes: cols)
        if selectedRow >= 0, selectedRow < tableView.numberOfRows {
            tableView.selectRowIndexes(IndexSet(integer: selectedRow), byExtendingSelection: false)
        }
    }

    func scheduleVisibleRowRefresh() {
        pendingRowRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reloadVisibleRecordingRows() }
        pendingRowRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func refreshList() {
        guard let app else { return }
        let directory = cachedConfig.resolvedOutputDirectory
        let generation = UUID()
        scanGeneration = generation

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var items = RecordingItem.scanLibrary(
                directory, capturing: app.capturing, registry: app.pipeline?.speakerRegistry
            )
            var bytes: (recordings: Int64, files: Int64) = (0, 0)
            for item in items where item.hasAudio {
                let url = URL(fileURLWithPath: item.mergedPath)
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { continue }
                if item.isImported {
                    bytes.files += Int64(size)
                } else {
                    bytes.recordings += Int64(size)
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.scanGeneration == generation else { return }
                self.mediaBytes = bytes
                for index in items.indices where items[index].duration == nil {
                    items[index].duration = self.knownDurations[items[index].mergedPath]
                }
                self.allItems = items
                self.loadMissingDurations(items)
                if let id = self.recordingIDToOpen,
                   let item = items.first(where: { $0.timestampString == id }) {
                    self.recordingIDToOpen = nil
                    self.openRecording(item.mergedPath)
                } else {
                    self.applyFilter()
                }
            }
        }
    }

    private func applyFilter() {
        let tab = currentTab
        guard tab.showsMediaDetail else { return }
        let generation = UUID()
        filterGeneration = generation
        let openingPath = mediaPathToOpen
        let candidates = allItems.filter { $0.isImported == (tab == .imported) }
        let query = searchField.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        if query.isEmpty {
            displayMediaList(candidates, selectedPath: openingPath ?? selectionByTab[tab])
            mediaPathToOpen = nil
            return
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let results = Self.filterItems(candidates, text: query)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.filterGeneration == generation else { return }
                self.mediaPathToOpen = nil
                if let openingPath, !results.contains(where: { $0.mergedPath == openingPath }) {
                    self.searchField.stringValue = ""
                    self.displayMediaList(candidates, selectedPath: openingPath)
                    return
                }
                self.displayMediaList(results, selectedPath: openingPath ?? self.selectionByTab[tab])
            }
        }
    }

    private func displayMediaList(_ items: [RecordingItem], selectedPath: String?) {
        filteredItems = items
        rebuildSections()
        isReloadingMediaList = true
        tableView.reloadData()
        defer { isReloadingMediaList = false }

        let path = items.first(where: { $0.mergedPath == selectedPath })?.mergedPath ?? items.first?.mergedPath
        if currentTab.showsMediaDetail, let path, let row = tableRowForMergedPath(path),
           let index = items.firstIndex(where: { $0.mergedPath == path }) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            if selectedItem?.mergedPath != path {
                tableView.scrollRowToVisible(row)
                updateSelection(itemIndex: index)
            } else {
                var refreshed = items[index]
                refreshed.duration = refreshed.duration ?? selectedItem?.duration
                let hasMovedOn = refreshed.captureStage != selectedItem?.captureStage
                    || refreshed.hasAudio && selectedItem?.hasAudio == false
                selectedItem = refreshed
                if !isEditingTitle { updateDetailHeader(refreshed) }
                if hasMovedOn {
                    showPlayer(for: refreshed)
                    loadContentForSelectedTab()
                }
            }
        } else {
            tableView.deselectAll(nil)
            updateSelection(itemIndex: -1)
        }
        updateFooter()
    }

    private static func filterItems(_ items: [RecordingItem], text lower: String) -> [RecordingItem] {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return items.filter { item in
            if dateFormatter.string(from: item.timestamp).contains(lower) { return true }
            if let name = item.name, name.lowercased().contains(lower) { return true }
            if let filename = item.importedFilename, filename.lowercased().contains(lower) { return true }
            if let app = item.sourceAppName, app.lowercased().contains(lower) { return true }
            if item.hasTranscript,
               let content = try? String(contentsOfFile: item.transcriptPath, encoding: .utf8),
               content.lowercased().contains(lower) { return true }
            return false
        }
    }

    // MARK: - Selection

    func updateSelection(itemIndex: Int) {
        if isEditingTitle { exitTitleEditMode() }
        titleSaveWorkItem?.cancel()
        titleSaveWorkItem = nil
        clearSpeakerSidebar()
        audioPlayerView?.stop()

        if itemIndex >= 0, itemIndex < filteredItems.count {
            let item = filteredItems[itemIndex]
            selectedItem = item
            selectionByTab[currentTab] = item.mergedPath
            lastPipelineProcessingThis = false
            lastPipelineQueuedThis = false
            lastPendingMessage = nil
            showRecordingDetail(item)
        } else {
            selectedItem = nil
            lastPipelineProcessingThis = false
            lastPipelineQueuedThis = false
            lastPendingMessage = nil
            updateRegenerateButtonVisibility()
            showEmptyState()
        }
    }

    private func showEmptyState() {
        if isEditingTitle { exitTitleEditMode() }
        if currentTab == .imported {
            headerLabel.stringValue = filteredItems.isEmpty ? "No files found" : "No file selected"
        } else {
            headerLabel.stringValue = filteredItems.isEmpty ? "No recordings found" : "No recording selected"
        }
        durationLabel.stringValue = ""
        durationLabel.toolTip = nil
        audioPlayerView.stop()
        audioPlayerView.isHidden = true
        setContent(DetailContent(text: NSAttributedString()))
        updateDetailToolbar()
        updateInfoPane()
        updateProcessButton()
    }

    // MARK: - Process / Skip queue toggle

    func updateProcessButton() {
        updateLockButton()
        guard let button = processSkipButton else { return }
        guard !isEditingTitle, let item = selectedItem else {
            button.isHidden = true
            return
        }
        switch pipelineState(for: item) {
        case .recording, .merging:
            button.isHidden = true
        case .queuedTranscription, .transcribing, .queuedSummary, .summarizing, .waitingForMemory:
            processButtonUnSkips = false
            setProcessButtonTitle("Skip")
            button.toolTip = "Skip transcription & summary"
            button.isHidden = false
        case .cancelled:
            processButtonUnSkips = true
            setProcessButtonTitle("Process")
            button.toolTip = "Process this recording"
            button.isHidden = false
        case .done, .failed, .noSpeech, .none:
            button.isHidden = true
        }
    }

    @objc private func processSkipClicked(_: NSButton) {
        guard let item = selectedItem, let app else { return }
        let mergedPath = item.mergedPath
        if processButtonUnSkips {
            app.processRecording(mergedPath: mergedPath)
        } else {
            app.cancelProcessing(mergedPath: mergedPath)
        }
        RecordingContentCache.invalidate(for: mergedPath)
        loadContentForSelectedTab()
        reloadVisibleRecordingRows()
        updateProcessButton()
    }

    private func detailString(for item: RecordingItem) -> String {
        Self.metaLine(for: item, participants: speakerSidebarPath == item.mergedPath ? participantNames() : [])
    }

    static func metaLine(for item: RecordingItem, participants: [String]) -> String {
        let date = DateFormatter()
        date.setLocalizedDateFormatFromTemplate("EEEdMMMyyyyjjmm")
        var parts = [date.string(from: item.timestamp)]
        if let duration = item.durationString { parts.append(duration) }
        if item.isImported {
            if let name = item.importedFilename, name != item.title { parts.append(name) }
        } else if let app = item.sourceAppName {
            parts.append(app)
        }
        if !participants.isEmpty { parts.append(participants.joined(separator: ", ")) }
        return parts.joined(separator: "  \u{00B7}  ")
    }

    private func participantNames() -> [String] {
        guard let model = speakerSidebarModel else { return [] }
        return model.groups.compactMap { group in
            guard group.isHost || group.personID != nil else { return nil }
            return group.pills.first?.displayName
        }
    }

    func updateDetailMeta() {
        guard let item = selectedItem else { return }
        durationLabel.stringValue = detailString(for: item)
        let origin = item.dateSource == .file ? "File created: \(item.fullDateTimeString)" : nil
        durationLabel.toolTip = [item.importedPath ?? item.importedFilename, origin].compactMap { $0 }.joined(separator: "\n")
    }

    func updateDetailHeader(_ item: RecordingItem) {
        headerLabel.stringValue = RecordingCellView.title(for: item)
        updateRegenerateButtonVisibility()
        updateProcessButton()
        updateDetailMeta()
    }

    func updateDetailToolbar() {
        let visible = currentTab.showsMediaDetail && selectedItem != nil
        for item in detailToolbarItems {
            item.isEnabled = visible
            if #available(macOS 15.0, *) { item.isHidden = !visible }
        }
        updateStatusLayout()
    }

    private func showRecordingDetail(_ item: RecordingItem) {
        if isEditingTitle { exitTitleEditMode() }
        updateDetailToolbar()
        updateDetailHeader(item)
        showPlayer(for: item)

        if item.duration == nil, item.hasAudio {
            RecordingItem.loadDuration(for: item.mergedPath) { [weak self] dur in
                guard let self else { return }
                guard let dur else { return }
                self.scheduleDurationUpdate(mergedPath: item.mergedPath, duration: dur)
            }
        }

        loadContentForSelectedTab()
        refreshSpeakerBar()
    }

    private func showPlayer(for item: RecordingItem) {
        if item.hasAudio {
            audioPlayerView.loadFile(path: item.mergedPath)
            audioPlayerView.isHidden = false
        } else {
            audioPlayerView.stop()
            audioPlayerView.isHidden = true
        }
    }

    private static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    private func loadMissingDurations(_ items: [RecordingItem]) {
        let paths = items.filter { $0.duration == nil && $0.hasAudio && !durationsLoading.contains($0.mergedPath) }.map(\.mergedPath)
        guard !paths.isEmpty else { return }
        durationsLoading.formUnion(paths)
        Task.detached(priority: .utility) { [weak self] in
            for path in paths {
                let duration = try? await AVURLAsset(url: URL(fileURLWithPath: path)).load(.duration)
                let seconds = duration.map(CMTimeGetSeconds)
                await MainActor.run { [weak self] in
                    self?.durationsLoading.remove(path)
                    guard let seconds, seconds.isFinite, seconds > 0 else { return }
                    self?.scheduleDurationUpdate(mergedPath: path, duration: seconds)
                }
            }
        }
    }

    private func scheduleDurationUpdate(mergedPath: String, duration: TimeInterval) {
        pendingDurationUpdates.append((mergedPath: mergedPath, duration: duration))
        durationFlushTimer?.invalidate()
        durationFlushTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: false) { [weak self] _ in
            self?.flushDurationUpdates()
        }
    }

    private func flushDurationUpdates() {
        let updates = pendingDurationUpdates
        pendingDurationUpdates.removeAll()

        for update in updates {
            knownDurations[update.mergedPath] = update.duration
            for i in allItems.indices where allItems[i].mergedPath == update.mergedPath {
                allItems[i].duration = update.duration
            }
            for i in filteredItems.indices where filteredItems[i].mergedPath == update.mergedPath {
                filteredItems[i].duration = update.duration
            }
            if selectedItem?.mergedPath == update.mergedPath {
                selectedItem?.duration = update.duration
                if let item = selectedItem {
                    updateDetailMeta()
                }
            }
        }

        rebuildSections()
        isReloadingMediaList = true
        defer { isReloadingMediaList = false }
        tableView.reloadData()
        if let selectedPath = selectedItem?.mergedPath, let row = tableRowForMergedPath(selectedPath) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    // MARK: - Content loading

    // MARK: - Content Cache (delegated to RecordingContentCache)

    public static func preloadContent(for mergedPath: String, registry: SpeakerRegistering? = nil, hostName: String? = nil) {
        RecordingContentCache.preload(for: mergedPath, registry: registry, hostName: hostName)
    }

    func loadContentForSelectedTab() {
        updateSpeakerBarConstraints(visible: true)
        guard let item = selectedItem else { return }
        let tab = detailTab
        let cacheKey = RecordingContentCache.key(for: item.mergedPath, tab: tab)

        if let cached = RecordingContentCache.get(forKey: cacheKey) {
            setContent(cached, key: cacheKey)
            return
        }

        if shownContentKey != cacheKey {
            setContent(RecordingTabRenderer.emptyState("Loading\u{2026}"))
        }

        let summaryPath = item.summaryPath
        let transcriptPath = item.transcriptPath
        let hasSummary = item.hasSummary
        let hasTranscript = item.hasTranscript
        let mergedPath = item.mergedPath

        let pipelineProcessingThis = lastPipelineProcessingThis
        let status = app?.pipeline?.cachedStatus
        let pendingMessage = self.pendingMessage(for: item, tab: tab, status: status)
        let summariesOff = app?.config.summaryEnabled == false

        let hostName = app?.config.hostName

        // One ordered render step; splitting it would scatter the weak-self handoff.
        // swiftlint:disable:next closure_body_length
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let pipelineQueuedThis = status?.queuedResummarizePaths.contains(mergedPath) ?? false
            let waitingForMemory = !(status?.summaryMemoryAvailable ?? true)
            let metaPath = PathUtils.metaPath(for: mergedPath)
            let metadata = RecordingMetadataStore.load(from: metaPath)
            let info = SpeakerNameResolver.resolveWithColors(
                metadata: metadata, registry: self?.app?.pipeline?.speakerRegistry, hostName: hostName)
            let speakerNames = info?.mapValues(\.displayName)
            let speakerColors = info?.compactMapValues(\.color)
            let fm = FileManager.default
            let hasSummaryNow = hasSummary || fm.fileExists(atPath: summaryPath)
            let hasTranscriptNow = hasTranscript || fm.fileExists(atPath: transcriptPath)

            let content: DetailContent
            switch tab {
            case 1: content = RecordingTabRenderer.renderTranscriptTab(
                    hasTranscript: hasTranscriptNow, transcriptPath: transcriptPath,
                    speakerNames: speakerNames, speakerColors: speakerColors,
                    pipelineProcessingThis: pipelineProcessingThis, pendingMessage: pendingMessage)
            default: content = RecordingTabRenderer.renderSummaryTab(
                    hasSummary: hasSummaryNow, summaryPath: summaryPath,
                    pipelineProcessingThis: pipelineProcessingThis, pipelineQueuedThis: pipelineQueuedThis,
                    terminal: metadata?.processing?.terminal, terminalReason: metadata?.processing?.lastReason,
                    waitingForMemory: waitingForMemory, pendingMessage: pendingMessage,
                    summaryOffMessage: RecordingTabRenderer.summaryOffMessage(
                        summariesOff: summariesOff, autoSummary: metadata?.autoSummary ?? true))
            }

            DispatchQueue.main.async { [weak self] in
                if pendingMessage == nil, !summariesOff, metadata?.autoSummary != false,
                   !pipelineProcessingThis, !pipelineQueuedThis, !waitingForMemory {
                    RecordingContentCache.set(content, forKey: cacheKey)
                }
                guard let self,
                      self.selectedItem?.mergedPath == mergedPath, self.detailTab == tab
                else { return }
                self.setContent(content, key: cacheKey)
            }
        }
    }

    func setContent(_ content: DetailContent, key: String? = nil) {
        let isRefresh = key != nil && key == shownContentKey
        let clip = contentScrollView.contentView
        let origin = clip.bounds.origin
        shownContentKey = key
        contentAnchors = content.anchors
        contentTextView.maxTextWidth = content.maxWidth
        contentTextView.textStorage?.setAttributedString(content.text)
        if isRefresh, let layout = contentTextView.layoutManager, let container = contentTextView.textContainer {
            layout.ensureLayout(for: container)
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
            contentScrollView.reflectScrolledClipView(clip)
            transcriptFollower?.refreshBlocks(content.blocks)
        } else {
            contentTextView.scroll(.zero)
            transcriptFollower?.setBlocks(content.blocks)
        }
        if let label = pendingSpeakerJump, content.anchors[label] != nil {
            pendingSpeakerJump = nil
            DispatchQueue.main.async { [weak self] in self?.scrollTranscript(to: label) }
        }
    }

    func scrollTranscript(to label: String) {
        guard let range = contentAnchors[label], let layout = contentTextView.layoutManager,
              let container = contentTextView.textContainer else { return }
        layout.ensureLayout(for: container)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let header = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            .union(layout.boundingRect(forGlyphRange: NSRange(location: glyphs.location, length: 1), in: container))
        let clip = contentScrollView.contentView
        let insets = contentScrollView.contentInsets
        let offset = DetailText.jumpOffset(
            lineTop: contentTextView.textContainerOrigin.y + header.minY, inset: DetailText.jumpInset,
            documentHeight: contentTextView.frame.height, visibleHeight: clip.bounds.height,
            topInset: insets.top, bottomInset: insets.bottom)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: offset))
        contentScrollView.reflectScrolledClipView(clip)
        transcriptFollower?.userMoved(toCharacter: range.location)
        contentTextView.pulse(range)
    }

    // MARK: - Footer

    func updateFooter() {
        let subtitle: String
        let count = filteredItems.count
        switch (isImportingMedia, currentTab) {
        case (true, _):
            subtitle = "Importing audio or video\u{2026}"
        case (false, .people):
            let people = personEntries.filter { $0.isHost || $0.label != nil }.count
            subtitle = people == 1 ? "1 person" : "\(people) people"
        case (false, .imported):
            subtitle = "\(count) \(count == 1 ? "file" : "files") \u{00B7} \(Self.formatSize(mediaBytes.files))"
        case (false, .recordings):
            subtitle = "\(count) \(count == 1 ? "recording" : "recordings") \u{00B7} \(Self.formatSize(mediaBytes.recordings))"
        }
        countLabel.stringValue = subtitle
        window?.subtitle = subtitle
    }

    private static func formatSize(_ bytes: Int64) -> String {
        bytes > 0 ? DiagnosticReporter.formatBytes(bytes) : "0 MB"
    }

    // MARK: - Actions

    @objc private func searchChanged() {
        mediaPathToOpen = nil
        if currentTab == .people {
            reloadPersons()
        } else {
            applyFilter()
        }
    }

    @objc private func tabChanged() {
        loadContentForSelectedTab()
    }

    var detailTab: Int {
        max(0, segmentedControl?.selectedSegment ?? 0)
    }

    func shareText(for item: RecordingItem) -> String? {
        switch detailTab {
        case 0:
            return try? String(contentsOfFile: item.summaryPath, encoding: .utf8)
        case 1:
            guard let segments = try? SRTParser.parse(contentsOf: item.transcriptPath).segments, !segments.isEmpty else {
                return nil
            }
            let hostName = app?.config.hostName
            return segments.map { "[\(Summarizer.humanReadableLabel($0.speaker, hostName: hostName))] \($0.text)" }
                .joined(separator: "\n")
        default:
            return nil
        }
    }

    @objc func showInfo(_: Any?) {
        guard selectedItem != nil else { return }
        selectInspectorPane(1)
        updateSpeakerBarConstraints(visible: true)
    }

    @objc private func deleteAudioOnly() {
        guard let item = selectedItem, item.hasAudio, !refusesToDelete(item) else { return }
        let mergedPath = item.mergedPath

        audioPlayerView.stop()
        audioPlayerView.isHidden = true

        changeReversibly(then: { [weak self] in
            guard let self, FileManager.default.fileExists(atPath: mergedPath), self.refusesToDelete(item) else { return }
            self.showPlayer(for: item)
        }, { change in
            change.deleteAudio(mergedPath)
            change.actionName = "Delete Audio"
            change.title = "Moved the audio to the Trash."
        })
    }

    private func updateResummarizeButton(for _: RecordingItem) { /* no-op */ }

    private func refreshSelectedItemState() {
        guard let item = selectedItem else { return }
        let fm = FileManager.default
        let hasSummaryNow = fm.fileExists(atPath: item.summaryPath)
        let hasTranscriptNow = fm.fileExists(atPath: item.transcriptPath)

        RecordingContentCache.invalidate(for: item.mergedPath)

        if hasSummaryNow != item.hasSummary || hasTranscriptNow != item.hasTranscript {
            refreshList()
        } else {
            updateResummarizeButton(for: item)
            updateRebuildButton(for: item)
            loadContentForSelectedTab()
        }
    }

    // MARK: - Rebuild

    private func updateRebuildButton(for _: RecordingItem) { /* no-op */ }

    func canDelete(_ item: RecordingItem) -> Bool {
        ![.recording, .merging].contains(pipelineState(for: item))
    }

    @objc private func deleteRecording() {
        guard let item = selectedItem, canDelete(item), !refusesToDelete(item) else { return }

        audioPlayerView.stop()
        audioPlayerView.isHidden = true

        let alert = NSAlert.branded()
        alert.messageText = "Delete Recording?"
        alert.informativeText = "This will move the recording and its associated files to the Trash."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let mergedPath = item.mergedPath
        let pipeline = app?.pipeline
        let title = item.name ?? "the recording"
        changeReversibly(then: { [weak self] in
            guard let self else { return }
            guard !self.refusesToDelete(item) else { return self.showPlayer(for: item) }
            self.allItems.removeAll { $0.mergedPath == mergedPath }
            self.selectionByTab = self.selectionByTab.filter { $0.value != mergedPath }
            self.applyFilter()
        }, { change in
            change.deleteRecording(mergedPath, pipeline: pipeline)
            change.actionName = "Delete Recording"
            change.title = "Moved \u{201C}\(title)\u{201D} to the Trash."
        })
    }

    @objc private func openOutputFolder() {
        NSWorkspace.shared.open(URL(fileURLWithPath: cachedConfig.resolvedOutputDirectory))
    }
}

// MARK: - NSTextViewDelegate

extension RecordingManagerWindow: NSTextViewDelegate {
    public func textView(_: NSTextView, clickedOnLink link: Any, at _: Int) -> Bool {
        guard let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else { return false }
        let value = url.absoluteString.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
        let decoded = value.removingPercentEncoding ?? value
        switch url.scheme {
        case DetailText.speakerScheme:
            showSpeakerInSidebar(label: decoded)
        case DetailText.timeScheme:
            if let seconds = Double(decoded), !audioPlayerView.isHidden { audioPlayerView.play(from: seconds) }
        case "http", "https":
            NSWorkspace.shared.open(url)
        default:
            return false
        }
        return true
    }
}

// MARK: - NSToolbarDelegate

extension RecordingManagerWindow: NSToolbarDelegate {
    public func toolbar(
        _ _: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar _: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case Self.listSeparatorID:
            guard let splitView = librarySplit?.splitView else { return nil }
            return NSTrackingSeparatorToolbarItem(identifier: itemIdentifier, splitView: splitView, dividerIndex: 0)
        case Self.navigationID:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = navigationControl
            item.label = "Library"
            return item
        case Self.statusID:
            guard let view = callStatus?.view else { return nil }
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = view
            item.label = "Status"
            item.isBordered = false
            return item
        case Self.settingsID:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Settings"
            item.toolTip = "Settings (\u{2318},)"
            item.isBordered = false
            item.view = settingsButton
            return item
        case Self.detailTabsID:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.view = segmentedControl
            item.label = "View"
            detailToolbarItems.append(item)
            return item
        default:
            return nil
        }
    }

    public func toolbarDefaultItemIdentifiers(_ _: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.navigationID, .flexibleSpace, Self.listSeparatorID,
         .flexibleSpace, Self.detailTabsID, .flexibleSpace,
         .inspectorTrackingSeparator, .flexibleSpace, Self.statusID, Self.settingsID]
    }

    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    @objc func openSettingsFromToolbar() {
        showSettings()
    }

    @objc func chooseFilesToImport() {
        select(.imported)
        guard !isImportingMedia, let window, window.attachedSheet == nil else { return }
        MediaImportPanel.present(in: window) { [weak self] urls in
            self?.importMedia(urls)
        }
    }

    private func showImporting(_ name: String?) {
        guard importingFileName != name else { return }
        importingFileName = name
        guard currentTab == .imported else { return }
        let selected = tableView.selectedRow >= 0 ? item(atRow: tableView.selectedRow)?.mergedPath : nil
        rebuildSections()
        isReloadingMediaList = true
        tableView.reloadData()
        if let selected, let row = tableRowForMergedPath(selected) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        isReloadingMediaList = false
    }

    func importMedia(_ urls: [URL]) {
        guard let app, !isImportingMedia, !urls.isEmpty else { return }
        select(.imported)
        isImportingMedia = true
        updateFooter()
        showImporting(urls.first?.lastPathComponent)

        Task { @MainActor in
            var firstRecordingID: String?
            var failures: [String] = []
            for url in urls {
                showImporting(url.lastPathComponent)
                do {
                    let id = try await app.importMediaFile(at: url, requiresTranscription: false)
                    firstRecordingID = firstRecordingID ?? id
                } catch {
                    failures.append(error.localizedDescription)
                }
            }
            isImportingMedia = false
            importingFileName = nil
            updateFooter()
            refreshListPreservingSelection(openingRecordingID: firstRecordingID)

            guard !failures.isEmpty, let window, window.isVisible else { return }
            let alert = NSAlert.branded()
            alert.alertStyle = .warning
            alert.messageText = failures.count == 1 ? "Couldn’t import a file" : "Couldn’t import some files"
            alert.informativeText = failures.joined(separator: "\n")
            await alert.beginSheetModal(for: window)
        }
    }
}
