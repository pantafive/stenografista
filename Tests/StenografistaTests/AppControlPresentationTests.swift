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

    @Test func errorTitleIsCutToMenuWidth() {
        let long = AppError(kind: .missingPermissions, message: String(repeating: "x", count: 200))
        let title = AppControlPresentation.errorTitle(long)
        #expect(title.count == 78)
        #expect(title.hasSuffix("..."))
    }

    @Test func elapsedTextFormats() {
        #expect(HomeViewController.elapsedText(7) == "0:07")
        #expect(HomeViewController.elapsedText(247) == "4:07")
        #expect(HomeViewController.elapsedText(3765) == "1:02:45")
    }

    private func recording(_ title: String?, minutesAgo: Double, app: String?) -> RecordingItem {
        RecordingItem(
            timestamp: Date().addingTimeInterval(-minutesAgo * 60), timestampString: "t", mergedPath: "/tmp/\(minutesAgo)_merged.m4a",
            hasMic: true, hasSystem: true, hasTranscript: true, hasSummary: true, hasAudio: true, duration: nil,
            title: title, sourceAppName: app, sourceAppBundleID: nil, importedFilename: nil,
            processingTerminal: nil, processingReason: nil
        )
    }

    @Test func recentRowTexts() {
        #expect(HomeViewController.recentTitle(recording(nil, minutesAgo: 1, app: nil)) == "Untitled recording")
        #expect(HomeViewController.recentTitle(recording("Sync", minutesAgo: 1, app: nil)) == "Sync")
        #expect(HomeViewController.recentSubtitle(recording("Sync", minutesAgo: 1, app: "Zoom")).hasSuffix(" \u{00B7} Zoom"))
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
            let content = controller.view
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            let rep = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: "\(dir)/settings-\(section.title).png"))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HOME_SNAPSHOT_DIR"] != nil))
    @MainActor func homeTabSnapshots() throws {
        let dir = try #require(ProcessInfo.processInfo.environment["HOME_SNAPSHOT_DIR"])
        _ = NSApplication.shared
        let error = AppError(kind: .missingPermissions, message: "Audio Capture permission is not granted")
        let decision = AutoRecordDecision(text: "mic held by Voice Memos, excluded app")
        let cases: [(String, AppState, Date?)] = [
            ("idle", state(.idle, errors: [error], decision: decision), nil),
            ("recording", state(.recording), Date().addingTimeInterval(-247)),
            ("consent", state(.pendingConsent), nil)
        ]
        for (name, appState, startedAt) in cases {
            let controller = HomeViewController(actions: NoActions.shared)
            let content = controller.view
            controller.setRecent([
                recording("Обзор плана на неделю", minutesAgo: 90, app: "Firefox"),
                recording("Planning sync", minutesAgo: 60 * 26, app: "Zoom"),
                recording(nil, minutesAgo: 60 * 50, app: nil)
            ])
            controller.update(presentation: AppControlPresentation(appState), errors: appState.errors, recordingStartedAt: startedAt)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = content
            content.layoutSubtreeIfNeeded()
            content.displayIfNeeded()
            let rep = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: "\(dir)/home-\(name).png"))
        }
    }
}

private final class NoActions: HomeActions {
    static let shared = NoActions()
    func homeStartRecording() { /* no-op */ }
    func homeStopRecording() { /* no-op */ }
    func homeDiscardRecording() { /* no-op */ }
    func homeIgnoreCall() { /* no-op */ }
    func homeCheckForUpdates() { /* no-op */ }
    func homeShowError(_: AppError) { /* no-op */ }
    func homeOpenPrivacySettings() { /* no-op */ }
}
