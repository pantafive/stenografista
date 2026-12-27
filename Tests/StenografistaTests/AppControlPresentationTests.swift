import AppKit
import Foundation
@testable import Stenografista
import Testing

@Suite("AppControlPresentation")
struct AppControlPresentationTests {
    private func state(
        _ state: App.State,
        transcribing: Bool = false,
        queue: (Int, Int) = (0, 0),
        errors: [AppError] = [],
        memoryDeferred: Int = 0,
        decision: AutoRecordDecision? = nil
    ) -> AppState {
        AppState(
            state: state, isMonitoring: true, isMicActive: false,
            isTranscribing: transcribing, isSummarizing: false, isMerging: false,
            progressStatus: nil, recordingConfirmed: false, transcriptionModelsReady: true,
            fileQueueCurrent: queue.0, fileQueueTotal: queue.1,
            errors: errors, errorCount: errors.count, config: Config(),
            retryCountdownText: nil, memoryDeferredCount: memoryDeferred, lastDecision: decision
        )
    }

    @Test func idleOffersOnlyStart() {
        let p = AppControlPresentation(state(.idle))
        #expect(p.statusTitle == "Waiting for calls")
        #expect(p.canStart)
        #expect(!p.showsStop)
        #expect(!p.canDiscard)
        #expect(!p.canIgnoreCall)
        #expect(p.lastDecisionTitle == nil)
    }

    @Test func recordingOffersStopAndDiscard() {
        let p = AppControlPresentation(state(.recording))
        #expect(p.statusTitle == "Recording...")
        #expect(!p.canStart)
        #expect(p.canStop)
        #expect(p.canDiscard)
        #expect(p.stopTitle == "Stop Recording")
        #expect(p.stopToolTip == nil)
    }

