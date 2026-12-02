import AppKit
import ServiceManagement

public final class StatusBarController: NSObject {
    private let statusItem: NSStatusItem
    private let app: App
    private var appState: AppState?

    // swiftlint:disable implicitly_unwrapped_optional
    // Assigned unconditionally in setupMenu(), called from init().
    private var statusMenuItem: NSMenuItem!
    private var toggleMenuItem: NSMenuItem!
    private var discardMenuItem: NSMenuItem!
    private var startRecordingMenuItem: NSMenuItem!
    private var lastDecisionMenuItem: NSMenuItem!

    private var wasRecording = false
    private var wasPendingConsent = false
    private var confirmationPanel: ConfirmationPanel?
    private var recordingManagerWindow: RecordingManagerWindow?
    private lazy var settingsViewController = SettingsViewController(app: app)
    private lazy var homeViewController = HomeViewController(actions: self)
    private var presentation = AppControlPresentation.starting
    private var recordingStartedAt: Date?
    private var quitInProgress = false
    private var checkForUpdatesItem: NSMenuItem?
    private var updateAvailableItem: NSMenuItem?
    private var preventSleepMenuItem: NSMenuItem?

    private var errorSeparator: NSMenuItem!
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
                let title = "Update Available (v\(version))"
                self?.updateAvailableItem?.title = title
                self?.updateAvailableItem?.isHidden = false
                self?.homeViewController.setUpdateTitle(title)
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

