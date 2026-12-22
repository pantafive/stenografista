import Foundation

public struct AppControlPresentation: Equatable {
    public enum Phase: Equatable {
        case idle, pendingConsent, recording, stopping
    }

    public let phase: Phase
    public let statusTitle: String
    public let lastDecisionTitle: String?
    private var isRecordingUntilStopped = false

    public var canStart: Bool { phase == .idle || phase == .pendingConsent }
    public var showsStop: Bool { phase == .recording || phase == .stopping }
    public var canStop: Bool { phase == .recording }
    public var canDiscard: Bool { showsStop }
    public var canIgnoreCall: Bool { phase == .pendingConsent }

    public var stopTitle: String { isRecordingUntilStopped ? "Stop Manual Recording" : "Stop Recording" }
    public var stopToolTip: String? {
        guard isRecordingUntilStopped else { return nil }
        return "You started this recording by hand, so Stenografista can\u{2019}t tell when it should stop. "
            + "It keeps recording until you stop it."
    }

    public init(_ s: AppState) {
        switch s.state {
        case .pendingConsent:
            phase = .pendingConsent
            statusTitle = "Call detected..."
        case .recording:
            phase = .recording
            statusTitle = Self.recordingStatusTitle(s)
        case .stopping:
            phase = .stopping
            statusTitle = "Stopping..."
        case .idle:
            phase = .idle
            statusTitle = Self.idleStatusTitle(s)
        }
        lastDecisionTitle = s.lastDecision?.menuTitle()
        isRecordingUntilStopped = s.isRecordingUntilStopped
    }

    public static let starting = Self(phase: .idle, statusTitle: "Starting...", lastDecisionTitle: nil)

    private init(phase: Phase, statusTitle: String, lastDecisionTitle: String?) {
        self.phase = phase
        self.statusTitle = statusTitle
        self.lastDecisionTitle = lastDecisionTitle
    }

    private static func recordingStatusTitle(_ s: AppState) -> String {
        if s.isTranscribing, let progress = s.progressStatus {
            return "Recording... (\(progress.compactText))"
        }
        if s.isTranscribing {
            return "Recording... (Transcribing previous)"
        }
        return "Recording..."
    }

    private static func idleStatusTitle(_ s: AppState) -> String {
        if s.isMerging { return "Merging audio tracks..." + fileQueueSuffix(s) }
        if s.isSummarizing { return (s.progressStatus?.displayText ?? "Summarizing...") + fileQueueSuffix(s) }
        if s.isTranscribing { return (s.progressStatus?.displayText ?? "Transcribing...") + fileQueueSuffix(s) }
        if let progress = s.progressStatus, case .downloadingModel = progress { return progress.displayText }
        if let progress = s.progressStatus, case .loadingModelWeights = progress { return progress.displayText }
        if let countdown = s.retryCountdownText { return countdown }
        if s.memoryDeferredCount > 0 {
            return "Waiting for memory (\(s.memoryDeferredCount) queued)"
        }
        return s.errorCount > 0
            ? "Waiting for calls (\(s.errorCount) \(s.errorCount == 1 ? "error" : "errors"))"
            : "Waiting for calls"
    }

    private static func fileQueueSuffix(_ s: AppState) -> String {
        guard s.fileQueueTotal > 1 else { return "" }
        return " [\(s.fileQueueCurrent)/\(s.fileQueueTotal)]"
    }

    public static func listedErrors(_ s: AppState) -> [AppError] {
        guard s.state != .idle else { return s.errors }
        let told = SidebarStatus.make(s).detail
        return s.errors.filter { $0.message != told }
    }

    public static func errorTitle(_ error: AppError) -> String {
        let title = "\(error.kind.displayName): \(error.message)"
        return title.count > 78 ? String(title.prefix(75)) + "..." : title
    }
}
