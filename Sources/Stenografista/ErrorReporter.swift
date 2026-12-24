import Foundation
import UserNotifications

public enum AppErrorKind: String, CaseIterable, Sendable {
    case transcriptionFailed = "transcription_failed"
    case summarizationFailed = "summarization_failed"
    case modelDownloadFailed = "model_download_failed"
    case mergeFailed = "merge_failed"
    case insufficientMemory = "insufficient_memory"
    case missingPermissions = "missing_permissions"
    case outputDirectoryInaccessible = "output_directory_inaccessible"
    case farEndSilent = "far_end_silent"
    case callAudioMissing = "call_audio_missing"
    case microphoneMissing = "microphone_missing"
    case recordingNotSaved = "recording_not_saved"
    case importFailed = "import_failed"

    public var displayName: String {
        switch self {
        case .transcriptionFailed: return "Transcription Failed"
        case .summarizationFailed: return "Summarization Failed"
        case .modelDownloadFailed: return "Model Download Failed"
        case .mergeFailed: return "Merge Failed"
        case .insufficientMemory: return "Insufficient Memory"
        case .missingPermissions: return "Missing Permissions"
        case .outputDirectoryInaccessible: return "Recording Didn\u{2019}t Start"
        case .farEndSilent: return "No Audio From the Other Side"
        case .callAudioMissing: return "The Other Side Isn\u{2019}t Being Recorded"
        case .microphoneMissing: return "Your Microphone Isn\u{2019}t Being Recorded"
        case .recordingNotSaved: return "The Recording Isn\u{2019}t Being Saved"
        case .importFailed: return "Import Failed"
        }
    }
}

public struct AppError: Sendable {
    public let kind: AppErrorKind
    public let message: String
    public let hint: String?
    public let timestamp: Date

    public init(kind: AppErrorKind, message: String, hint: String? = nil, timestamp: Date = Date()) {
        self.kind = kind
        self.message = message
        self.hint = hint
        self.timestamp = timestamp
    }
}

public final class ErrorReporter: ErrorReporting, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.pantafive.stenografista.errors")

    private var errors: [AppErrorKind: AppError] = [:]

    private var notifiedKinds: Set<AppErrorKind> = []

    private let snapshotLock = NSLock()
    private var _activeErrorsSnapshot: [AppError] = []

    public var onChange: (() -> Void)?

    public var notificationsEnabled: Bool = true

    public var activeErrors: [AppError] {
        snapshotLock.withLock { _activeErrorsSnapshot }
    }

    public var errorCount: Int {
        activeErrors.count
    }

    /// Rebuild snapshot after every mutation. Must be called on queue.
    private func refreshSnapshot() {
        let snapshot = errors.values.sorted { $0.timestamp > $1.timestamp }
        snapshotLock.withLock { _activeErrorsSnapshot = snapshot }
    }

    public init() { /* no-op */ }

    public func report(_ kind: AppErrorKind, message: String, hint: String? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            let error = AppError(kind: kind, message: message, hint: hint)
            self.errors[kind] = error
            self.refreshSnapshot()
            Log.info("Error reported: \(kind.displayName)", tag: "ErrorReporter")

            if !self.notifiedKinds.contains(kind) {
                self.notifiedKinds.insert(kind)
                if self.notificationsEnabled {
                    self.sendNotification(error)
                }
            }

            self.onChange?()
        }
    }

    public func resolve(_ kind: AppErrorKind) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.errors.removeValue(forKey: kind) != nil else { return }
            self.refreshSnapshot()
            Log.info("Error resolved: \(kind.displayName)", tag: "ErrorReporter")
            self.notifiedKinds.remove(kind)
            self.onChange?()
        }
    }

    public func resolveAll() {
        queue.async { [weak self] in
            guard let self else { return }
            guard !self.errors.isEmpty else { return }
            self.errors.removeAll()
            self.refreshSnapshot()
            self.notifiedKinds.removeAll()
            self.onChange?()
        }
    }

    // MARK: - System Notifications

    public func notify(title: String, body: String, identifier: String = UUID().uuidString) {
        queue.async { [weak self] in
            guard let self, self.notificationsEnabled else { return }
            guard Bundle.main.bundleIdentifier != nil else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body

            let request = UNNotificationRequest(
                identifier: identifier,
                content: content,
                trigger: nil
            )

            UNUserNotificationCenter.current().add(request) { error in
                if let error {
                    Log.info("Failed to deliver notification: \(error)", tag: "ErrorReporter")
                }
            }
        }
    }

    private func sendNotification(_ error: AppError) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = error.kind.displayName
        content.body = error.message
        if let hint = error.hint {
            content.body += "\n\(hint)"
        }
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: "error-\(error.kind.rawValue)",
            content: content,
            trigger: nil
        )

        UNUserNotificationCenter.current().add(request) { deliveryError in
            if let deliveryError {
                Log.info("Failed to deliver notification: \(deliveryError)", tag: "ErrorReporter")
            }
        }
    }
}