        let openItem = NSMenuItem(title: "Open Stenografista", action: #selector(showHome), keyEquivalent: "1")
        openItem.target = self
        menu.addItem(openItem)
        let recordingsItem = NSMenuItem(title: "Recordings", action: #selector(showRecordings), keyEquivalent: "2")
        recordingsItem.target = self
        menu.addItem(recordingsItem)
        let filesItem = NSMenuItem(title: "Files", action: #selector(showFiles), keyEquivalent: "5")
        filesItem.target = self
        menu.addItem(filesItem)

        menu.addItem(.separator())

        statusMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        errorSeparator = NSMenuItem.separator()
        errorSeparator.isHidden = true
        menu.addItem(errorSeparator)

        errorHeaderItem = NSMenuItem(title: "⚠ Errors", action: nil, keyEquivalent: "")
        errorHeaderItem.isEnabled = false
        errorHeaderItem.isHidden = true
        menu.addItem(errorHeaderItem)

        errorTrailingSeparator = NSMenuItem.separator()
        errorTrailingSeparator.isHidden = true
        menu.addItem(errorTrailingSeparator)

        toggleMenuItem = NSMenuItem(title: "", action: #selector(toggleMonitoring), keyEquivalent: "")
        toggleMenuItem.target = self
        toggleMenuItem.isHidden = true
        menu.addItem(toggleMenuItem)

        discardMenuItem = NSMenuItem(title: "Discard Recording\u{2026}", action: #selector(discardRecording), keyEquivalent: "")
        discardMenuItem.target = self
        discardMenuItem.isHidden = true
        menu.addItem(discardMenuItem)

        startRecordingMenuItem = NSMenuItem(title: "", action: #selector(manualStartRecording), keyEquivalent: "")
        startRecordingMenuItem.target = self
        let startTitle = NSAttributedString(string: "● Start Recording", attributes: [
            .foregroundColor: BrandColors.accent,
            .font: NSFont.systemFont(ofSize: 14, weight: .semibold)
        ])
        startRecordingMenuItem.attributedTitle = startTitle
        startRecordingMenuItem.isHidden = true
        menu.addItem(startRecordingMenuItem)

        lastDecisionMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        lastDecisionMenuItem.isEnabled = false
        lastDecisionMenuItem.isHidden = true
        menu.addItem(lastDecisionMenuItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings\u{2026}", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let preventSleep = NSMenuItem(
            title: "Prevent Sleep While Processing",
            action: #selector(togglePreventSleep), keyEquivalent: ""
        )
        preventSleep.target = self
        preventSleep.state = app.config.preventSleepWhileProcessing ? .on : .off
        menu.addItem(preventSleep)
        preventSleepMenuItem = preventSleep

        let updatesItem = NSMenuItem(title: "Check for Updates\u{2026}", action: #selector(checkForUpdates), keyEquivalent: "")
        updatesItem.target = self
        menu.addItem(updatesItem)
        self.checkForUpdatesItem = updatesItem

        let updateAvailable = NSMenuItem(title: "", action: #selector(checkForUpdates), keyEquivalent: "")
        updateAvailable.target = self
        updateAvailable.isHidden = true
        menu.addItem(updateAvailable)
        self.updateAvailableItem = updateAvailable

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit Stenografista", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        if let defaultIcon = Self.loadStatusBarIcon() {
            statusItem.button?.image = defaultIcon
        } else if let fallback = NSImage(systemSymbolName: "mic", accessibilityDescription: "Stenografista") {
            fallback.isTemplate = true
            statusItem.button?.image = fallback
        }
        statusMenuItem.title = "Starting..."

        statusItem.menu = menu
    }

    // MARK: - Main Menu (NSApp.mainMenu)

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: "")
        appMenu.addItem(withTitle: "About Stenografista", action: #selector(showAbout), keyEquivalent: "")
            .target = self
        appMenu.addItem(withTitle: "Check for Updates\u{2026}", action: #selector(checkForUpdates), keyEquivalent: "")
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
            ("Home", .home, "1"), ("Recordings", .recordings, "2"), ("Files", .files, "5"), ("Persons", .persons, "3"), ("Settings", .settings, "4")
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
        NSWorkspace.shared.open(URL(string: "https://stenografista.app")!)
    }

    @objc private func importMedia() {
        mainWindow.show()
        mainWindow.importMediaFromToolbar()
    }

    @objc private func openSettings() {
        mainWindow.showSettings()
    }

    @objc private func checkForUpdates() {
        guard let updater = app.autoUpdater else { return }
        _ = updater.checkForUpdatesTarget.perform(updater.checkForUpdatesAction, with: nil)
    }

    @objc private func focusSearchField() {
        let window = mainWindow
        window.show(tab: window.currentTab == .files ? .files : .recordings)
        window.window?.makeFirstResponder(window.searchField)
    }

    // MARK: - UI Updates

    private func updateUI() {
        guard let s = appState else { return }
        preventSleepMenuItem?.state = s.config.preventSleepWhileProcessing ? .on : .off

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
        lastDecisionMenuItem.title = presentation.lastDecisionTitle ?? ""
        lastDecisionMenuItem.isHidden = presentation.lastDecisionTitle == nil
        statusMenuItem.title = presentation.statusTitle
        toggleMenuItem.title = "Stop Recording"
        toggleMenuItem.isHidden = !presentation.showsStop
        if s.state == .idle, s.isTranscribing {
            Log.info("Transcription status: \(presentation.statusTitle) (progress: \(s.progressStatus?.compactText ?? "nil"))", tag: "StatusBar")
        }

        updateStatusBarIcon(s)
        homeViewController.update(presentation: presentation, errors: s.errors, recordingStartedAt: recordingStartedAt)
    }

    private func handleStateTransitions(isPendingConsent: Bool, isRecording: Bool) {
        if isPendingConsent, !wasPendingConsent {
            showConsentPrompt()
        } else if !isPendingConsent, wasPendingConsent {
            dismissConfirmationPanel()
        } else if !isRecording, wasRecording {
            removeRecordingNotification()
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

        let errors = appState?.errors ?? []
        let hasErrors = !errors.isEmpty

        errorSeparator.isHidden = !hasErrors
        errorHeaderItem.isHidden = !hasErrors
        errorTrailingSeparator.isHidden = !hasErrors

        guard hasErrors else { return }

        let headerIndex = menu.index(of: errorHeaderItem)
        var insertOffset = 1
        for error in errors {
            let item = NSMenuItem(title: "  " + AppControlPresentation.errorTitle(error), action: #selector(showErrorDetail(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = error

            menu.insertItem(item, at: headerIndex + insertOffset)
            errorMenuItems.append(item)
            insertOffset += 1

            if error.kind == .missingPermissions {
                let hintItem = NSMenuItem(title: "    \u{2192} Open System Settings", action: #selector(openPrivacySettings), keyEquivalent: "")
                hintItem.target = self
                menu.insertItem(hintItem, at: headerIndex + insertOffset)
                errorMenuItems.append(hintItem)
                insertOffset += 1
            }
        }
    }

    @objc private func showErrorDetail(_ sender: NSMenuItem) {
        guard let error = sender.representedObject as? AppError else { return }
        presentErrorDetail(error)
    }

    private func presentErrorDetail(_ error: AppError) {
        let alert = NSAlert()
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

    private static let recordingDot = NSColor(red: 1.0, green: 0.31, blue: 0.545, alpha: 1.0)

    private static func loadStatusBarIcon() -> NSImage? {
        guard let url = Bundle.main.url(forResource: "statusbar-icon-idle@2x", withExtension: "png") else { return nil }
        guard let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 18)
        return image
    }

    private static func makeRecordingIcon() -> NSImage {
        guard let base = loadStatusBarIcon() else {
            return NSImage(size: NSSize(width: 18, height: 18))
        }
        let size = base.size
        let image = NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1.0)
            NSColor.white.setFill()
            rect.fill(using: .sourceAtop)
            let dotRadius: CGFloat = 3
            let cx = size.width / 2
            let cy = size.height / 2
            let dotRect = NSRect(x: cx - dotRadius, y: cy - dotRadius,
                                 width: dotRadius * 2, height: dotRadius * 2)
            recordingDot.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    private func stopIconAnimation() {
        animationTimer?.invalidate()
        animationTimer = nil
        statusItem.button?.contentTintColor = nil
    }

    private func showConsentPrompt() {
        dismissConfirmationPanel()

        detectTriggeringApp { [weak self] triggeringApp in
            guard let self else { return }

            if let triggeringApp, self.app.blacklist.isBlacklisted(bundleID: triggeringApp.bundleID) {
                Log.info("Blacklisted app detected (\(triggeringApp.name)), auto-cancelling consent", tag: "StatusBar")
                self.app.skipExcludedApp(triggeringApp)
                return
            }

            DispatchQueue.main.async {
                guard self.appState?.state == .pendingConsent else { return }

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
        let alert = NSAlert()
        alert.messageText = "Discard this recording?"
        alert.informativeText = "The audio recorded so far is deleted and cannot be recovered."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Discard").hasDestructiveAction = true
        alert.addButton(withTitle: "Keep Recording")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        app.discardRecording()
    }

    @objc private func manualStartRecording() {
        app.manualStartRecording()
    }

    static func confirmMCPPrivacyNotice() -> Bool {
        let noticeKey = "mcpPrivacyNoticeShown"
        guard !UserDefaults.standard.bool(forKey: noticeKey) else { return true }
        let alert = NSAlert()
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

    @objc private func togglePreventSleep() {
        app.setPreventSleepWhileProcessing(!app.config.preventSleepWhileProcessing)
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
        mainWindow.show(tab: .home)
    }

    private var mainWindow: RecordingManagerWindow {
        if let recordingManagerWindow { return recordingManagerWindow }
        let window = RecordingManagerWindow(app: app)
        window.home = homeViewController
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

    @objc private func showFiles() {
        mainWindow.show(tab: .files)
    }

    @objc private func showAbout() {
        mainWindow.showSettings(section: .about)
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
            let alert = NSAlert()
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
            let stop = dockItem("Stop Recording", #selector(toggleMonitoring))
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
        menu.addItem(dockItem("Files", #selector(showFiles)))
        menu.addItem(dockItem("Import\u{2026}", #selector(importMedia)))
        menu.addItem(dockItem("Settings\u{2026}", #selector(openSettings)))
        let updateTitle = updateAvailableItem?.isHidden == false ? updateAvailableItem?.title : nil
        menu.addItem(dockItem(updateTitle ?? "Check for Updates\u{2026}", #selector(checkForUpdates)))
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
            menuItem.title = presentation.showsStop ? "Stop Recording" : "Start Recording"
            return presentation.canStart || presentation.canStop
        case #selector(toggleMonitoring):
            return presentation.canStop
        case #selector(discardRecording):
            return presentation.canDiscard
        case #selector(ignoreCall):
            return presentation.canIgnoreCall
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

extension StatusBarController: HomeActions {
    func homeStartRecording() { app.manualStartRecording() }
    func homeStopRecording() { app.stopRecording() }
    func homeDiscardRecording() { discardRecording() }
    func homeIgnoreCall() { app.cancelPendingConsent() }
    func homeCheckForUpdates() { checkForUpdates() }
    func homeShowError(_ error: AppError) { presentErrorDetail(error) }
    func homeOpenPrivacySettings() { openPrivacySettings() }
}
