import Foundation
@testable import Stenografista
import Testing

@Suite("SidebarStatus")
struct SidebarStatusTests {
    private func state(
        _ state: App.State,
        transcribing: Bool = false,
        progress: PipelineProgress? = nil,
        queue: (Int, Int) = (0, 0),
        errors: [AppError] = [],
        memoryDeferred: Int = 0,
        decision: AutoRecordDecision? = nil,
        appName: String? = nil,
        holding: Bool = false
    ) -> AppState {
        AppState(
            state: state, isMonitoring: true, isMicActive: false,
            isTranscribing: transcribing, isSummarizing: false, isMerging: false,
            progressStatus: progress, recordingConfirmed: false, transcriptionModelsReady: true,
            fileQueueCurrent: queue.0, fileQueueTotal: queue.1,
            errors: errors, errorCount: errors.count, config: Config(),
            retryCountdownText: nil, memoryDeferredCount: memoryDeferred, lastDecision: decision,
            recordingAppName: appName, isHoldingAfterMicRelease: holding
        )
    }

    @Test func startingBeforeFirstState() {
        #expect(SidebarStatus.make(nil) == .starting)
    }

    @Test func listeningOffersRecordNow() {
        let status = SidebarStatus.make(state(.idle))
        #expect(status.tone == .listening)
        #expect(status.title == "Waiting for calls")
        #expect(!status.showsText)
        #expect(status.primary == .recordNow)
        #expect(status.detail == SidebarStatus.idleHint)
        #expect(status.actions == [.recordNow])
        #expect(status.prominent == nil)
    }

    @Test func idleShowsNoticeUntilDismissed() {
        var idle = state(.idle)
        idle.notice = AppNotice(title: "Speech model changed", body: "GigaAM v3 is retired.")
        let status = SidebarStatus.make(idle)
        #expect(status.title == "Speech model changed")
        #expect(status.detail == "GigaAM v3 is retired.")
        #expect(status.showsText)
        #expect(status.inlineActions == [.dismissNotice, .recordNow])
        #expect(status.primary == .recordNow)

        var failing = state(.idle, errors: [AppError(kind: .transcriptionFailed, message: "x")])
        failing.notice = idle.notice
        #expect(SidebarStatus.make(failing).title == AppErrorKind.transcriptionFailed.displayName)
    }

    @Test func listeningShowsLastDecision() {
        let decision = AutoRecordDecision(text: "mic held by Voice Memos, excluded app")
        #expect(SidebarStatus.make(state(.idle, decision: decision)).detail == decision.menuTitle())
    }

    @Test func consentNamesTheApp() {
        let status = SidebarStatus.make(state(.pendingConsent), consentAppName: "Zoom")
        #expect(status.tone == .prompt)
        #expect(status.title == "Record this call?")
        #expect(status.detail == "Zoom is using the microphone.")
        #expect(status.actions == [.ignore, .record])
        #expect(status.prominent == .record)
        #expect(SidebarStatus.make(state(.pendingConsent)).detail == "An app is using the microphone.")
    }

    @Test func recordingShowsAppAndElapsed() {
        let status = SidebarStatus.make(state(.recording, appName: "Zoom"), elapsed: 4770)
        #expect(status.title == "Recording \u{00B7} Zoom")
        #expect(status.detail == "1:19:30 \u{00B7} stops when the call ends")
        #expect(status.actions == [.stop, .discard])
        #expect(status.prominent == .stop)
        #expect(status.stopEnabled)
        #expect(status.itemTitle == "Recording")
        #expect(status.badge == "1:19:30")
        #expect(status.compactTitle == "1:19:30")
        #expect(SidebarStatus.make(state(.recording)).title == "Recording \u{00B7} Manual")
    }

    @Test func recordingUntilStoppedSaysSo() {
        var manual = state(.recording)
        manual.isRecordingUntilStopped = true
        let status = SidebarStatus.make(manual, elapsed: 2830)
        #expect(status.title == "Recording \u{00B7} Manual")
        #expect(status.detail == "47:10 \u{00B7} stops only when you stop it")
        #expect(status.badge == "47:10")
    }

