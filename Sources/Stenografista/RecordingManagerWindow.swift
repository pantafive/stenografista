import AppKit
import FluidAudio
import WebKit

// MARK: - RecordingManagerWindow

public final class RecordingManagerWindow: NSObject, NSWindowDelegate, NSMenuDelegate {
    public enum Tab: Int {
        case home, recordings, files, persons, settings

        var showsMediaDetail: Bool { self == .recordings || self == .files }
    }

    var currentTab: Tab {
        toolbarSegmented.flatMap { Tab(rawValue: $0.selectedSegment) } ?? initialTab
    }

    private var initialTab = Tab.home
    private var renderedTab: Tab?
    private var searchByTab: [Tab: String] = [:]
    private var selectionByTab: [Tab: String] = [:]
    private var scanGeneration = UUID()
    private var filterGeneration = UUID()
    private var recordingIDToOpen: String?
    private var mediaPathToOpen: String?
    private var mediaBytes: (recordings: Int64, files: Int64) = (0, 0)
    var isReloadingMediaList = false
    var home: HomeViewController?
    var settings: SettingsViewController?
    private var browserViews: [NSView] = []

    // MARK: - Properties

    weak var app: App?
    var window: NSWindow?
    var keyMonitor: Any?

    // swiftlint:disable implicitly_unwrapped_optional
    // Outlet-style: assigned once in buildSplitView() before any other method reads them.
    var tableView: NSTableView!
    var searchField: NSSearchField!

    var headerLabel: NSTextField!
    var durationLabel: NSTextField!
    var badgeContainer: NSStackView!
    var m4aBadge: NSTextField!
    var transcriptBadge: NSTextField!
    var summaryBadge: NSTextField!
    var sourceAppBadge: NSTextField!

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
    var contentWebView: WKWebView!
    var windowStatusLabel: NSTextField?
    var isImportingMedia = false {
        didSet { home?.isImportingMedia = isImportingMedia }
    }

    var audioPlayerView: AudioPlayerView!

    // swiftlint:enable implicitly_unwrapped_optional

    var speakerBarScrollView: NSView?
    var speakerSummaryLabel: NSTextField?
    var speakerSidebarToggle: NSButton?
    var speakerSidebarView: NSView?
    var speakerSidebarScrollView: NSScrollView?
    var speakerSidebarStack: NSStackView?
    var contentTrailingToSidebar: NSLayoutConstraint?
    var contentTrailingToDetail: NSLayoutConstraint?
    var speakerSidebarOpen = false
    var speakerSidebarModel: SpeakerSidebar?
    var speakerSidebarPath: String?
    var speakerLoadGeneration = UUID()
    var expandedSpeakerIDs: Set<UUID> = []
    var hostSpeakerExpanded = false
    var unrecognizedSpeakersExpanded = false
    var speakerRowViews: [String: NSView] = [:]
    var contentWebViewTopToSpeakerBar: NSLayoutConstraint?
    var contentWebViewTopToSegmented: NSLayoutConstraint?

    var recordingsScrollView: NSScrollView?

    var filteredPersonIds: Set<UUID> = []

    var toolbarSegmented: NSSegmentedControl?
    // swiftlint:disable implicitly_unwrapped_optional
    // Outlet-style: assigned once in buildRightPanel() before any other method reads them.
    var recordingDetailContainer: NSView!
    var personsContainer: NSView!
    // swiftlint:enable implicitly_unwrapped_optional
    var personsScrollView: NSScrollView?
    var personsTableView: NSTableView?
    var personFilterField: NSSearchField?
    var personMergeButton: NSButton?
    var personEntries: [SpeakerEntry] = []
    var personRows: [PersonRow] = []
    var unnamedExpanded = false
    var colorPickerPopover: NSPopover?
    var colorPickerEntryId: UUID?

    enum PersonRow {
        case host(SpeakerEntry)
        case named(SpeakerEntry)
        case unnamedHeader(count: Int)
        case unnamed(SpeakerEntry)
    }

    var resummarizePopover: NSPopover?
    var popoverModelPopup: NSPopUpButton?
    var popoverLanguagePopup: NSPopUpButton?
    var retranscribePopover: NSPopover?
    var retranscribeModelPopup: NSPopUpButton?
    var retranscribeLanguagePopup: NSPopUpButton?

    var allItems: [RecordingItem] = [] {
        didSet { home?.setRecent(Array(allItems.prefix(HomeViewController.recentCount))) }
    }
    var filteredItems: [RecordingItem] = []
    var cachedSections: [(header: String, items: [RecordingItem])] = []
    var selectedItem: RecordingItem?

    private var pendingDurationUpdates: [(mergedPath: String, duration: TimeInterval)] = []
    private var durationFlushTimer: Timer?

    private var pipelineObserver: NSObjectProtocol?
    private var pipelineStatusObserver: NSObjectProtocol?
    private var speakerRegistryObserver: NSObjectProtocol?
    private var pendingStatusRefresh: DispatchWorkItem?
    private var pendingRowRefresh: DispatchWorkItem?
    private var lastPipelineProcessingThis: Bool = false

    private var lastPipelineQueuedThis: Bool = false

    var badgeActiveStates: (m4a: Bool, transcript: Bool, summary: Bool, sourceApp: Bool) = (false, false, false, false)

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
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Stenografista"
        initialTab = tab ?? .home
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.minSize = Metrics.windowMin
        win.center()

        let splitView = buildSplitView()

        let container = NSView()
        container.autoresizingMask = [.width, .height]
        container.addSubview(splitView)

        let footerSep = NSBox()
        footerSep.boxType = .separator
        footerSep.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(footerSep)

        let statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = NSFont.systemFont(ofSize: 11)
        statusLabel.textColor = .tertiaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(statusLabel)
        windowStatusLabel = statusLabel

        splitView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            splitView.topAnchor.constraint(equalTo: container.topAnchor),
            splitView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            splitView.bottomAnchor.constraint(equalTo: footerSep.topAnchor),

            footerSep.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            footerSep.trailingAnchor.constraint(equalTo: container.trailingAnchor),

