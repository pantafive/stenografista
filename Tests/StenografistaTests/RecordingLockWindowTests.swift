import AppKit
import ObjectiveC
@testable import Stenografista
import Testing

@MainActor
private final class LibraryWindow {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lock-window-" + UUID().uuidString)
    let recording: String
    let app: App
    let window: RecordingManagerWindow

    init(title: String = "Planning", isLocked: Bool = false) async throws {
        recording = folder.appendingPathComponent("2026-12-01_10-00-00_merged.m4a").path
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in [recording, PathUtils.transcriptPath(for: recording)] { try Data("content".utf8).write(to: URL(fileURLWithPath: file)) }
        RecordingMetadataStore.saveUserTitle(title, to: PathUtils.metaPath(for: recording))
        if isLocked { try RecordingFiles.setLocked(true, recording) }
        app = App(config: Config(outputDirectory: folder.path), micMonitor: MockMicMonitor(), factory: MockRecordingFactory(),
                  pipeline: nil, errorReporter: MockErrorReporter())
        window = RecordingManagerWindow(app: app)
        window.buildWindow(tab: .recordings, present: false)
        try await wait { self.window.selectedItem != nil }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    var lockButton: NSButton { window.headerLockButton }
    var showsLock: Bool { lockButton.cell?.accessibilityLabel() == "Unlock Recording" }
    var item: RecordingItem { get throws { try #require(window.selectedItem) } }

    func wait(until isReady: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(20)
        while !isReady() {
            try #require(Date() < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

@MainActor
private func messagesShown(
    answer response: NSApplication.ModalResponse = .alertFirstButtonReturn, while work: () async throws -> Void
) async throws -> [String] {
    var messages: [String] = []
    let method = try #require(class_getInstanceMethod(NSAlert.self, #selector(NSAlert.runModal)))
    let answer: @convention(block) (NSAlert) -> Int = { alert in
        MainActor.assumeIsolated {
            messages.append(alert.messageText)
            return response.rawValue
        }
    }
    let original = method_setImplementation(method, imp_implementationWithBlock(answer))
    defer { method_setImplementation(method, original) }
    try await work()
    return messages
}

private typealias Sheet = (alert: NSAlert, answer: (NSApplication.ModalResponse) -> Void)

@MainActor
private func sheetsShown(while work: () throws -> Void) throws -> [Sheet] {
    var sheets: [Sheet] = []
    let method = try #require(class_getInstanceMethod(NSAlert.self, #selector(NSAlert.beginSheetModal(for:completionHandler:))))
    let show: @convention(block) (NSAlert, NSWindow, @escaping @convention(block) (Int) -> Void) -> Void = { alert, _, answer in
        MainActor.assumeIsolated { sheets.append((alert, { answer($0.rawValue) })) }
    }
    let original = method_setImplementation(method, imp_implementationWithBlock(show))
    defer { method_setImplementation(method, original) }
    try work()
    return sheets
}

private final class Pressed: NSObject {
    var titles: [String] = []
    @objc func press(_ button: NSButton) { titles.append(button.title) }
}

@MainActor @Suite("Locked recording in the window", .serialized, .timeLimit(.minutes(1)))
struct RecordingLockWindowTests {
    @Test func theButtonOfTheHeaderLocksAndUnlocksAtOnce() async throws {
        let library = try await LibraryWindow()
        #expect(library.lockButton.cell?.accessibilityLabel() == "Lock Recording")
        #expect(library.lockButton.ignoresMultiClick)
        #expect(library.lockButton.toolTip == "Lock Recording: keeps it from being deleted")

        library.lockButton.performClick(nil)

        #expect(RecordingFiles.isLocked(library.recording))
        #expect(library.showsLock)
        #expect(library.lockButton.toolTip == "Unlock Recording")
        let row = try #require(library.window.tableRowForMergedPath(library.recording))
        let cell = library.window.tableView.view(atColumn: 0, row: row, makeIfNecessary: true)
        #expect(cell?.accessibilityLabel()?.contains("Locked") == true)

        let sheets = try sheetsShown { library.lockButton.performClick(nil) }
        #expect(sheets.map(\.alert.messageText) == ["Unlock Recording?"])
        #expect(library.showsLock)
        sheets.first?.answer(.alertSecondButtonReturn)
        #expect(RecordingFiles.isLocked(library.recording))
        sheets.first?.answer(.alertFirstButtonReturn)
        #expect(!RecordingFiles.isLocked(library.recording))
        #expect(!library.showsLock)
    }

    @Test func onlyTheRecordingAskedAboutIsUnlocked() async throws {
        let library = try await LibraryWindow(isLocked: true)
        let other = library.folder.appendingPathComponent("2026-12-02_10-00-00_merged.m4a").path
        try Data("content".utf8).write(to: URL(fileURLWithPath: other))
        try RecordingFiles.setLocked(true, other)
        let sheets = try sheetsShown { library.lockButton.performClick(nil) }

        library.window.selectedItem = RecordingItem.scanDirectory(library.folder.path).first { $0.mergedPath == other }
        sheets.first?.answer(.alertFirstButtonReturn)

        #expect(!RecordingFiles.isLocked(library.recording))
        #expect(RecordingFiles.isLocked(other))
        #expect(library.window.selectedItem?.isLocked == true)
    }

    @Test func unlockingARecordingThatIsGoneSaysNothing() async throws {
        let library = try await LibraryWindow(isLocked: true)
        let sheets = try sheetsShown { library.lockButton.performClick(nil) }
        try FileManager.default.removeItem(at: library.folder)
        let messages = try await messagesShown { sheets.first?.answer(.alertFirstButtonReturn) }
        #expect(messages.isEmpty)
    }

    @Test func aSheetThatIsAlreadyOpenKeepsTheQuestionAway() async throws {
        let library = try await LibraryWindow(isLocked: true)
        let method = try #require(class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.attachedSheet)))
        let openSheet = NSWindow()
        let answer: @convention(block) (NSWindow) -> NSWindow? = { _ in openSheet }
        let original = method_setImplementation(method, imp_implementationWithBlock(answer))
        defer { method_setImplementation(method, original) }
        let sheets = try sheetsShown { library.lockButton.performClick(nil) }
        #expect(sheets.isEmpty)
    }

    @Test(arguments: [("\r", 36, []), ("\u{1b}", 53, ["Cancel"])] as [(String, UInt16, [String])])
    func returnDoesNothingAndEscapeCancels(key: String, code: UInt16, expected: [String]) async throws {
        let library = try await LibraryWindow(isLocked: true)
        let alert = RecordingManagerWindow.unlockAlert(for: try library.item, deletesAutomatically: true)
        let pressed = Pressed()
        for button in alert.buttons {
            button.target = pressed
            button.action = #selector(Pressed.press)
        }
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: alert.window.windowNumber, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code
        ))
        #expect(alert.window.performKeyEquivalent(with: event) != expected.isEmpty)
        #expect(pressed.titles == expected)
    }

    @Test func theFocusIsNeverOnUnlock() async throws {
        let item = try await LibraryWindow(isLocked: true).item
        let alerts = [RecordingManagerWindow.lockedAlert(for: item), RecordingManagerWindow.unlockAlert(for: item, deletesAutomatically: true)]
        alerts.forEach { $0.layout() }
        #expect(alerts.map { ($0.window.initialFirstResponder as? NSButton)?.title } == ["OK", "Cancel"])
    }

    @Test func automaticDeletionIsNamedOnlyForAudioWhileItIsOn() async throws {
        let library = try await LibraryWindow(isLocked: true)
        let item = try library.item
        #expect(RecordingManagerWindow.unlockAlert(for: item, deletesAutomatically: true).informativeText
            == "\u{201C}Planning\u{201D} can then be deleted by hand, and its audio automatically.")
        #expect(RecordingManagerWindow.unlockAlert(for: item, deletesAutomatically: false).informativeText
            == "\u{201C}Planning\u{201D} can then be deleted.")
        try FileManager.default.removeItem(atPath: library.recording)
        let withoutAudio = try #require(RecordingItem.scanDirectory(library.folder.path).first)
        #expect(RecordingManagerWindow.unlockAlert(for: withoutAudio, deletesAutomatically: true).informativeText
            == "\u{201C}Planning\u{201D} can then be deleted.")
    }

    @Test func aRefusedDeletionUnlocksWithoutASecondQuestion() async throws {
        let library = try await LibraryWindow(isLocked: true)
        let item = try library.item
        var sheets: [Sheet] = []
        let messages = try await messagesShown(answer: .alertSecondButtonReturn) {
            sheets = try sheetsShown { #expect(library.window.refusesToDelete(item)) }
        }
        #expect(messages == ["\u{201C}Planning\u{201D} is locked"])
        #expect(sheets.isEmpty)
        #expect(!RecordingFiles.isLocked(library.recording))
    }

    @Test func theClosedLockIsPinkAndWhiteInASelectedRow() async throws {
        let library = try await LibraryWindow()
        #expect(library.lockButton.contentTintColor == .secondaryLabelColor)
        library.lockButton.performClick(nil)
        #expect(library.lockButton.contentTintColor === Palette.accent)

        let cell = RecordingCellView()
        cell.configure(with: try library.item, state: .none)
        let icon = try #require(Mirror(reflecting: cell).descendant("lockIcon") as? NSImageView)
        #expect(icon.contentTintColor === Palette.accent)
        cell.backgroundStyle = .emphasized
        #expect(icon.contentTintColor == .alternateSelectedControlTextColor)
        cell.backgroundStyle = .normal
        #expect(icon.contentTintColor === Palette.accent)
    }

    @Test func aRecordingInProgressCannotBeLocked() async throws {
        let library = try await LibraryWindow()
        #expect(library.lockButton.isEnabled)
        library.window.selectedItem?.captureStage = .recording
        _ = library.window.perform(library.lockButton.action, with: library.lockButton)
        #expect(!RecordingFiles.isLocked(library.recording))
        library.window.updateProcessButton()
        #expect(!library.lockButton.isEnabled)
    }

    @Test(arguments: [true, false]) func theHeaderIsRightAfterTheTitleWasEdited(isLocked: Bool) async throws {
        let library = try await LibraryWindow(isLocked: !isLocked)
        library.window.enterTitleEditMode()
        library.window.setLocked(isLocked, try library.item)
        #expect(library.showsLock == isLocked)
        library.window.exitTitleEditMode()
        #expect(library.showsLock == isLocked)
    }

    @Test(arguments: [("deleteAudioOnly", []), ("deleteRecording", ["Delete Recording?"])])
    func aLockThatComesAfterTheDeletionShowsNoRefusal(action: String, expected: [String]) async throws {
        let library = try await LibraryWindow()
        let item = try library.item
        let messages = try await messagesShown {
            _ = library.window.perform(NSSelectorFromString(action))
            library.window.changeQueue.sync { /* the files are in the Trash now */ }
            library.window.setLocked(true, item)
            try await library.wait { library.window.changeUndoManager.canUndo }
            library.window.changeUndoManager.undo()
            library.window.changeQueue.sync { /* and back from it */ }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(messages == expected)
        #expect(FileManager.default.fileExists(atPath: library.recording))
    }

    @Test func aLongTitleAndTheDateKeepTheirRoomInTheNarrowestWindow() async throws {
        let library = try await LibraryWindow(title: String(repeating: "Long title ", count: 30))
        let window = try #require(library.window.window)
        library.window.updateSpeakerBarConstraints(visible: true)
        window.setContentSize(window.minSize)
        window.contentView?.layoutSubtreeIfNeeded()

        let (title, lock) = (library.window.headerLabel.frame, library.lockButton.frame)
        #expect(title.width >= 147)
        #expect(title.maxX < lock.minX)
        let details = try #require(library.window.durationLabel)
        let date = try #require(details.stringValue.components(separatedBy: "  \u{00B7}  ").first)
        #expect(date.size(withAttributes: [.font: details.font as Any]).width < details.frame.width - 4)
        #expect(lock.maxX < (library.lockButton.superview?.bounds.width ?? 0) - 70)

        library.window.enterTitleEditMode()
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(library.window.headerRoundButtons.map(\.isHidden) == [true, true])
        #expect(library.window.headerLabel.frame.width >= 190)
        library.window.exitTitleEditMode()
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(library.window.headerRoundButtons.map(\.isHidden) == [false, false])
        #expect(library.window.headerLabel.frame == title)
    }
}
