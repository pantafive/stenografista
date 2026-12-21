import AppKit
import ServiceManagement

public final class StatusBarController: NSObject {
    private let statusItem: NSStatusItem
    private let app: App
    private var appState: AppState?

    // swiftlint:disable implicitly_unwrapped_optional
    // Assigned unconditionally in setupMenu(), called from init().
    private var statusMenuItem: NSMenuItem!
    private var endedCallMenuItem: NSMenuItem!
    private var toggleMenuItem: NSMenuItem!
    private var discardMenuItem: NSMenuItem!
    private var startRecordingMenuItem: NSMenuItem!
    private var lastDecisionMenuItem: NSMenuItem!
    private var extensionSeparator: NSMenuItem!
    private var extensionNoteItem: NSMenuItem!
    private var extensionGetItem: NSMenuItem!
    private var extensionDismissItem: NSMenuItem!

    private var wasRecording = false
    private var wasPendingConsent = false
    private var confirmationPanel: ConfirmationPanel?
    private var discardPanel: ConfirmationPanel?
    private var recordingManagerWindow: RecordingManagerWindow?
    private lazy var settingsViewController = SettingsViewController(app: app)
    private lazy var callStatus = StatusItemController(actions: self)
    private var consentApp: TriggeringApp?
    private var presentation = AppControlPresentation.starting
    private var recordingStartedAt: Date?
    private var quitInProgress = false
    private var updatesItem: NSMenuItem?
    private static let checkForUpdatesTitle = "Check for Updates\u{2026}"
    private var headerTimer: Timer?

    private var errorHeaderItem: NSMenuItem!
    private var errorMenuItems: [NSMenuItem] = []
    private var errorTrailingSeparator: NSMenuItem!
    // swiftlint:enable implicitly_unwrapped_optional

    // MARK: - Recording icon animation

    private var animationTimer: Timer?

