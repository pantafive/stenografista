import AppKit
import Sparkle

final class OneClickUserDriver: NSObject, SPUUserDriver {
    private let standard: SPUStandardUserDriver

    var isRecording: () -> Bool = { false }
    var stopRecording: (() -> Void)?
    var acceptsNextUpdate = false

    private var pendingInstall: ((SPUUserUpdateChoice) -> Void)?
    private var recordingWatch: Timer?
    private var recordingAlert: NSAlert?
    private var pendingVersion = ""

    init(hostBundle: Bundle) {
        standard = SPUStandardUserDriver(hostBundle: hostBundle, delegate: nil)
        super.init()
    }

    var isWaitingForRecording: Bool { pendingInstall != nil }

    // MARK: - Install gate

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        installWhenRecordingEnds(reply)
    }

    private func installWhenRecordingEnds(_ reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard isRecording() else {
            reply(.install)
            return
        }
        Log.info("Update downloaded during a recording — installing after it ends", tag: "AutoUpdater")
        pendingInstall = reply
        closeStatusWindow()
        let watch = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, !self.isRecording() else { return }
            self.installNow()
        }
        RunLoop.main.add(watch, forMode: .common)
        recordingWatch = watch
        DispatchQueue.main.async { [weak self] in self?.askAboutRecording() }
    }

    private func askAboutRecording() {
        guard isWaitingForRecording, recordingAlert == nil else { return }
        let alert = NSAlert.branded()
        alert.messageText = "Update Waits for the Recording"
        alert.informativeText = pendingVersion.isEmpty
            ? "The update is downloaded. Stenografista will restart to install it as soon as the recording ends."
            : "Version \(pendingVersion) is downloaded. Stenografista will restart to install it as soon as the recording ends."
        alert.addButton(withTitle: "Install After Recording")
        alert.addButton(withTitle: "Stop Recording and Install")
        recordingAlert = alert
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        recordingAlert = nil
        if response == .alertSecondButtonReturn, isWaitingForRecording {
            Log.info("User stopped the recording to install the update", tag: "AutoUpdater")
            stopRecording?()
        }
    }

    private func installNow() {
        guard let reply = pendingInstall else { return }
        endWaiting()
        Log.info("Recording finished — installing the update", tag: "AutoUpdater")
        reply(.install)
    }

    private func endWaiting() {
        pendingInstall = nil
        recordingWatch?.invalidate()
        recordingWatch = nil
        if let window = recordingAlert?.window, NSApp.modalWindow == window {
            NSApp.abortModal()
        }
    }

    private func closeStatusWindow() {
        for window in NSApp.windows where window.isVisible {
            guard let controller = window.windowController else { continue }
            if String(describing: type(of: controller)) == "SUStatusController" {
                window.close()
            }
        }
    }

    // MARK: - SPUUserDriver

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        standard.show(request, reply: reply)
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        guard !acceptsNextUpdate else { return }
        standard.showUserInitiatedUpdateCheck(cancellation: cancellation)
    }

    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        pendingVersion = appcastItem.displayVersionString
        let gatedReply: (SPUUserUpdateChoice) -> Void = { [weak self] choice in
            guard let self, choice == .install, state.stage == .installing else {
                reply(choice)
                return
            }
            self.installWhenRecordingEnds(reply)
        }
        if acceptsNextUpdate {
            acceptsNextUpdate = false
            gatedReply(.install)
            return
        }
        standard.showUpdateFound(with: appcastItem, state: state, reply: gatedReply)
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        standard.showUpdateReleaseNotes(with: downloadData)
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {
        standard.showUpdateReleaseNotesFailedToDownloadWithError(error)
    }

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        acceptsNextUpdate = false
        standard.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement)
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        acceptsNextUpdate = false
        standard.showUpdaterError(error, acknowledgement: acknowledgement)
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        standard.showDownloadInitiated(cancellation: cancellation)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        standard.showDownloadDidReceiveExpectedContentLength(expectedContentLength)
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        standard.showDownloadDidReceiveData(ofLength: length)
    }

    func showDownloadDidStartExtractingUpdate() {
        standard.showDownloadDidStartExtractingUpdate()
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        standard.showExtractionReceivedProgress(progress)
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        standard.showInstallingUpdate(withApplicationTerminated: applicationTerminated, retryTerminatingApplication: retryTerminatingApplication)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        standard.showUpdateInstalledAndRelaunched(relaunched, acknowledgement: acknowledgement)
    }

    func showUpdateInFocus() {
        acceptsNextUpdate = false
        if isWaitingForRecording {
            askAboutRecording()
            return
        }
        standard.showUpdateInFocus()
    }

    func dismissUpdateInstallation() {
        acceptsNextUpdate = false
        endWaiting()
        standard.dismissUpdateInstallation()
    }
}