    @Test func stopItemNamesARecordingThatRunsUntilStopped() {
        var manual = state(.recording)
        manual.isRecordingUntilStopped = true
        let p = AppControlPresentation(manual)
        #expect(p.stopTitle == "Stop Manual Recording")
        #expect(p.stopToolTip == "You started this recording by hand, so Stenografista can\u{2019}t tell when it should stop. "
            + "It keeps recording until you stop it.")
    }

    @Test func stoppingShowsStopDisabled() {
        let p = AppControlPresentation(state(.stopping))
        #expect(p.showsStop)
        #expect(!p.canStop)
        #expect(p.canDiscard)
    }

    @Test func pendingConsentOffersStartAndIgnore() {
        let p = AppControlPresentation(state(.pendingConsent))
        #expect(p.statusTitle == "Call detected...")
        #expect(p.canStart)
        #expect(p.canIgnoreCall)
        #expect(!p.showsStop)
    }

    @Test func idleStatusNamesQueueMemoryAndErrors() {
        #expect(AppControlPresentation(state(.idle, transcribing: true, queue: (2, 7))).statusTitle == "Transcribing... [2/7]")
        #expect(AppControlPresentation(state(.idle, memoryDeferred: 1)).statusTitle == "Waiting for memory (1 queued)")
        let error = AppError(kind: .missingPermissions, message: "no mic")
        #expect(AppControlPresentation(state(.idle, errors: [error])).statusTitle == "Waiting for calls (1 error)")
    }

    @Test func lastDecisionIsCarried() {
        let decision = AutoRecordDecision(text: "call not recorded, Ignore chosen")
        #expect(AppControlPresentation(state(.idle, decision: decision)).lastDecisionTitle == decision.menuTitle())
    }

    @Test(arguments: [
        AppErrorKind.recordingNotSaved, .callAudioMissing, .microphoneMissing, .farEndSilent, .missingPermissions
    ])
    func bug_menuTellsAFailureOfTheRecordingOnce(kind: AppErrorKind) {
        let errors = [AppError(kind: .transcriptionFailed, message: "Model crashed"), AppError(kind: kind, message: "What to do")]
        #expect(AppControlPresentation.listedErrors(state(.recording, errors: errors)).map(\.kind) == [.transcriptionFailed])
    }

    @Test func menuListsEveryErrorWithoutARecording() {
        let error = AppError(kind: .transcriptionFailed, message: "Model crashed")
        #expect(AppControlPresentation.listedErrors(state(.idle, errors: [error])).map(\.kind) == [.transcriptionFailed])
    }

    @Test func errorTitleIsCutToMenuWidth() {
        let long = AppError(kind: .missingPermissions, message: String(repeating: "x", count: 200))
        let title = AppControlPresentation.errorTitle(long)
        #expect(title.count == 78)
        #expect(title.hasSuffix("..."))
    }

    @Test func elapsedTextFormats() {
        #expect(SidebarStatus.elapsedText(7) == "0:07")
        #expect(SidebarStatus.elapsedText(247) == "4:07")
        #expect(SidebarStatus.elapsedText(3765) == "1:02:45")
    }

    private func recording(_ title: String?, minutesAgo: Double, app: String?, imported: String? = nil) -> RecordingItem {
        RecordingItem(
            timestamp: Date().addingTimeInterval(-minutesAgo * 60), timestampString: "t", mergedPath: "/tmp/\(minutesAgo)_merged.m4a",
            hasMic: true, hasSystem: true, hasTranscript: true, hasSummary: true, hasAudio: true, duration: 899,
            title: title, sourceAppName: app, sourceAppBundleID: nil, importedFilename: imported,
            processingTerminal: nil, processingReason: nil
        )
    }

    @Test func detailMetaLine() {
        let call = recording("Sync", minutesAgo: 1, app: "Zoom")
        let date = DateFormatter()
        date.setLocalizedDateFormatFromTemplate("EEEdMMMyyyyjjmm")
        let day = date.string(from: call.timestamp)
        #expect(RecordingManagerWindow.metaLine(for: call, participants: ["Alice", "Bob"])
            == "\(day)  \u{00B7}  14:59  \u{00B7}  Zoom  \u{00B7}  Alice, Bob")
        var file = recording("Field notes", minutesAgo: 1, app: "Zoom", imported: "coast.m4a")
        file.isImported = true
        #expect(RecordingManagerWindow.metaLine(for: file, participants: []) == "\(day)  \u{00B7}  14:59  \u{00B7}  coast.m4a")
    }

    @Test func rowTexts() {
        let call = recording("Sync", minutesAgo: 1, app: "Zoom")
        #expect(RecordingCellView.title(for: recording(nil, minutesAgo: 1, app: nil)) == "Untitled Recording")
        #expect(RecordingCellView.subtitle(for: call) == "\(call.timeString)  \u{00B7}  Zoom  \u{00B7}  15 min")
        var file = recording("Field notes", minutesAgo: 1, app: nil, imported: "coast.m4a")
        file.isImported = true
        #expect(RecordingCellView.subtitle(for: file) == "coast.m4a  \u{00B7}  15 min")
        #expect(RecordingCellView.minutesText(20) == "1 min")
        #expect(RecordingCellView.minutesText(4770) == "1 h 20 min")
        #expect(RecordingCellView.statusText(for: .done) == nil)
        #expect(RecordingCellView.statusText(for: .transcribing) == "Transcribing\u{2026}")
    }

    @Test func pendingMessages() {
        let message = RecordingTabRenderer.pendingMessage
        #expect(message(.transcribing, .transcribingChunk(chunk: 86, of: 214), .none, false) == "Transcribing\u{2026}\n39% done")
        #expect(message(.queuedTranscription, nil, .call, false) == "Waiting to transcribe.\nStarts after the call ends.")
        #expect(message(.waitingForMemory, nil, .none, false)?.hasPrefix("Waiting: other apps are using memory.") == true)
        #expect(message(.queuedSummary, nil, .none, false) == nil)
        #expect(message(.done, nil, .none, false) == nil)
        #expect(message(.transcribing, .transcribingPercent(40), .none, false) == "Transcribing\u{2026}\n40% done")
        #expect(message(.summarizing, .summarizing, .none, false) == "Summarizing\u{2026}")
        #expect(message(.cancelled, nil, .none, true) == "Skipped.\nClick Process to summarize this recording.")
    }

    @Test func progressSpansAllTracks() {
        var track: (track: Int, total: Int)?
        let fold = { (progress: PipelineProgress) in PostRecordingPipeline.overallProgress(progress, track: &track) }
        #expect(fold(.transcribing(track: 1, of: 2)) == .transcribingPercent(0))
        #expect(fold(.transcribingChunk(chunk: 51, of: 100)) == .transcribingPercent(25))
        #expect(fold(.transcribing(track: 2, of: 2)) == .transcribingPercent(50))
        #expect(fold(.transcribingChunk(chunk: 51, of: 100)) == .transcribingPercent(75))
        #expect(fold(.writingTranscript) == .writingTranscript)
        #expect(fold(.transcribingChunk(chunk: 3, of: 10)) == .transcribingChunk(chunk: 3, of: 10))
    }

    @Test func dayTitles() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let now = Date(timeIntervalSince1970: 1_774_087_200)
        let weekAgo = now.addingTimeInterval(-3 * 86_400)
        let older = now.addingTimeInterval(-30 * 86_400)
        let lastYear = now.addingTimeInterval(-400 * 86_400)
        let weekdayFormat = DateFormatter()
        weekdayFormat.calendar = calendar
        weekdayFormat.timeZone = calendar.timeZone
        weekdayFormat.setLocalizedDateFormatFromTemplate("EEEE")
        #expect(RecordingGroup.dayTitle(weekAgo, now: now, calendar: calendar) == weekdayFormat.string(from: weekAgo))
        #expect(!RecordingGroup.dayTitle(older, now: now, calendar: calendar).contains("20"))
        #expect(RecordingGroup.dayTitle(lastYear, now: now, calendar: calendar).contains("2025"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOME_SNAPSHOT_DIR"] != nil))
    @MainActor func settingsTabSnapshots() throws {
        let dir = try #require(ProcessInfo.processInfo.environment["HOME_SNAPSHOT_DIR"])
        _ = NSApplication.shared
        let app = App(config: Config(), micMonitor: MockMicMonitor(), factory: MockRecordingFactory())
        let controller = SettingsViewController(app: app)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = controller.view
        for section in SettingsViewController.Section.allCases {
            controller.show(section: section)
            try snapshot(controller.view, to: "\(dir)/settings-\(section.title).png")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOME_SNAPSHOT_DIR"] != nil))
    @MainActor func statusItemSnapshots() throws {
        let dir = try #require(ProcessInfo.processInfo.environment["HOME_SNAPSHOT_DIR"])
        _ = NSApplication.shared
        let error = AppError(kind: .missingPermissions, message: "Audio Capture is off for Stenografista.")
        let decision = AutoRecordDecision(text: "mic held by Voice Memos, excluded app")
        let cases: [(String, AppState, Date?)] = [
            ("idle", state(.idle, decision: decision), nil),
            ("recording", state(.recording), Date().addingTimeInterval(-247)),
            ("consent", state(.pendingConsent), nil),
            ("permission", state(.idle, errors: [error]), nil)
        ]
        for (name, appState, startedAt) in cases {
            let card = StatusItemController(actions: nil)
            card.update(state: appState, consentAppName: "Zoom", recordingStartedAt: startedAt)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 160), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = card.view
            try snapshot(card.view, to: "\(dir)/status-\(name).png")
        }
    }

    @MainActor private func snapshot(_ content: NSView, to path: String) throws {
        content.layoutSubtreeIfNeeded()
        content.displayIfNeeded()
        let rep = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path))
    }
}