    public init(app: App) {
        self.app = app
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        setupMenu()
        setupMainMenu()

        DispatchQueue.main.async { [weak self] in self?.updateUI() }

        app.onStateChange = { [weak self] state in
            DispatchQueue.main.async {
                self?.appState = state
                self?.updateErrorSection()
                self?.updateUI()
            }
        }

        app.onError = { title, body in
            Log.info("[\(title)] \(body)", tag: "Error")
        }

        app.autoUpdater?.onUpdateFound = { [weak self] version in
            DispatchQueue.main.async {
                self?.updatesItem?.title = "Update Available (v\(version))\u{2026}"
            }
        }

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(appearanceChanged),
            name: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil
        )
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
    }

    @objc private func appearanceChanged() {
        DispatchQueue.main.async { [weak self] in self?.updateUI() }
    }

    // MARK: - Menu Setup

    private func setupMenu() {
        let menu = NSMenu()
        menu.delegate = self

        let openItem = NSMenuItem(title: "Open Stenografista", action: #selector(showHome), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        statusMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        endedCallMenuItem = disabledItem("")
        endedCallMenuItem.isHidden = true
        menu.addItem(endedCallMenuItem)

        lastDecisionMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        lastDecisionMenuItem.isEnabled = false
        lastDecisionMenuItem.isHidden = true
        menu.addItem(lastDecisionMenuItem)

        menu.addItem(.separator())

        errorHeaderItem = NSMenuItem(title: "Errors", action: nil, keyEquivalent: "")
        errorHeaderItem.isEnabled = false
        errorHeaderItem.isHidden = true
        menu.addItem(errorHeaderItem)

        errorTrailingSeparator = NSMenuItem.separator()
        errorTrailingSeparator.isHidden = true
        menu.addItem(errorTrailingSeparator)

        toggleMenuItem = NSMenuItem(title: "Stop Recording", action: #selector(toggleMonitoring), keyEquivalent: "r")
        toggleMenuItem.target = self
        toggleMenuItem.isHidden = true
        menu.addItem(toggleMenuItem)

        discardMenuItem = NSMenuItem(title: "Discard Recording\u{2026}", action: #selector(discardRecording), keyEquivalent: "")
        discardMenuItem.target = self
        discardMenuItem.isHidden = true
        menu.addItem(discardMenuItem)

        startRecordingMenuItem = NSMenuItem(title: "Start Recording", action: #selector(manualStartRecording), keyEquivalent: "r")
        startRecordingMenuItem.target = self
        startRecordingMenuItem.isHidden = true
        menu.addItem(startRecordingMenuItem)

        extensionSeparator = NSMenuItem.separator()
        extensionNoteItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        extensionNoteItem.isEnabled = false
        extensionGetItem = NSMenuItem(title: "", action: #selector(getBrowserExtension), keyEquivalent: "")
        extensionDismissItem = NSMenuItem(title: "Don\u{2019}t Suggest Again", action: #selector(dismissExtensionHint),
                                          keyEquivalent: "")
        for item in extensionItems {
            item.target = self
            item.isHidden = true
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings\u{2026}", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let updatesItem = NSMenuItem(title: Self.checkForUpdatesTitle, action: #selector(checkForUpdates), keyEquivalent: "")
        updatesItem.target = self
        menu.addItem(updatesItem)
        self.updatesItem = updatesItem

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit Stenografista", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        let accent = NSColor(named: "AccentColor") ?? BrandColors.accent
        endedCallMenuItem.image = NSImage(systemSymbolName: "phone.down.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium).applying(.init(paletteColors: [accent])))
        let icons: [(NSMenuItem, String?, NSColor?)] = [
            (openItem, "macwindow", nil),
            (statusMenuItem, nil, nil),
            (endedCallMenuItem, nil, nil),
            (lastDecisionMenuItem, nil, nil),
            (errorHeaderItem, "exclamationmark.triangle", accent),
            (startRecordingMenuItem, "circle.fill", accent),
            (toggleMenuItem, "stop.fill", accent),
            (discardMenuItem, "xmark", accent),
            (extensionNoteItem, nil, nil),
            (extensionGetItem, "puzzlepiece.extension", nil),
            (extensionDismissItem, "eye.slash", nil),
            (settingsItem, "gearshape", nil),
            (updatesItem, "arrow.down.circle", nil),
            (quit, "power", nil)
        ]
        for (item, symbol, tint) in icons {
            AccentMenuItemView.install(on: item, symbol: symbol, tint: tint)
        }

        if let defaultIcon = Self.loadStatusBarIcon() {
            statusItem.button?.image = defaultIcon
        } else if let fallback = NSImage(systemSymbolName: "mic", accessibilityDescription: "Stenografista") {
            fallback.isTemplate = true
            statusItem.button?.image = fallback
        }
        refreshStatusHeader()

        statusItem.menu = menu
    }

    // MARK: - Main Menu (NSApp.mainMenu)

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: "")
        appMenu.addItem(withTitle: "About Stenografista", action: #selector(showAbout), keyEquivalent: "")
            .target = self
        appMenu.addItem(withTitle: Self.checkForUpdatesTitle, action: #selector(checkForUpdates), keyEquivalent: "")
            .target = self
        appMenu.addItem(.separator())
        let settingsItem = appMenu.addItem(
            withTitle: "Settings\u{2026}",
            action: #selector(openSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Stenografista", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(
            withTitle: "Hide Others",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let quitItem = appMenu.addItem(
            withTitle: "Quit Stenografista",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Import\u{2026}", action: #selector(importMedia), keyEquivalent: "i")
            .target = self
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        mainMenu.addItem(submenuItem(fileMenu))

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Find\u{2026}", action: #selector(focusSearchField), keyEquivalent: "f")
            .target = self
        mainMenu.addItem(submenuItem(editMenu))

        let viewMenu = NSMenu(title: "View")
        let tabs: [(String, RecordingManagerWindow.Tab, String)] = [
            ("Recordings", .recordings, "1"), ("Imported", .imported, "2"), ("People", .people, "3")
        ]
        for (title, tab, shortcut) in tabs {
            let item = viewMenu.addItem(withTitle: title, action: #selector(selectTab(_:)), keyEquivalent: shortcut)
            item.target = self
            item.tag = tab.rawValue
        }
        mainMenu.addItem(submenuItem(viewMenu))

        let recordingMenu = NSMenu(title: "Recording")
        recordingMenu.addItem(withTitle: "Start Recording", action: #selector(toggleRecording), keyEquivalent: "r")
            .target = self
        recordingMenu.addItem(withTitle: "Discard Recording\u{2026}", action: #selector(discardRecording), keyEquivalent: "")
            .target = self
        recordingMenu.addItem(withTitle: "Ignore This Call", action: #selector(ignoreCall), keyEquivalent: "")
            .target = self
        mainMenu.addItem(submenuItem(recordingMenu))

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        mainMenu.addItem(submenuItem(windowMenu))
        NSApp.windowsMenu = windowMenu

        let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(withTitle: "Stenografista Website", action: #selector(openWebsite), keyEquivalent: "")
            .target = self
        mainMenu.addItem(submenuItem(helpMenu))
        NSApp.helpMenu = helpMenu

        NSApp.mainMenu = mainMenu
    }

    private func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    @objc private func selectTab(_ sender: NSMenuItem) {
        guard let tab = RecordingManagerWindow.Tab(rawValue: sender.tag) else { return }
        mainWindow.show(tab: tab)
    }

    @objc private func openWebsite() {
        NSWorkspace.shared.open(AboutViewController.websiteURL)
    }

    @objc private func importMedia() {
        mainWindow.show(tab: .imported)
        mainWindow.chooseFilesToImport()
    }

    public func importOpenedFiles(_ urls: [URL]) -> Bool {
        let media = MediaImportPanel.importableURLs(urls)
        guard !media.isEmpty else { return false }
        mainWindow.show(tab: .imported)
        mainWindow.importMedia(media)
        return true
    }

    @objc private func openSettings() {
        mainWindow.showSettings()
    }

    @objc private func checkForUpdates() {
        app.autoUpdater?.triggerUpdateCheck()
    }

    @objc private func focusSearchField() {
        let window = mainWindow
        window.show(tab: window.currentTab == .imported ? .imported : .recordings)
        window.window?.makeFirstResponder(window.searchField)
    }

    // MARK: - UI Updates

    private func updateUI() {
        guard let s = appState else { return }

        let state = s.state
        let isPendingConsent = state == .pendingConsent
        let isRecording = state == .recording || state == .stopping

        handleStateTransitions(isPendingConsent: isPendingConsent, isRecording: isRecording)
        if isRecording, !wasRecording {
            recordingStartedAt = Date()
        } else if !isRecording {
            recordingStartedAt = nil
        }
        wasPendingConsent = isPendingConsent
        wasRecording = isRecording

        presentation = AppControlPresentation(s)
        discardMenuItem.isHidden = !presentation.canDiscard
        startRecordingMenuItem.isHidden = !presentation.canStart
        lastDecisionMenuItem.attributedTitle = StatusMenuHeader.note(presentation.lastDecisionTitle ?? "")
        lastDecisionMenuItem.isHidden = presentation.lastDecisionTitle == nil
        toggleMenuItem.title = presentation.stopTitle
        toggleMenuItem.toolTip = presentation.stopToolTip
        refreshStatusHeader()
        toggleMenuItem.isHidden = !presentation.showsStop
        if s.state == .idle, s.isTranscribing {
            Log.info("Transcription status: \(presentation.statusTitle) (progress: \(s.progressStatus?.compactText ?? "nil"))", tag: "StatusBar")
        }

        updateStatusBarIcon(s)
        updateCallStatus()
    }

    private func updateCallStatus() {
        let consentName = appState?.state == .pendingConsent ? consentApp?.name : nil
        callStatus.update(state: appState, consentAppName: consentName, recordingStartedAt: recordingStartedAt)
    }

    private func handleStateTransitions(isPendingConsent: Bool, isRecording: Bool) {
        if isPendingConsent, !wasPendingConsent {
            showConsentPrompt()
        } else if !isPendingConsent, wasPendingConsent {
            dismissConfirmationPanel()
        } else if !isRecording, wasRecording {
            removeRecordingNotification()
            discardPanel?.dismiss()
            discardPanel = nil
        }
    }

    private func updateStatusBarIcon(_ s: AppState) {
        let state = s.state
        let isActive = (state == .recording || state == .stopping || state == .pendingConsent)
            && !s.isSummarizing && !s.isTranscribing && !s.isMerging

        stopIconAnimation()
        if s.isMerging || s.isSummarizing || s.isTranscribing {
            let symbolName = s.isMerging ? "arrow.triangle.merge"
                : s.isSummarizing ? "text.bubble" : "text.word.spacing"
            if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Stenografista") {
                image.isTemplate = true
                statusItem.button?.image = image
            }
        } else if isActive {
            statusItem.button?.image = Self.makeRecordingIcon()
        } else if let icon = Self.loadStatusBarIcon() {
            statusItem.button?.image = icon
        }
        statusItem.button?.contentTintColor = nil
    }

    // MARK: - Error Section

    private func updateErrorSection() {
        guard let menu = statusItem.menu else { return }

        for item in errorMenuItems {
            menu.removeItem(item)
        }
        errorMenuItems.removeAll()

        let errors = appState.map(AppControlPresentation.listedErrors) ?? []
        errorHeaderItem.isHidden = errors.isEmpty

        let headerIndex = menu.index(of: errorHeaderItem)
        var insertOffset = 1
        for error in errors {
            let item = NSMenuItem(title: AppControlPresentation.errorTitle(error), action: #selector(showErrorDetail(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = error

            AccentMenuItemView.install(on: item)
            menu.insertItem(item, at: headerIndex + insertOffset)
            errorMenuItems.append(item)
            insertOffset += 1
        }
        if appState?.errors.contains(where: { $0.kind == .missingPermissions }) == true {
            let hintItem = NSMenuItem(title: "Open System Settings", action: #selector(openPrivacySettings), keyEquivalent: "")
            hintItem.target = self
            AccentMenuItemView.install(on: hintItem, symbol: "lock.shield")
            menu.insertItem(hintItem, at: headerIndex + insertOffset)
            errorMenuItems.append(hintItem)
        }
        errorTrailingSeparator.isHidden = errorMenuItems.isEmpty
    }

    @objc private func showErrorDetail(_ sender: NSMenuItem) {
        guard let error = sender.representedObject as? AppError else { return }
        presentErrorDetail(error)
    }

    private func presentErrorDetail(_ error: AppError) {
        let alert = NSAlert.branded()
        alert.messageText = error.kind.displayName
        alert.informativeText = error.message
        if let hint = error.hint {
            alert.informativeText += "\n\n" + hint
        }
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Copy")
        let response = alert.runModal()
        if response == .alertSecondButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(error.message, forType: .string)
        }
    }

    @objc private func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy")!)
    }

    // MARK: - Status Bar Icon

    private static func loadStatusBarIcon() -> NSImage? {
        guard let url = Bundle.main.url(forResource: "statusbar-icon-idle@2x", withExtension: "png") else { return nil }
        guard let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        return image
    }

    private static func makeRecordingIcon() -> NSImage {
        guard let url = Bundle.main.url(forResource: "statusbar-icon-recording@2x", withExtension: "png"),
              let image = NSImage(contentsOf: url) else {
            return NSImage(size: NSSize(width: 18, height: 18))
        }
        image.isTemplate = false
        image.size = NSSize(width: 18, height: 18)
        return image
    }

    private func stopIconAnimation() {
        animationTimer?.invalidate()
        animationTimer = nil
        statusItem.button?.contentTintColor = nil
    }

    private func showConsentPrompt() {
        dismissConfirmationPanel()
        consentApp = nil

        detectTriggeringApp { [weak self] triggeringApp in
            guard let self else { return }

            if let triggeringApp, self.app.blacklist.isBlacklisted(bundleID: triggeringApp.bundleID) {
                Log.info("Blacklisted app detected (\(triggeringApp.name)), auto-cancelling consent", tag: "StatusBar")
                self.app.skipExcludedApp(triggeringApp)
                return
            }

            DispatchQueue.main.async {
                guard self.appState?.state == .pendingConsent else { return }
                self.consentApp = triggeringApp
                self.updateCallStatus()

                let panel = ConfirmationPanel(
                    timeout: self.app.consentTimeout,
                    triggeringApp: triggeringApp
                )
                panel.onKeep = { [weak self] in
                    self?.app.approveRecording(triggeringApp: triggeringApp)
                    self?.dismissConfirmationPanel()
                }
                panel.onDiscard = { [weak self] in
                    self?.app.cancelPendingConsent()
                    self?.dismissConfirmationPanel()
                }
                panel.onBlacklist = { [weak self] bundleID, name in
                    self?.app.blacklistAndDiscard(bundleID: bundleID, name: name)
                    self?.dismissConfirmationPanel()
                }
                panel.orderFrontRegardless()
                self.confirmationPanel = panel
            }
        }
    }

    private func detectTriggeringApp(completion: @escaping (TriggeringApp?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let apps = AudioProcessQuery.appsUsingMicInput()

            if apps.count == 1 {
                completion(apps[0])
            } else if apps.count > 1 {
                Log.info("Multiple apps using mic: \(apps.map { $0.name }), picking first", tag: "StatusBar")
                completion(apps[0])
            } else {
                Log.info("No non-self apps found using mic input", tag: "StatusBar")
                completion(nil)
            }
        }
    }

    private func removeRecordingNotification() {
        dismissConfirmationPanel()
    }

    private func dismissConfirmationPanel() {
        confirmationPanel?.dismiss()
        confirmationPanel = nil
    }

    // MARK: - Actions

    @objc private func discardRecording() {
        if NSApp.isActive, let window = recordingManagerWindow?.window, window.isKeyWindow {
            let alert = NSAlert.branded()
            alert.messageText = ConfirmationPanel.Content.discard.title
            alert.informativeText = ConfirmationPanel.Content.discard.detail
            alert.alertStyle = .warning
            alert.addButton(withTitle: ConfirmationPanel.Content.discard.confirmTitle).hasDestructiveAction = true
            alert.addButton(withTitle: ConfirmationPanel.Content.discard.cancelTitle)
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn else { return }
                self?.app.discardRecording()
            }
            return
        }
        discardPanel?.dismiss()
        let panel = ConfirmationPanel(timeout: nil, content: .discard)
        panel.onKeep = { [weak self] in
            self?.app.discardRecording()
            self?.discardPanel = nil
        }
        panel.onDiscard = { [weak self] in self?.discardPanel = nil }
        panel.orderFrontRegardless()
        discardPanel = panel
    }

    @objc private func manualStartRecording() {
        app.manualStartRecording()
    }

    static func confirmMCPPrivacyNotice() -> Bool {
        let noticeKey = "mcpPrivacyNoticeShown"
        guard !UserDefaults.standard.bool(forKey: noticeKey) else { return true }
        let alert = NSAlert.branded()
        alert.messageText = "Share recordings with your AI agent?"
        alert.informativeText = "Any agent you connect to the MCP server can read your transcripts "
            + "and summaries. If that agent uses a cloud model, what it reads is sent to its provider. "
            + "The server itself only accepts local connections with this Mac's access token."
        alert.addButton(withTitle: "Enable")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        UserDefaults.standard.set(true, forKey: noticeKey)
        return true
    }

    @objc private func toggleMonitoring() {
        let currentState = appState?.state ?? .idle

        switch currentState {
        case .pendingConsent:
            app.cancelPendingConsent()
        case .recording, .stopping:
            app.stopRecording()
        case .idle:
            break
        }
    }

    public func showHomeWindow() {
        showHome()
    }

    @objc private func showHome() {
        mainWindow.show()
    }

    private var mainWindow: RecordingManagerWindow {
        if let recordingManagerWindow { return recordingManagerWindow }
        let window = RecordingManagerWindow(app: app)
        window.callStatus = callStatus
        window.settings = settingsViewController
        recordingManagerWindow = window
        return window
    }

    @objc private func toggleRecording() {
        if presentation.showsStop {
            app.stopRecording()
        } else {
            app.manualStartRecording()
        }
    }

    @objc private func ignoreCall() {
        app.cancelPendingConsent()
    }

    @objc private func showRecordings() {
        mainWindow.show(tab: .recordings)
    }

    @objc private func showImported() {
        mainWindow.show(tab: .imported)
    }

    @objc private func showAbout() {
        mainWindow.showAbout()
    }

    @objc private func quitApp() {
        requestQuit()
    }

    public func requestQuit() {
        if quitInProgress {
            Log.info("Quit requested again while stopping — terminating without waiting", tag: "StatusBar")
            NSApplication.shared.terminate(nil)
            return
        }
        recordingManagerWindow?.pausePlayback()
        if let question = quitQuestion(appState) {
            let alert = NSAlert.branded()
            alert.messageText = question.title
            alert.informativeText = question.text
            alert.alertStyle = .warning
            alert.addButton(withTitle: question.confirm)
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }

        quitInProgress = true
        app.stop(waitForTranscription: false) {
            DispatchQueue.main.async {
                NSApplication.shared.terminate(nil)
            }
        }
    }

    public var isQuitting: Bool { quitInProgress }

    public func quitToInstallUpdate() {
        guard !quitInProgress else { return }
        quitInProgress = true
        recordingManagerWindow?.pausePlayback()
        app.stop(waitForTranscription: false) {
            DispatchQueue.main.async {
                NSApplication.shared.terminate(nil)
            }
        }
    }

    private func quitQuestion(_ s: AppState?) -> (title: String, text: String, confirm: String)? {
        guard let s else { return nil }
        if s.state == .recording || s.state == .stopping {
            return ("Recording in Progress", "A call is being recorded. Stop recording and quit?", "Stop & Quit")
        }
        if s.isMerging {
            return ("Merge in Progress", "Audio tracks are being merged. Quit anyway? The merge will be lost.", "Quit")
        }
        if s.isSummarizing {
            return ("Summarization in Progress", "A recording is being summarized. Quit anyway? The summary will be lost.", "Quit")
        }
        if s.isTranscribing {
            return ("Transcription in Progress", "A recording is being transcribed. Quit anyway? Transcription will be lost.", "Quit")
        }
        return nil
    }
}

// MARK: - Dock Menu

extension StatusBarController {
    public func makeDockMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(disabledItem(presentation.statusTitle))
        for error in appState?.errors ?? [] {
            let item = dockItem("\u{26A0} " + AppControlPresentation.errorTitle(error), #selector(showErrorDetail(_:)))
            item.representedObject = error
            menu.addItem(item)
        }
        if presentation.canStart {
            menu.addItem(dockItem("Start Recording", #selector(manualStartRecording)))
        }
        if presentation.showsStop {
            let stop = dockItem(presentation.stopTitle, #selector(toggleMonitoring))
            stop.isEnabled = presentation.canStop
            menu.addItem(stop)
            menu.addItem(dockItem("Discard Recording\u{2026}", #selector(discardRecording)))
        }
        if presentation.canIgnoreCall {
            menu.addItem(dockItem("Ignore This Call", #selector(ignoreCall)))
        }
        if let decision = presentation.lastDecisionTitle {
            menu.addItem(disabledItem(decision))
        }

        menu.addItem(.separator())
        menu.addItem(dockItem("Open Stenografista", #selector(showHome)))
        menu.addItem(dockItem("Recordings", #selector(showRecordings)))
        menu.addItem(dockItem("Imported", #selector(showImported)))
        menu.addItem(dockItem("Import\u{2026}", #selector(importMedia)))
        menu.addItem(dockItem("Settings\u{2026}", #selector(openSettings)))
        menu.addItem(dockItem(updatesItem?.title ?? Self.checkForUpdatesTitle, #selector(checkForUpdates)))
        return menu
    }

    private func dockItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}

// MARK: - Menu Validation

extension StatusBarController: NSMenuItemValidation {
    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleRecording):
            menuItem.title = presentation.showsStop ? presentation.stopTitle : "Start Recording"
            menuItem.toolTip = presentation.stopToolTip
            return presentation.canStart || presentation.canStop
        case #selector(toggleMonitoring):
            return presentation.canStop
        case #selector(discardRecording):
            return presentation.canDiscard
        case #selector(ignoreCall):
            return presentation.canIgnoreCall
        case #selector(checkForUpdates):
            return app.autoUpdater != nil
        case #selector(selectTab(_:)):
            let window = recordingManagerWindow
            let onScreen = window?.window?.isVisible == true && window?.currentTab.rawValue == menuItem.tag
            menuItem.state = onScreen ? .on : .off
            return true
        default:
            return true
        }
    }
}

// MARK: - Home Window

extension StatusBarController: StatusItemActions {
    func statusController(_ card: StatusItemController, perform action: SidebarStatus.Action, from sender: NSView) {
        switch action {
        case .recordNow: app.manualStartRecording()
        case .record:
            app.approveRecording(triggeringApp: consentApp)
            dismissConfirmationPanel()
        case .ignore: app.cancelPendingConsent()
        case .stop: app.stopRecording()
        case .discard: discardRecording()
        case .openPrivacySettings: openPrivacySettings()
        case .showErrors: showErrors(card.errors, from: sender)
        case .dismissNotice: app.dismissNotice()
        }
    }

    private func showErrors(_ errors: [AppError], from sender: NSView) {
        if errors.count == 1, let error = errors.first {
            presentErrorDetail(error)
            return
        }
        let menu = NSMenu()
        for error in errors {
            let item = NSMenuItem(title: AppControlPresentation.errorTitle(error), action: #selector(showErrorDetail(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = error
            menu.addItem(item)
            AccentMenuItemView.install(on: item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }
}

extension StatusBarController: NSMenuDelegate {
    public func menuWillOpen(_ menu: NSMenu) {
        guard menu === statusItem.menu else { return }
        refreshStatusHeader()
        AccentMenuItemView.refresh(menu)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.refreshStatusHeader() }
        RunLoop.main.add(timer, forMode: .common)
        headerTimer = timer
    }

    public func menuDidClose(_ menu: NSMenu) {
        guard menu === statusItem.menu else { return }
        headerTimer?.invalidate()
        headerTimer = nil
    }

    func refreshStatusHeader() {
        guard let s = appState else {
            statusMenuItem.attributedTitle = StatusMenuHeader.title(SidebarStatus.starting.title, subtitle: nil)
            return
        }
        let consentName = s.state == .pendingConsent ? consentApp?.name : nil
        let status = SidebarStatus.make(s, consentAppName: consentName, elapsed: recordingStartedAt.map { Date().timeIntervalSince($0) })
        let busy = s.isMerging || s.isTranscribing || s.isSummarizing || s.progressStatus != nil
        let subtitle: String?
        switch s.state {
        case .recording, .stopping, .pendingConsent: subtitle = status.detail.map { StatusMenuHeader.wrapped($0, width: 105) }
        case .idle: subtitle = busy || s.memoryDeferredCount > 0 ? status.detail ?? presentation.statusTitle : nil
        }
        statusMenuItem.attributedTitle = StatusMenuHeader.title(status.title, subtitle: subtitle)
        endedCallMenuItem.attributedTitle = s.endedCall.map { StatusMenuHeader.note($0.menuTitle(now: Date())) }
        endedCallMenuItem.isHidden = s.endedCall == nil
        refreshExtensionHint(s)
        if let menu = statusItem.menu { AccentMenuItemView.refresh(menu) }
    }

    private var extensionItems: [NSMenuItem] {
        [extensionSeparator, extensionNoteItem, extensionGetItem, extensionDismissItem]
    }

    private func refreshExtensionHint(_ s: AppState) {
        let hint = s.extensionHint.flatMap { $0.isDue(at: Date()) ? $0 : nil }
        for item in extensionItems {
            item.isHidden = hint == nil
        }
        guard let hint else { return }
        extensionNoteItem.attributedTitle = StatusMenuHeader.note(BrowserExtensionOffer.callHintText(hint.browser))
        extensionGetItem.title = "Get \(hint.browser.name) Extension\u{2026}"
        extensionGetItem.representedObject = hint.bundleID
    }

    @objc private func getBrowserExtension(_ sender: NSMenuItem) {
        BrowserExtensionOffer.openPage(inBrowser: sender.representedObject as? String)
    }

    @objc private func dismissExtensionHint() {
        app.dismissExtensionHint()
    }
}

enum StatusMenuHeader {
    static func title(_ title: String, subtitle: String?) -> NSAttributedString {
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.menuFont(ofSize: 13).bold, .foregroundColor: NSColor.disabledControlTextColor
        ])
        if let subtitle, !subtitle.isEmpty {
            text.append(NSAttributedString(string: "\n" + subtitle, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.disabledControlTextColor
            ]))
        }
        return text
    }

    static func note(_ text: String) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: wrapped(text, width: 38), attributes: [
            .font: NSFont.menuFont(ofSize: 12), .foregroundColor: NSColor.disabledControlTextColor, .paragraphStyle: style
        ])
    }

    static func wrapped(_ text: String, width: Int) -> String {
        var lines: [String] = []
        var line = ""
        for word in text.split(separator: " ") {
            if !line.isEmpty, line.count + word.count + 1 > width {
                lines.append(line)
                line = ""
            }
            line += line.isEmpty ? String(word) : " " + word
        }
        lines.append(line)
        return lines.joined(separator: "\n")
    }
}

private extension NSFont {
    var bold: NSFont { NSFontManager.shared.convert(self, toHaveTrait: .boldFontMask) }
}
