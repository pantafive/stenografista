import Foundation
@testable import Stenografista

final class MockErrorReporter: ErrorReporting {
    // MARK: - ErrorReporting conformance

    var activeErrors: [AppError] = []
    var errorCount: Int { activeErrors.count }
    var onChange: (() -> Void)?

    // MARK: - Tracked calls

    private(set) var reportedErrors: [(AppErrorKind, String, String?)] = []
    private(set) var resolvedKinds: [AppErrorKind] = []
    private(set) var notifications: [(title: String, body: String, identifier: String)] = []

    // MARK: - ErrorReporting methods

    func report(_ kind: AppErrorKind, message: String, hint: String?) {
        reportedErrors.append((kind, message, hint))
    }

    func resolve(_ kind: AppErrorKind) {
        resolvedKinds.append(kind)
        activeErrors.removeAll { $0.kind == kind }
    }

    func resolveAll() {
        activeErrors.removeAll()
    }

    func notify(title: String, body: String, identifier: String) {
        notifications.append((title: title, body: body, identifier: identifier))
    }
}