            statusLabel.topAnchor.constraint(equalTo: footerSep.bottomAnchor, constant: 4),
            statusLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
            statusLabel.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4)
        ])

        browserViews = [splitView, footerSep, statusLabel]
        for page in [home?.view, settings?.view].compactMap({ $0 }) {
            page.translatesAutoresizingMaskIntoConstraints = false
            page.isHidden = true
            container.addSubview(page)
            NSLayoutConstraint.activate([
                page.topAnchor.constraint(equalTo: container.topAnchor),
                page.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                page.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                page.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        }
        home?.onOpenRecording = { [weak self] path in self?.openRecording(path) }
        home?.onImportMedia = { [weak self] in self?.importMediaFromToolbar() }

        win.contentView = container

        let toolbar = NSToolbar(identifier: "RecordingsToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        win.toolbar = toolbar
        win.toolbarStyle = .unifiedCompact
        toolbar.centeredItemIdentifiers = [Self.viewModeID]

        self.window = win
        topLevelModeChanged()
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
                let pipeline = self.app?.pipeline
                let mergedPath = item.mergedPath
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let status = pipeline?.cachedStatus
                    let processingThis = status?.currentMergedPath == mergedPath
                    let queuedThis = status?.queuedResummarizePaths.contains(mergedPath) ?? false
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        guard processingThis != self.lastPipelineProcessingThis
                            || queuedThis != self.lastPipelineQueuedThis else { return }
                        self.lastPipelineProcessingThis = processingThis
                        self.lastPipelineQueuedThis = queuedThis
                        self.pendingStatusRefresh?.cancel()
                        let work = DispatchWorkItem { [weak self] in
                            guard let self, let item = self.selectedItem else { return }
                            RecordingContentCache.invalidate(for: item.mergedPath)
                            self.loadContentForSelectedTab()
                            self.updateProcessButton()
                        }
                        self.pendingStatusRefresh = work
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
                    }
                }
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
        menu.addItem(revealFileMenuItem())

        menu.addItem(.separator())

        menu.addItem(NSMenuItem(title: "Re-summarize\u{2026}", action: #selector(contextResummarize), keyEquivalent: ""))

        let cancelProcessing = NSMenuItem(title: "Cancel", action: #selector(contextCancelProcessing), keyEquivalent: "")
        cancelProcessing.isHidden = true
        menu.addItem(cancelProcessing)

        menu.addItem(NSMenuItem(title: "Re-transcribe\u{2026}", action: #selector(contextRetranscribe), keyEquivalent: ""))

        let debugItem = NSMenuItem(title: "Debug", action: nil, keyEquivalent: "")
        let debugMenu = NSMenu()
        debugMenu.addItem(NSMenuItem(title: "Copy Path", action: #selector(contextCopyPath), keyEquivalent: ""))
        debugMenu.addItem(NSMenuItem(title: "Show in Finder", action: #selector(contextShowInFinder), keyEquivalent: ""))
        debugItem.submenu = debugMenu
        menu.addItem(debugItem)

        menu.addItem(.separator())

        let deleteAudio = NSMenuItem(title: "Delete Audio\u{2026}", action: #selector(contextDeleteAudio), keyEquivalent: "")
        deleteAudio.attributedTitle = NSAttributedString(
            string: "Delete Audio\u{2026}",
            attributes: [.foregroundColor: NSColor.systemRed]
        )
        menu.addItem(deleteAudio)

        menu.addItem(.separator())

        let deleteRec = NSMenuItem(title: "Delete Recording\u{2026}", action: #selector(contextDeleteRecording), keyEquivalent: "\u{8}")
        deleteRec.keyEquivalentModifierMask = .command
        deleteRec.attributedTitle = NSAttributedString(
            string: "Delete Recording\u{2026}",
            attributes: [.foregroundColor: NSColor.systemRed]
        )
        menu.addItem(deleteRec)

        return menu
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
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

    private func contextMenuItem() -> RecordingItem? {
        let row = tableView.clickedRow
        guard row >= 0 else { return nil }
        var currentRow = 0
        for section in cachedSections {
            currentRow += 1
            for item in section.items {
                if currentRow == row { return item }
                currentRow += 1
            }
        }
        return nil
    }

    @objc private func contextRename(_ _: Any?) {
        guard contextMenuItem() != nil else { return }
        let row = tableView.clickedRow
        if row >= 0 {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            enterTitleEditMode()
        }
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

    private static let viewModeID = NSToolbarItem.Identifier("ViewMode")
    private static let importID = NSToolbarItem.Identifier("Import")

    // MARK: - Build UI

    private func buildSplitView() -> NSSplitView {
        let splitView = NSSplitView()
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.autoresizingMask = [.width, .height]

        let leftPanel = buildLeftPanel()
        let rightPanel = buildRightPanel()

        splitView.addArrangedSubview(leftPanel)
        splitView.addArrangedSubview(rightPanel)
        splitView.setHoldingPriority(.defaultLow + 1, forSubviewAt: 0)
        splitView.delegate = self

        DispatchQueue.main.async {
            let width = splitView.bounds.width
            splitView.setPosition(round(width / 3), ofDividerAt: 0)
        }

        return splitView
    }

    // MARK: - Left Panel

    private func buildLeftPanel() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        searchField = NSSearchField()
        searchField.placeholderString = "Search transcripts\u{2026}"
        searchField.translatesAutoresizingMaskIntoConstraints = false
        searchField.target = self
        searchField.action = #selector(searchChanged)
        (searchField.cell as? NSSearchFieldCell)?.sendsSearchStringImmediately = false
        (searchField.cell as? NSSearchFieldCell)?.sendsWholeSearchString = true
        container.addSubview(searchField)

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(separator)

        let recScrollView = NSScrollView()
        recScrollView.translatesAutoresizingMaskIntoConstraints = false
        recScrollView.hasVerticalScroller = true
        recScrollView.borderType = .noBorder
        recScrollView.drawsBackground = false

        tableView = NSTableView()
        tableView.backgroundColor = .clear
        tableView.headerView = nil
        tableView.rowHeight = Metrics.rowItem
        tableView.selectionHighlightStyle = .regular
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.gridStyleMask = []

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("recording"))
        column.width = 220
        tableView.addTableColumn(column)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.menu = buildRecordingsContextMenu()
        tableView.registerForDraggedTypes([.fileURL])
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)

        recScrollView.documentView = tableView
        container.addSubview(recScrollView)
        recordingsScrollView = recScrollView

        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: container.topAnchor, constant: Spacing.medium),
            searchField.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Spacing.medium),
            searchField.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Spacing.medium),

            separator.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: Spacing.small),
            separator.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),

            recScrollView.topAnchor.constraint(equalTo: separator.bottomAnchor),
            recScrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            recScrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            recScrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        return container
    }

    func reloadPersons() {
        guard let registry = app?.pipeline?.speakerRegistry else { return }
        let all = registry.allSpeakers()
        personEntries = all
        let liveIds = Set(all.map(\.id))
        if !filteredPersonIds.isSubset(of: liveIds) {
            filteredPersonIds.formIntersection(liveIds)
            applyFilter()
        }
        let query = personFilterField?.stringValue ?? ""
        let hostName = app?.config.hostName ?? "You"

        var rows: [PersonRow] = []

        for entry in all where entry.isHost && PersonList.matches(name: hostName, query: query) {
            rows.append(.host(entry))
        }

        let named = all.filter { !$0.isHost && $0.label != nil && PersonList.matches(name: $0.label, query: query) }
            .sorted { ($0.label ?? "") < ($1.label ?? "") }
        for entry in named {
            rows.append(.named(entry))
        }

        let unnamed = all.filter { !$0.isHost && $0.label == nil && PersonList.matches(name: nil, query: query) }
            .sorted { $0.lastUpdated > $1.lastUpdated }
        if !unnamed.isEmpty {
            rows.append(.unnamedHeader(count: unnamed.count))
            if unnamedExpanded {
                for entry in unnamed {
                    rows.append(.unnamed(entry))
                }
            }
        }

        personRows = rows
        personsTableView?.reloadData()
        updatePersonMergeButton()
    }

    @objc func toggleUnnamedExpanded() {
        unnamedExpanded.toggle()
        reloadPersons()
    }

    @objc private func deletePersonClicked(_: NSMenuItem) {
        guard let table = personsTableView else { return }
        let row = table.clickedRow
        guard row >= 0, row < personRows.count else { return }

        let entry: SpeakerEntry
        switch personRows[row] {
        case .host: return
        case .named(let e), .unnamed(let e): entry = e
        case .unnamedHeader: return
        }

        let alert = NSAlert()
        alert.messageText = "Delete \(entry.label ?? "speaker")?"
        alert.informativeText = "This cannot be undone. Existing transcripts will not be affected."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        app?.pipeline?.speakerRegistry?.removeSpeaker(id: entry.id)
    }

    @objc private func mergePersonClicked(_: NSMenuItem) {
        guard let table = personsTableView else { return }
        let row = table.clickedRow
        guard row >= 0, row < personRows.count else { return }

        let sourceEntry: SpeakerEntry
        switch personRows[row] {
        case .host, .unnamedHeader: return
        case .named(let e), .unnamed(let e): sourceEntry = e
        }

        guard let registry = app?.pipeline?.speakerRegistry else { return }

        let sourceCentroid = sourceEntry.centroid
        let candidates: [(entry: SpeakerEntry, sim: Float)] = registry.allSpeakers()
            .compactMap { other -> (entry: SpeakerEntry, sim: Float)? in
                guard other.id != sourceEntry.id, !other.isHost else { return nil }
                guard let sim = other.bestSimilarity(to: sourceCentroid) else { return nil }
                return (entry: other, sim: sim)
            }
            .sorted { $0.sim > $1.sim }

        guard !candidates.isEmpty else {
            let alert = NSAlert()
            alert.messageText = "No other speakers"
            alert.informativeText = "There are no other speakers to merge with."
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }

        let alert = NSAlert()
        let sourceName = sourceEntry.label ?? "Unnamed speaker"
        alert.messageText = "Merge \(sourceName) into\u{2026}"
        alert.informativeText = "Select the speaker to merge into. Their voice profiles will be combined and all recordings updated."
        alert.addButton(withTitle: "Merge")
        alert.addButton(withTitle: "Cancel")

        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26), pullsDown: false)
        for candidate in candidates {
            let name = candidate.entry.label ?? "Unnamed"
            let pct = Int(candidate.sim * 100)
            let item = NSMenuItem(title: "\(name) (\(pct)% similar)", action: nil, keyEquivalent: "")
            item.representedObject = candidate.entry.id
            popup.menu?.addItem(item)
        }
        alert.accessoryView = popup

        guard alert.runModal() == .alertFirstButtonReturn,
              let selectedId = popup.selectedItem?.representedObject as? UUID,
              let candidate = candidates.first(where: { $0.entry.id == selectedId }) else { return }
        let targetEntry = candidate.entry
        let pct = Int(candidate.sim * 100)

        let confirm = NSAlert()
        let targetName = targetEntry.label ?? "Unnamed"
        confirm.messageText = "Merge \(sourceName) into \(targetName)?"
        confirm.informativeText = "These speakers are \(pct)% similar. This combines their voice profiles and updates all recordings."
        confirm.addButton(withTitle: "Merge")
        confirm.addButton(withTitle: "Cancel")
        confirm.alertStyle = .warning

        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        mergePersons([sourceEntry.id], into: targetEntry.id)
    }

    func mergePersons(_ sourceIds: [UUID], into targetId: UUID) {
        let outputDir = app?.config.resolvedOutputDirectory ?? ""
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let registry = self?.app?.pipeline?.speakerRegistry else { return }
            for sourceId in sourceIds {
                registry.mergeSpeakers(from: sourceId, into: targetId)
                SpeakerRegistry.rewriteMetaFiles(replacing: sourceId, with: targetId, in: outputDir)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                RecordingContentCache.invalidate()
                self.loadContentForSelectedTab()
                self.refreshSpeakerBar()
                self.applyFilter()
            }
        }
    }

    // MARK: - Person Filter (multi-select checkboxes)

    func togglePersonFilter(id: UUID) {
        if filteredPersonIds.contains(id) {
            filteredPersonIds.remove(id)
        } else {
            filteredPersonIds.insert(id)
        }
        applyFilter()
        personsTableView?.reloadData()
        updatePersonMergeButton()
    }

    // MARK: - Right Panel

    private func buildRightPanel() -> NSView {
        let container = AppearanceAwareView()
        container.onAppearanceChange = { [weak self] in self?.reapplyBadgeColors() }
        container.translatesAutoresizingMaskIntoConstraints = false

        let detailContainer = NSView()
        detailContainer.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(detailContainer)
        recordingDetailContainer = detailContainer

        let headerArea = buildRightHeader()
        detailContainer.addSubview(headerArea)

        audioPlayerView = AudioPlayerView()
        audioPlayerView.translatesAutoresizingMaskIntoConstraints = false
        audioPlayerView.isHidden = true
        detailContainer.addSubview(audioPlayerView)

        segmentedControl = NSSegmentedControl(
            labels: ["Summary", "Transcript", "Meta"],
            trackingMode: .selectOne,
            target: self,
            action: #selector(tabChanged)
        )
        segmentedControl.selectedSegment = 0
        segmentedControl.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.addSubview(segmentedControl)

        let speakerBar = buildSpeakerBar()
        detailContainer.addSubview(speakerBar)

        let webConfig = WKWebViewConfiguration()
        webConfig.suppressesIncrementalRendering = true
        contentWebView = WKWebView(frame: .zero, configuration: webConfig)
        contentWebView.translatesAutoresizingMaskIntoConstraints = false
        contentWebView.setValue(false, forKey: "drawsBackground")
        contentWebView.navigationDelegate = self
        detailContainer.addSubview(contentWebView)

        let speakerSidebar = buildSpeakerSidebar()
        detailContainer.addSubview(speakerSidebar)
        let sidebarWidth = speakerSidebar.widthAnchor.constraint(equalToConstant: 300)
        sidebarWidth.priority = .defaultHigh
        contentTrailingToSidebar = contentWebView.trailingAnchor.constraint(equalTo: speakerSidebar.leadingAnchor)
        contentTrailingToDetail = contentWebView.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor)
        contentTrailingToDetail?.isActive = true
        NSLayoutConstraint.activate([
            sidebarWidth,
            speakerSidebar.widthAnchor.constraint(lessThanOrEqualTo: detailContainer.widthAnchor, multiplier: 0.48),
            speakerSidebar.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
            speakerSidebar.topAnchor.constraint(equalTo: contentWebView.topAnchor),
            speakerSidebar.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor)
        ])

        let topToSpeakerBar = contentWebView.topAnchor.constraint(equalTo: speakerBar.bottomAnchor, constant: 6)
        let topToSegmented = contentWebView.topAnchor.constraint(equalTo: segmentedControl.bottomAnchor, constant: 8)
        topToSpeakerBar.isActive = false
        topToSegmented.isActive = true
        contentWebViewTopToSpeakerBar = topToSpeakerBar
        contentWebViewTopToSegmented = topToSegmented

        NSLayoutConstraint.activate([
            headerArea.topAnchor.constraint(equalTo: detailContainer.topAnchor),
            headerArea.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            headerArea.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),

            audioPlayerView.topAnchor.constraint(equalTo: headerArea.bottomAnchor),
            audioPlayerView.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            audioPlayerView.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
            audioPlayerView.heightAnchor.constraint(equalToConstant: 36),

            segmentedControl.topAnchor.constraint(equalTo: audioPlayerView.bottomAnchor, constant: 8),
            segmentedControl.centerXAnchor.constraint(equalTo: detailContainer.centerXAnchor),

            speakerBar.topAnchor.constraint(equalTo: segmentedControl.bottomAnchor, constant: 6),
            speakerBar.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            speakerBar.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
            speakerBar.heightAnchor.constraint(equalToConstant: 28),

            contentWebView.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            contentWebView.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor)
        ])

        let persContainer = buildPersonsPanel()
        persContainer.isHidden = true
        container.addSubview(persContainer)
        personsContainer = persContainer

        NSLayoutConstraint.activate([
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

    private func buildPersonsPanel() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let persScrollView = NSScrollView()
        persScrollView.translatesAutoresizingMaskIntoConstraints = false
        persScrollView.hasVerticalScroller = true
        persScrollView.borderType = .noBorder
        persScrollView.drawsBackground = false

        let persTable = NSTableView()
        persTable.backgroundColor = .clear
        persTable.headerView = nil
        persTable.rowHeight = Metrics.personRow
        persTable.selectionHighlightStyle = .regular
        persTable.intercellSpacing = NSSize(width: 0, height: 0)
        persTable.gridStyleMask = []
        persTable.dataSource = self
        persTable.delegate = self

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("person"))
        col.width = 400
        persTable.addTableColumn(col)

        let contextMenu = NSMenu()
        let mergeItem = NSMenuItem(title: "Merge with\u{2026}", action: #selector(mergePersonClicked(_:)), keyEquivalent: "")
        mergeItem.target = self
        contextMenu.addItem(mergeItem)
        let deleteItem = NSMenuItem(title: "Delete", action: #selector(deletePersonClicked(_:)), keyEquivalent: "")
        deleteItem.target = self
        contextMenu.addItem(deleteItem)
        persTable.menu = contextMenu

        persScrollView.documentView = persTable
        container.addSubview(persScrollView)
        self.personsScrollView = persScrollView
        self.personsTableView = persTable

        let bar = buildPersonsBar()
        container.addSubview(bar)

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: container.topAnchor),
            bar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            persScrollView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            persScrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            persScrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            persScrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        return container
    }

    func select(_ tab: Tab) {
        toolbarSegmented?.selectedSegment = tab.rawValue
        topLevelModeChanged()
    }

    public func showSettings(section: SettingsViewController.Section? = nil) {
        show(tab: .settings)
        settings?.show(section: section)
    }

    func openRecording(_ mergedPath: String) {
        guard let item = allItems.first(where: { $0.mergedPath == mergedPath }) else { return }
        select(item.isImported ? .files : .recordings)
        mediaPathToOpen = mergedPath
        applyFilter()
    }

    @objc private func topLevelModeChanged() {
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
        let isBrowser = tab.showsMediaDetail || tab == .persons
        home?.view.isHidden = tab != .home
        settings?.view.isHidden = tab != .settings
        browserViews.forEach { $0.isHidden = !isBrowser }
        guard isBrowser else {
            audioPlayerView?.pause()
            if tab == .settings { settings?.show() }
            return
        }

        let isPersons = tab == .persons
        recordingDetailContainer.isHidden = isPersons
        personsContainer.isHidden = !isPersons
        searchField.stringValue = searchByTab[tab] ?? ""
        searchField.placeholderString = tab == .files ? "Search files…" : "Search transcripts…"

        if isPersons {
            reloadPersons()
        }
        displayMediaList([], selectedPath: nil)
        applyFilter()
    }

    private func buildRightHeader() -> NSView {
        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false

        headerLabel = NSTextField()
        headerLabel.stringValue = "No recording selected"
        headerLabel.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        headerLabel.textColor = .labelColor
        headerLabel.placeholderString = "Untitled Recording"
        headerLabel.isBordered = false
        headerLabel.isBezeled = false
        headerLabel.drawsBackground = false
        headerLabel.focusRingType = .none
        headerLabel.isEditable = false
        headerLabel.isSelectable = true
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
        titleApplyButton.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(titleApplyButton)

        titleResetButton = NSButton(title: "Discard", target: self, action: #selector(resetTitleClicked(_:)))
        titleResetButton.bezelStyle = .recessed
        titleResetButton.controlSize = .small
        titleResetButton.isHidden = true
        titleResetButton.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(titleResetButton)

        titleRegenerateButton = NSButton(title: "Regenerate", target: self, action: #selector(regenerateTitleClicked(_:)))
        titleRegenerateButton.bezelStyle = .recessed
        titleRegenerateButton.controlSize = .small
        titleRegenerateButton.isHidden = true
        titleRegenerateButton.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(titleRegenerateButton)

        processSkipButton = NSButton(title: "", target: self, action: #selector(processSkipClicked(_:)))
        processSkipButton.bezelStyle = .push
        processSkipButton.controlSize = .small
        processSkipButton.isHidden = true
        processSkipButton.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(processSkipButton)

        durationLabel = NSTextField(labelWithString: "")
        durationLabel.font = NSFont.systemFont(ofSize: 12)
        durationLabel.textColor = .secondaryLabelColor
        durationLabel.lineBreakMode = .byTruncatingTail
        let fileMenu = NSMenu()
        fileMenu.delegate = self
        fileMenu.addItem(revealFileMenuItem())
        durationLabel.menu = fileMenu
        durationLabel.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(durationLabel)

        badgeContainer = NSStackView()
        badgeContainer.orientation = .horizontal
        badgeContainer.spacing = 6
        badgeContainer.translatesAutoresizingMaskIntoConstraints = false

        m4aBadge = makeBadgeLabel("M4A")
        transcriptBadge = makeBadgeLabel("Transcript")
        summaryBadge = makeBadgeLabel("Summary")
        sourceAppBadge = makeBadgeLabel("")
        sourceAppBadge.isHidden = true
        badgeContainer.addArrangedSubview(m4aBadge)
        badgeContainer.addArrangedSubview(transcriptBadge)
        badgeContainer.addArrangedSubview(summaryBadge)
        badgeContainer.addArrangedSubview(sourceAppBadge)
        header.addSubview(badgeContainer)

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(separator)

        NSLayoutConstraint.activate([
            headerLabel.topAnchor.constraint(equalTo: header.topAnchor, constant: 12),
            headerLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: titleApplyButton.leadingAnchor, constant: -8),
            headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: titleRegenerateButton.leadingAnchor, constant: -8),
            headerLabel.trailingAnchor.constraint(lessThanOrEqualTo: processSkipButton.leadingAnchor, constant: -8),

            titleApplyButton.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),
            titleApplyButton.trailingAnchor.constraint(equalTo: titleResetButton.leadingAnchor, constant: -4),

            titleResetButton.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),
            titleResetButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),

            titleRegenerateButton.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),
            titleRegenerateButton.trailingAnchor.constraint(equalTo: processSkipButton.leadingAnchor, constant: -6),

            processSkipButton.centerYAnchor.constraint(equalTo: headerLabel.centerYAnchor),
            processSkipButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            processSkipButton.heightAnchor.constraint(equalToConstant: 24),

            durationLabel.topAnchor.constraint(equalTo: headerLabel.bottomAnchor, constant: 2),
            durationLabel.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -16),
            durationLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),

            badgeContainer.topAnchor.constraint(equalTo: durationLabel.bottomAnchor, constant: 6),
            badgeContainer.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),

            separator.topAnchor.constraint(equalTo: badgeContainer.bottomAnchor, constant: 10),
            separator.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1)
        ])

        return header
    }

    private func setProcessButtonTitle(_ text: String) {
        processSkipButton.title = text
    }

    private func makeBadgeLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        label.textColor = .tertiaryLabelColor
        label.wantsLayer = true
        label.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        label.layer?.cornerRadius = 4
        label.sizeToFit()
        var frame = label.frame
        frame.size.width += 10
        frame.size.height = 18
        label.frame = frame
        return label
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
        guard app != nil else { return }
        let directory = cachedConfig.resolvedOutputDirectory
        let generation = UUID()
        scanGeneration = generation

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var items = RecordingItem.scanDirectoryFast(directory)
            RecordingItem.enrichMetadata(items: &items, directoryPath: directory)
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
                self.allItems = items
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
        guard tab.showsMediaDetail || tab == .persons else { return }
        let generation = UUID()
        filterGeneration = generation
        let openingPath = mediaPathToOpen
        let candidates = tab == .persons ? allItems : allItems.filter { $0.isImported == (tab == .files) }
        let query = searchField.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        let personIds = tab == .files ? [] : filteredPersonIds

        if query.isEmpty, personIds.isEmpty {
            displayMediaList(candidates, selectedPath: openingPath ?? selectionByTab[tab])
            mediaPathToOpen = nil
            return
        }

        let registry = app?.pipeline?.speakerRegistry
        let hostId = registry?.allSpeakers().first(where: \.isHost)?.id
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let results = Self.filterItems(
                candidates, text: query.isEmpty ? nil : query, personIds: personIds, hostId: hostId, registry: registry
            )
            DispatchQueue.main.async { [weak self] in
                guard let self, self.filterGeneration == generation else { return }
                self.mediaPathToOpen = nil
                if let openingPath, !results.contains(where: { $0.mergedPath == openingPath }) {
                    self.searchField.stringValue = ""
                    if tab != .files {
                        self.filteredPersonIds = []
                        self.personsTableView?.reloadData()
                    }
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
                selectedItem = refreshed
                if !isEditingTitle { updateDetailHeader(refreshed) }
            }
        } else {
            tableView.deselectAll(nil)
            updateSelection(itemIndex: -1)
        }
        updateFooter()
    }

    private static func filterItems(
        _ items: [RecordingItem], text: String?, personIds: Set<UUID>, hostId: UUID?,
        registry: SpeakerRegistering? = nil
    ) -> [RecordingItem] {
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return items.filter { item in
            if !personIds.isEmpty {
                let metaPath = PathUtils.metaPath(for: item.mergedPath)
                guard let meta = RecordingMetadataStore.load(from: metaPath),
                      let speakers = meta.speakers else { return false }
                var ids = Set(speakers.values.compactMap(\.registryId))
                if let hostId, speakers["You"] != nil {
                    ids.insert(hostId)
                }
                if personIds.isDisjoint(with: ids), meta.allowsAutomaticNames, let registry {
                    for (label, sm) in speakers where label != "You" && !sm.noAuto {
                        if let id = sm.registryId, registry.speaker(byId: id) != nil { continue }
                        guard let emb = sm.embedding,
                              let match = registry.matchSpeaker(embedding: emb) else { continue }
                        ids.insert(match.entry.id)
                    }
                }
                guard !personIds.isDisjoint(with: ids) else { return false }
            }
            guard let lower = text else { return true }
            if dateFormatter.string(from: item.timestamp).contains(lower) { return true }
            if let title = item.title, title.lowercased().contains(lower) { return true }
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
            showRecordingDetail(item)
        } else {
            selectedItem = nil
            lastPipelineProcessingThis = false
            lastPipelineQueuedThis = false
            updateRegenerateButtonVisibility()
            showEmptyState()
        }
    }

    private func showEmptyState() {
        if isEditingTitle { exitTitleEditMode() }
        if currentTab == .files {
            headerLabel.stringValue = filteredItems.isEmpty ? "No files found" : "No file selected"
        } else {
            headerLabel.stringValue = filteredItems.isEmpty ? "No recordings found" : "No recording selected"
        }
        durationLabel.stringValue = ""
        setBadgesActive(m4a: false, transcript: false, summary: false)
        sourceAppBadge.isHidden = true
        audioPlayerView.stop()
        audioPlayerView.isHidden = true
        contentWebView.loadHTMLString("", baseURL: nil)
        updateProcessButton()
    }

    // MARK: - Process / Skip queue toggle

    func updateProcessButton() {
        guard let button = processSkipButton else { return }
        guard !isEditingTitle, let item = selectedItem else {
            button.isHidden = true
            return
        }
        switch pipelineState(for: item) {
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
        var parts: [String] = []
        if let name = item.importedFilename, let title = item.title, name != title { parts.append(name) }
        if item.title != nil || item.importedFilename != nil {
            let label = item.dateSource == .file ? "File created" : "File date"
            parts.append("\(label): \(item.fullDateTimeString)")
        }
        parts.append(item.durationString ?? "—")
        return parts.joined(separator: " · ")
    }

    func updateDetailHeader(_ item: RecordingItem) {
        headerLabel.stringValue = item.title ?? item.importedFilename ?? item.fullDateTimeString
        updateRegenerateButtonVisibility()
        updateProcessButton()

        durationLabel.stringValue = detailString(for: item)
        durationLabel.toolTip = item.importedPath ?? item.importedFilename

        setBadgesActive(m4a: item.hasAudio, transcript: item.hasTranscript, summary: item.hasSummary)

        if let appName = item.sourceAppName {
            sourceAppBadge.stringValue = appName
            badgeActiveStates.sourceApp = true
            applyBadgeStyle(sourceAppBadge, active: true)
            sourceAppBadge.isHidden = false
        } else {
            badgeActiveStates.sourceApp = false
            sourceAppBadge.isHidden = true
        }
    }

    private func showRecordingDetail(_ item: RecordingItem) {
        if isEditingTitle { exitTitleEditMode() }
        updateDetailHeader(item)

        if item.hasAudio {
            audioPlayerView.loadFile(path: item.mergedPath)
            audioPlayerView.isHidden = false
        } else {
            audioPlayerView.stop()
            audioPlayerView.isHidden = true
        }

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
            for i in allItems.indices where allItems[i].mergedPath == update.mergedPath {
                allItems[i].duration = update.duration
            }
            for i in filteredItems.indices where filteredItems[i].mergedPath == update.mergedPath {
                filteredItems[i].duration = update.duration
            }
            if selectedItem?.mergedPath == update.mergedPath {
                selectedItem?.duration = update.duration
                if let item = selectedItem {
                    durationLabel.stringValue = detailString(for: item)
                }
            }
        }

        tableView.reloadData()

        if let selectedPath = selectedItem?.mergedPath, let row = tableRowForMergedPath(selectedPath) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    private func setBadgesActive(m4a: Bool, transcript: Bool, summary: Bool) {
        badgeActiveStates.m4a = m4a
        badgeActiveStates.transcript = transcript
        badgeActiveStates.summary = summary
        applyBadgeStyle(m4aBadge, active: m4a)
        applyBadgeStyle(transcriptBadge, active: transcript)
        applyBadgeStyle(summaryBadge, active: summary)
    }

    private func reapplyBadgeColors() {
        applyBadgeStyle(m4aBadge, active: badgeActiveStates.m4a)
        applyBadgeStyle(transcriptBadge, active: badgeActiveStates.transcript)
        applyBadgeStyle(summaryBadge, active: badgeActiveStates.summary)
        applyBadgeStyle(sourceAppBadge, active: badgeActiveStates.sourceApp)
    }

    private func applyBadgeStyle(_ label: NSTextField, active: Bool) {
        if active {
            label.textColor = BrandColors.accent
            label.layer?.backgroundColor = BrandColors.accent.withAlphaComponent(0.12).cgColor
        } else {
            label.textColor = .tertiaryLabelColor
            label.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        }
    }

    // MARK: - Content loading

    // MARK: - Content Cache (delegated to RecordingContentCache)

    public static func preloadContent(for mergedPath: String, registry: SpeakerRegistering? = nil, hostName: String? = nil) {
        RecordingContentCache.preload(for: mergedPath, registry: registry, hostName: hostName)
    }

    func loadContentForSelectedTab() {
        updateSpeakerBarConstraints(visible: speakerSidebarModel?.groups.isEmpty == false)
        guard let item = selectedItem else { return }
        let tab = segmentedControl?.selectedSegment ?? 0
        let cacheKey = RecordingContentCache.key(for: item.mergedPath, tab: tab)

        if tab != 2, let cached = RecordingContentCache.get(forKey: cacheKey) {
            contentWebView.loadHTMLString(cached, baseURL: nil)
            return
        }

        contentWebView.loadHTMLString(RecordingTabRenderer.emptyState("Loading\u{2026}"), baseURL: nil)

        let summaryPath = item.summaryPath
        let transcriptPath = item.transcriptPath
        let hasSummary = item.hasSummary
        let hasTranscript = item.hasTranscript
        let mergedPath = item.mergedPath

        let pipelineProcessingThis = lastPipelineProcessingThis

        let hostName = app?.config.hostName
        let pipeline = app?.pipeline

        // One ordered render step; splitting it would scatter the weak-self handoff.
        // swiftlint:disable:next closure_body_length
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let pipelineQueuedThis = pipeline?.cachedStatus.queuedResummarizePaths.contains(mergedPath) ?? false
            let waitingForMemory = !(pipeline?.cachedStatus.summaryMemoryAvailable ?? true)
            let metaPath = PathUtils.metaPath(for: mergedPath)
            let metadata = RecordingMetadataStore.load(from: metaPath)
            let info = SpeakerNameResolver.resolveWithColors(
                metadata: metadata, registry: self?.app?.pipeline?.speakerRegistry, hostName: hostName)
            let speakerNames = info?.mapValues(\.displayName)
            let speakerColors = info?.compactMapValues(\.color)
            let fm = FileManager.default
            let hasSummaryNow = hasSummary || fm.fileExists(atPath: summaryPath)
            let hasTranscriptNow = hasTranscript || fm.fileExists(atPath: transcriptPath)

            let html: String
            switch tab {
            case 0: html = RecordingTabRenderer.renderSummaryTab(
                    hasSummary: hasSummaryNow, summaryPath: summaryPath,
                    pipelineProcessingThis: pipelineProcessingThis, pipelineQueuedThis: pipelineQueuedThis,
                    terminal: metadata?.processing?.terminal, terminalReason: metadata?.processing?.lastReason,
                    waitingForMemory: waitingForMemory)
            case 1: html = RecordingTabRenderer.renderTranscriptTab(
                    hasTranscript: hasTranscriptNow, transcriptPath: transcriptPath,
                    speakerNames: speakerNames, speakerColors: speakerColors, pipelineProcessingThis: pipelineProcessingThis)
            case 2: html = RecordingTabRenderer.renderMetaTab(metadata: metadata, date: item.timestamp)
            default: html = ""
            }

            DispatchQueue.main.async { [weak self] in
                if tab != 2, !pipelineProcessingThis, !pipelineQueuedThis, !waitingForMemory {
                    RecordingContentCache.set(html, forKey: cacheKey)
                }
                guard let self,
                      self.selectedItem?.mergedPath == mergedPath
                else { return }
                self.contentWebView.loadHTMLString(html, baseURL: nil)
            }
        }
    }

    // MARK: - Footer

    private func updateFooter() {
        if isImportingMedia {
            windowStatusLabel?.stringValue = "Importing audio or video…"
            return
        }

        let tab = currentTab
        let count = filteredItems.count
        let noun = tab == .files
            ? (count == 1 ? "file" : "files")
            : (count == 1 ? "recording" : "recordings")
        let bytes: Int64
        switch tab {
        case .files: bytes = mediaBytes.files
        case .recordings: bytes = mediaBytes.recordings
        default: bytes = mediaBytes.recordings + mediaBytes.files
        }
        let size = bytes > 0 ? DiagnosticReporter.formatBytes(bytes) : "0 MB"
        windowStatusLabel?.stringValue = "\(count) \(noun) · \(size)"
    }

    // MARK: - Actions

    @objc private func searchChanged() {
        mediaPathToOpen = nil
        applyFilter()
    }

    @objc private func tabChanged() {
        loadContentForSelectedTab()
    }

    @objc private func copyContent() {
        contentWebView.evaluateJavaScript("document.body.innerText") { result, _ in
            guard let text = result as? String, !text.isEmpty else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    @objc private func copyFilePath() {
        guard let item = selectedItem else { return }
        let tab = segmentedControl?.selectedSegment ?? 0
        let path: String
        switch tab {
        case 0: path = item.summaryPath
        case 1: path = item.transcriptPath
        case 2: path = PathUtils.metaPath(for: item.mergedPath)
        default: return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    @objc private func openInChatGPT() {
        guard let item = selectedItem, item.hasTranscript else { return }

        guard let result = try? SRTParser.parse(contentsOf: item.transcriptPath) else { return }
        if result.segments.isEmpty { return }

        var lines = [String]()
        lines.reserveCapacity(result.segments.count)
        let hostName = app?.config.hostName
        for seg in result.segments {
            let speaker = Summarizer.humanReadableLabel(seg.speaker, hostName: hostName)
            lines.append("[\(speaker)] \(seg.text)")
        }
        let transcript = lines.joined(separator: "\n")

        let prompt = """
        You are an expert conversation analyst. Below is an automatically transcribed recording.

        IMPORTANT CONTEXT:
        - This transcript was generated by a local speech-to-text model. \
        Expect transcription errors: misheard words, wrong punctuation, \
        missing or garbled words.
        - Speaker labels (Speaker 1, Speaker 2, etc.) may be INCORRECT: \
        the same person might appear under multiple labels, or different \
        people might share one label. Use context clues (topic, speaking \
        style, names mentioned) to determine who is actually speaking.
        - The transcript quality is imperfect — use your intelligence to \
        reconstruct what was likely said.

        YOUR TASK:
        1. First, determine the TYPE of conversation (work meeting, \
        daily standup, interview, podcast, friendly chat, doctor \
        consultation, coaching session, lecture, negotiation, etc.)
        2. Then produce a summary ADAPTED to that type:
           - Work meeting / standup → Structured summary with decisions, action items (who/what/when), open questions
           - Interview (job/media) → Key topics discussed, strengths/concerns, notable quotes
           - Podcast / panel discussion → Topic breakdown with key points per topic, notable quotes
           - Friendly conversation → Brief retelling of what was discussed, mood/tone
           - Consultation (medical/legal/coaching) → Recommendations given, action items, follow-ups
           - Lecture / presentation → Main thesis, key points, Q&A highlights
           - Negotiation → Positions of each side, agreements reached, outstanding issues
           - Other → Use your best judgment for the most useful format
        3. Start your response with a one-line label: "Type: ..."
        4. Write the summary in the same language as the conversation.
        5. If speakers mention their names, use real names instead of generic labels.

        TRANSCRIPT:
        """

        let maxEncodedLength = 60_000
        let suffix = "\n\n[...transcript truncated due to length...]"

        let fullText = prompt + "\n" + transcript
        // compile-time constant URL, cannot fail
        // swiftlint:disable:next force_unwrapping
        var components = URLComponents(string: "https://chatgpt.com/")!
        components.queryItems = [URLQueryItem(name: "q", value: fullText)]

        if let url = components.url, url.absoluteString.count <= maxEncodedLength {
            NSWorkspace.shared.open(url)
            return
        }

        var lo = 0
        var hi = transcript.count
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            let trimmed = String(transcript.prefix(mid)) + suffix
            components.queryItems = [URLQueryItem(name: "q", value: prompt + "\n" + trimmed)]
            if let url = components.url, url.absoluteString.count <= maxEncodedLength {
                lo = mid
            } else {
                hi = mid - 1
            }
        }

        let trimmed = String(transcript.prefix(lo)) + suffix
        components.queryItems = [URLQueryItem(name: "q", value: prompt + "\n" + trimmed)]
        guard let url = components.url else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func resummarize() {
        guard let item = selectedItem, item.hasTranscript else { return }
        guard app != nil else { return }

        let config = cachedConfig

        if let existing = resummarizePopover, existing.isShown {
            existing.close()
            resummarizePopover = nil
            return
        }

        showResummarizePopover(for: item, config: config)
    }

    // MARK: - Re-summarize Popover

    private static let summaryLanguages: [(name: String, code: String?)] = [
        ("Auto", nil), ("English", "en"), ("Russian", "ru"),
        ("German", "de"), ("Spanish", "es"), ("French", "fr"), ("Chinese", "zh")
    ]

    private func showResummarizePopover(for item: RecordingItem, config: Config) {
        let metaPath = PathUtils.metaPath(for: item.mergedPath)
        let meta = RecordingMetadataStore.load(from: metaPath)
        let currentModel: String
        let currentLanguage: String?

        if let s = meta?.summary {
            currentModel = s.model
            currentLanguage = s.language
        } else {
            currentModel = config.summaryModel
            currentLanguage = config.summaryLanguage
        }

        let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 166))

        var yOffset: CGFloat = 136

        let modelLabel = NSTextField(labelWithString: "Model:")
        modelLabel.font = .systemFont(ofSize: 11, weight: .medium)
        modelLabel.textColor = .secondaryLabelColor
        modelLabel.frame = NSRect(x: 16, y: yOffset, width: 60, height: 17)
        contentView.addSubview(modelLabel)

        let modelPopup = NSPopUpButton(frame: NSRect(x: 80, y: yOffset - 2, width: 184, height: 22), pullsDown: false)
        modelPopup.font = .systemFont(ofSize: 11)
        for (i, m) in Config.summaryModelChoices.enumerated() {
            modelPopup.addItem(withTitle: m.name)
            if m.id == currentModel { modelPopup.selectItem(at: i) }
        }
        contentView.addSubview(modelPopup)
        popoverModelPopup = modelPopup

        yOffset -= 32

        let langLabel = NSTextField(labelWithString: "Language:")
        langLabel.font = .systemFont(ofSize: 11, weight: .medium)
        langLabel.textColor = .secondaryLabelColor
        langLabel.frame = NSRect(x: 16, y: yOffset, width: 60, height: 17)
        contentView.addSubview(langLabel)

        let langPopup = NSPopUpButton(frame: NSRect(x: 80, y: yOffset - 2, width: 184, height: 22), pullsDown: false)
        langPopup.font = .systemFont(ofSize: 11)
        for (i, l) in Self.summaryLanguages.enumerated() {
            langPopup.addItem(withTitle: l.name)
            if l.code == currentLanguage { langPopup.selectItem(at: i) }
        }
        contentView.addSubview(langPopup)
        popoverLanguagePopup = langPopup

        yOffset -= 40

        let resetButton = NSButton(title: "Use App Settings", target: self, action: #selector(popoverResetDefaults))
        resetButton.bezelStyle = .rounded
        resetButton.font = .systemFont(ofSize: 11)
        resetButton.frame = NSRect(x: 16, y: yOffset, width: 120, height: 24)
        contentView.addSubview(resetButton)

        let goButton = NSButton(title: "Re-summarize", target: self, action: #selector(popoverResummarize))
        goButton.bezelStyle = .rounded
        goButton.font = .systemFont(ofSize: 11, weight: .semibold)
        goButton.contentTintColor = BrandColors.accent
        goButton.frame = NSRect(x: 164, y: yOffset, width: 100, height: 24)
        goButton.keyEquivalent = "\r"
        contentView.addSubview(goButton)

        let vc = NSViewController()
        vc.view = contentView

        let popover = NSPopover()
        popover.contentViewController = vc
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 280, height: 198)

        resummarizePopover = popover
        if let anchor = contentWebView {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        }
    }

    @objc private func popoverResetDefaults() {
        guard let app else { return }
        let config = app.config

        if let popup = popoverModelPopup {
            if let idx = Config.summaryModelChoices.firstIndex(where: { $0.id == config.summaryModel }) {
                popup.selectItem(at: idx)
            }
        }
        if let popup = popoverLanguagePopup {
            if let idx = Self.summaryLanguages.firstIndex(where: { $0.code == config.summaryLanguage }) {
                popup.selectItem(at: idx)
            }
        }
    }

    @objc private func popoverResummarize() {
        guard let item = selectedItem, item.hasTranscript else { return }
        guard let app else { return }

        let modelIdx = popoverModelPopup?.indexOfSelectedItem ?? 0
        let modelID = modelIdx < Config.summaryModelChoices.count ? Config.summaryModelChoices[modelIdx].id : Config.defaultSummaryModel

        let langIdx = popoverLanguagePopup?.indexOfSelectedItem ?? 0
        let language: String? = langIdx < Self.summaryLanguages.count ? Self.summaryLanguages[langIdx].code : nil

        let prompt = app.config.summaryPrompt

        resummarizePopover?.close()
        resummarizePopover = nil

        let mergedPath = item.mergedPath
        let srtPath = item.transcriptPath
        let summaryPath = item.summaryPath
        let debugPath = PathUtils.summaryDebugPath(for: mergedPath)

        let settings = RecordingMetadata.SummarySettings(
            model: modelID,
            language: language,
            customPrompt: prompt == .custom ? app.config.summaryCustomPrompt : nil
        )

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let fm = FileManager.default
            try? fm.removeItem(atPath: summaryPath)
            try? fm.removeItem(atPath: debugPath)

            let metaPath = PathUtils.metaPath(for: mergedPath)
            RecordingMetadataStore.clearPipelineTitleIfNotUserEdited(at: metaPath)

            DispatchQueue.main.async { [weak self] in
                RecordingContentCache.invalidate(for: mergedPath)
                self?.refreshList()
                self?.loadContentForSelectedTab()
            }

            app.resummarizeRecording(mergedPath: mergedPath, srtPath: srtPath, settings: settings)
        }
    }

    @objc private func deleteAudioOnly() {
        guard let item = selectedItem, item.hasAudio else { return }
        let mergedPath = item.mergedPath

        audioPlayerView.stop()
        audioPlayerView.isHidden = true

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            AudioCleanup.deleteAudio(mergedPath: mergedPath)
            DispatchQueue.main.async { [weak self] in
                self?.refreshList()
            }
        }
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

    // MARK: - Re-transcribe Popover

    @objc private func retranscribe() {
        guard let item = selectedItem, item.hasAudio else { return }
        guard app != nil else { return }

        if let existing = retranscribePopover, existing.isShown {
            existing.close()
            retranscribePopover = nil
            return
        }
        showRetranscribePopover(for: item, config: cachedConfig)
    }

    private func showRetranscribePopover(for item: RecordingItem, config: Config) {
        let meta = RecordingMetadataStore.load(from: PathUtils.metaPath(for: item.mergedPath))
        let currentModel = meta?.stt?.model ?? config.sttModel.rawValue
        let currentLanguage = meta?.stt?.language ?? config.sttLanguage

        let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 166))
        var yOffset: CGFloat = 136

        let modelLabel = NSTextField(labelWithString: "Model:")
        modelLabel.font = .systemFont(ofSize: 11, weight: .medium)
        modelLabel.textColor = .secondaryLabelColor
        modelLabel.frame = NSRect(x: 16, y: yOffset, width: 60, height: 17)
        contentView.addSubview(modelLabel)

        let modelPopup = NSPopUpButton(frame: NSRect(x: 80, y: yOffset - 2, width: 184, height: 22), pullsDown: false)
        modelPopup.font = .systemFont(ofSize: 11)
        for (i, m) in STTModel.allCases.enumerated() {
            modelPopup.addItem(withTitle: m.displayName)
            modelPopup.lastItem?.representedObject = m.rawValue
            if m.rawValue == currentModel { modelPopup.selectItem(at: i) }
        }
        contentView.addSubview(modelPopup)
        retranscribeModelPopup = modelPopup

        yOffset -= 32

        let langLabel = NSTextField(labelWithString: "Language:")
        langLabel.font = .systemFont(ofSize: 11, weight: .medium)
        langLabel.textColor = .secondaryLabelColor
        langLabel.frame = NSRect(x: 16, y: yOffset, width: 60, height: 17)
        contentView.addSubview(langLabel)

        let langPopup = NSPopUpButton(frame: NSRect(x: 80, y: yOffset - 2, width: 184, height: 22), pullsDown: false)
        langPopup.font = .systemFont(ofSize: 11)
        for (i, lang) in SupportedLanguages.all.enumerated() {
            langPopup.addItem(withTitle: lang.name)
            langPopup.lastItem?.representedObject = lang.code as Any?
            if lang.code == currentLanguage { langPopup.selectItem(at: i) }
        }
        contentView.addSubview(langPopup)
        retranscribeLanguagePopup = langPopup

        yOffset -= 40

        let resetButton = NSButton(title: "Use App Settings", target: self, action: #selector(popoverRetranscribeResetDefaults))
        resetButton.bezelStyle = .rounded
        resetButton.font = .systemFont(ofSize: 11)
        resetButton.frame = NSRect(x: 16, y: yOffset, width: 120, height: 24)
        contentView.addSubview(resetButton)

        let goButton = NSButton(title: "Re-transcribe", target: self, action: #selector(popoverRetranscribe))
        goButton.bezelStyle = .rounded
        goButton.font = .systemFont(ofSize: 11, weight: .semibold)
        goButton.contentTintColor = BrandColors.accent
        goButton.frame = NSRect(x: 164, y: yOffset, width: 100, height: 24)
        goButton.keyEquivalent = "\r"
        contentView.addSubview(goButton)

        let vc = NSViewController()
        vc.view = contentView

        let popover = NSPopover()
        popover.contentViewController = vc
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 280, height: 198)

        retranscribePopover = popover
        if let anchor = contentWebView {
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        }
    }

    @objc private func popoverRetranscribeResetDefaults() {
        guard let app else { return }
        let config = app.config
        if let popup = retranscribeModelPopup,
           let idx = STTModel.allCases.firstIndex(where: { $0.rawValue == config.sttModel.rawValue }) {
            popup.selectItem(at: idx)
        }
        if let popup = retranscribeLanguagePopup,
           let idx = SupportedLanguages.all.firstIndex(where: { $0.code == config.sttLanguage }) {
            popup.selectItem(at: idx)
        }
    }

    @objc private func popoverRetranscribe() {
        guard let item = selectedItem, item.hasAudio else { return }
        guard let app else { return }

        let modelID = (retranscribeModelPopup?.selectedItem?.representedObject as? String)
            ?? app.config.sttModel.rawValue
        let language = retranscribeLanguagePopup?.selectedItem?.representedObject as? String

        retranscribePopover?.close()
        retranscribePopover = nil

        let mergedPath = item.mergedPath
        audioPlayerView.stop()

        app.retranscribeRecording(
            mergedPath: mergedPath,
            settings: RecordingMetadata.STTSettings(model: modelID, language: language)
        )
        RecordingContentCache.invalidate(for: mergedPath)
        if selectedItem?.mergedPath == mergedPath {
            selectedItem?.hasTranscript = false
            selectedItem?.hasSummary = false
        }
        lastPipelineProcessingThis = true
        refreshList()
        loadContentForSelectedTab()
    }

    @objc private func deleteRecording() {
        guard let item = selectedItem else { return }

        audioPlayerView.stop()
        audioPlayerView.isHidden = true

        let alert = NSAlert()
        alert.messageText = "Delete Recording?"
        alert.informativeText = "This will move the recording and its associated files to the Trash."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let mergedPath = item.mergedPath
        let fm = FileManager.default

        let mergedURL = URL(fileURLWithPath: mergedPath)
        let prefix = PathUtils.timestampPrefix(fromMergedFilename: mergedURL.lastPathComponent)
        let dirURL = mergedURL.deletingLastPathComponent()

        var filesToTrash: [String] = []
        if let contents = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil) {
            for fileURL in contents where fileURL.lastPathComponent.hasPrefix(prefix) {
                filesToTrash.append(fileURL.path)
            }
        } else {
            filesToTrash.append(mergedPath)
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            for path in filesToTrash {
                try? fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                RecordingContentCache.invalidate(for: mergedPath)
                self.allItems.removeAll { $0.mergedPath == mergedPath }
                self.selectionByTab = self.selectionByTab.filter { $0.value != mergedPath }
                self.refreshList()
                self.applyFilter()
            }
        }
    }

    @objc private func openOutputFolder() {
        NSWorkspace.shared.open(URL(fileURLWithPath: cachedConfig.resolvedOutputDirectory))
    }
}