    @Test func stoppingDisablesStop() {
        let status = SidebarStatus.make(state(.stopping, appName: "Zoom"), elapsed: 2830)
        #expect(status.title == "Stopping\u{2026}")
        #expect(status.detail == "47:10")
        #expect(!status.stopEnabled)
    }

    @Test func micReleaseHoldExplainsAndOffersStop() {
        let status = SidebarStatus.make(state(.recording, appName: "Google Meet", holding: true), elapsed: 10)
        #expect(status.title == "Recording \u{00B7} Google Meet")
        #expect(status.detail == SidebarStatus.holdHint)
        #expect(status.actions == [.stop, .discard])
        #expect(status.itemTitle == "Recording")
        #expect(status.badge == "mic off")
    }

    @Test func farEndSilenceWarnsWhileRecording() {
        let silent = AppError(kind: .farEndSilent, message: FarEndSilenceWatch.message)
        let status = SidebarStatus.make(state(.recording, errors: [silent]), elapsed: 10)
        #expect(status.tone == .warning)
        #expect(status.title == "No audio from the other side")
        #expect(status.detail == FarEndSilenceWatch.message)
        #expect(status.actions == [.stop, .discard])
    }

    @Test(arguments: [
        (AppErrorKind.recordingNotSaved, "The recording isn\u{2019}t being saved", "Not saved"),
        (.callAudioMissing, "The other side isn\u{2019}t being recorded", "No audio"),
        (.microphoneMissing, "Your microphone isn\u{2019}t being recorded", "No mic")
    ])
    func missingAudioWarnsWhileRecording(kind: AppErrorKind, title: String, compact: String) {
        let problem = AppError(kind: kind, message: "What to do")
        let status = SidebarStatus.make(state(.recording, errors: [problem]), elapsed: 10)
        #expect(status.tone == .warning)
        #expect(status.title == title)
        #expect(status.detail == "What to do")
        #expect(status.compactTitle == compact)
        #expect(status.actions == [.stop, .discard])
    }

    @Test func missingPermissionWinsOverEverything() {
        let denied = AppError(kind: .missingPermissions, message: "Audio Capture is off for Stenografista.")
        for appState in [state(.idle, errors: [denied]), state(.recording, errors: [denied])] {
            let status = SidebarStatus.make(appState)
            #expect(status.tone == .danger)
            #expect(status.title == "Can\u{2019}t hear the call")
            #expect(status.detail == denied.message)
            #expect(status.actions.first == .openPrivacySettings)
        }
        #expect(SidebarStatus.make(state(.idle, errors: [denied])).inlineActions.isEmpty)
        #expect(SidebarStatus.make(state(.recording, errors: [denied])).inlineActions == [.stop, .discard])
    }

    @Test func processingShowsQueueTitleAndProgress() {
        let status = SidebarStatus.make(
            state(.idle, transcribing: true, progress: .transcribingPercent(40), queue: (1, 2)), processingTitle: "Weekly sync")
        #expect(status.title == "Transcribing")
        #expect(status.trailing == "1 of 2")
        #expect(status.detail == "Weekly sync")
        #expect(status.progress == .fraction(0.4))
        #expect(status.actions == [.recordNow])
        #expect(status.primary == .recordNow)
        #expect(SidebarStatus.make(state(.idle, transcribing: true)).progress == .indeterminate)
    }

    @Test func modelDownloadAndMemory() {
        #expect(SidebarStatus.make(state(.idle, progress: .downloadingModel(percent: 25))).progress == .fraction(0.25))
        let waiting = SidebarStatus.make(state(.idle, memoryDeferred: 3))
        #expect(waiting.title == "Waiting for memory")
        #expect(waiting.detail == "3 queued")
        #expect(waiting.actions == [.recordNow])
    }

    @Test func otherErrorsOfferDetails() {
        let first = AppError(kind: .transcriptionFailed, message: "Model crashed")
        let second = AppError(kind: .importFailed, message: "Bad file")
        let status = SidebarStatus.make(state(.idle, errors: [first, second]))
        #expect(status.tone == .warning)
        #expect(status.title == "Transcription Failed")
        #expect(status.trailing == "+1")
        #expect(status.detail == "Model crashed")
        #expect(status.actions == [.showErrors, .recordNow])
    }
}