// MARK: - NSSplitViewDelegate

extension RecordingManagerWindow: NSSplitViewDelegate {
    public func splitView(_ splitView: NSSplitView,
                          constrainMinCoordinate proposedMinimumPosition: CGFloat,
                          ofSubviewAt dividerIndex: Int) -> CGFloat {
        guard dividerIndex == 0 else { return proposedMinimumPosition }
        return round(splitView.bounds.width / 6)
    }
}

// MARK: - WKNavigationDelegate

extension RecordingManagerWindow: WKNavigationDelegate {
    public func webView(
        _: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url, url.scheme == "speaker" {
            let encoded = String(url.absoluteString.dropFirst("speaker:".count))
            showSpeakerInSidebar(label: encoded.removingPercentEncoding ?? encoded)
            decisionHandler(.cancel)
            return
        }
        if navigationAction.navigationType == .other {
            decisionHandler(.allow)
        } else {
            if let url = navigationAction.request.url, url.scheme == "http" || url.scheme == "https" {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }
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
        case Self.viewModeID:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "View"
            let segmented = NSSegmentedControl(
                labels: ["Home", "Recordings", "Files", "Persons", "Settings"],
                trackingMode: .selectOne,
                target: self,
                action: #selector(topLevelModeChanged)
            )
            segmented.selectedSegment = initialTab.rawValue
            segmented.segmentStyle = .automatic
            segmented.setWidth(70, forSegment: Tab.home.rawValue)
            segmented.setWidth(90, forSegment: Tab.recordings.rawValue)
            segmented.setWidth(55, forSegment: Tab.files.rawValue)
            segmented.setWidth(70, forSegment: Tab.persons.rawValue)
            segmented.setWidth(75, forSegment: Tab.settings.rawValue)
            item.view = segmented
            toolbarSegmented = segmented
            return item
        case Self.importID:
            let item = NSToolbarItem(itemIdentifier: itemIdentifier)
            item.label = "Import…"
            item.toolTip = "Import audio or video files (⌘I)"
            item.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: "Import")
            item.isBordered = true
            item.target = self
            item.action = #selector(importMediaFromToolbar)
            return item
        default:
            return nil
        }
    }

    public func toolbarDefaultItemIdentifiers(_ _: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.viewModeID, .flexibleSpace, Self.importID]
    }

    public func toolbarAllowedItemIdentifiers(_ _: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.viewModeID, .flexibleSpace, Self.importID]
    }

    @objc func importMediaFromToolbar() {
        guard !isImportingMedia, let window, window.attachedSheet == nil else { return }
        MediaImportPanel.present(in: window) { [weak self] urls in
            self?.importMedia(urls)
        }
    }

    func importMedia(_ urls: [URL]) {
        guard let app, !isImportingMedia, !urls.isEmpty else { return }
        select(.files)
        isImportingMedia = true
        updateFooter()

        Task { @MainActor in
            var firstRecordingID: String?
            var failures: [String] = []
            for url in urls {
                do {
                    let id = try await app.importMediaFile(at: url, requiresTranscription: false)
                    firstRecordingID = firstRecordingID ?? id
                } catch {
                    failures.append(error.localizedDescription)
                }
            }
            isImportingMedia = false
            updateFooter()
            refreshListPreservingSelection(openingRecordingID: firstRecordingID)

            guard !failures.isEmpty, let window, window.isVisible else { return }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = failures.count == 1 ? "Couldn’t import a file" : "Couldn’t import some files"
            alert.informativeText = failures.joined(separator: "\n")
            await alert.beginSheetModal(for: window)
        }
    }
}

// MARK: - AppearanceAwareView

private final class AppearanceAwareView: NSView {
    var onAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}
