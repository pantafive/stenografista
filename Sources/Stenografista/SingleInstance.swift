import AppKit
import Foundation

public enum SingleInstance {
    static let timeout: TimeInterval = 4
    static let pollInterval: TimeInterval = 0.05

    static func requestName(_ bundleID: String) -> Notification.Name { .init("\(bundleID).activate") }
    static func replyName(_ bundleID: String) -> Notification.Name { .init("\(bundleID).activate-reply") }

    static var appBundleID: String? {
        Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.bundleIdentifier : nil
    }

    static func shouldAsk(bundleID: String?, otherInstances: Int) -> Bool {
        bundleID != nil && otherInstances > 0
    }

    static func isReply(object: Any?, to requestID: String) -> Bool {
        (object as? String) == requestID
    }

    static func keepWaiting(replied: Bool, now: Date, deadline: Date) -> Bool {
        !replied && now < deadline
    }

    public static func handOverToRunningCopy() -> Bool {
        let bundleID = appBundleID
        let others = bundleID.map { id in
            NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }.count
        } ?? 0
        guard shouldAsk(bundleID: bundleID, otherInstances: others), let bundleID else { return false }

        let center = DistributedNotificationCenter.default()
        let requestID = UUID().uuidString
        final class Reply: @unchecked Sendable { var arrived = false }
        let reply = Reply()
        let token = center.addObserver(forName: replyName(bundleID), object: nil, queue: .main) { note in
            if isReply(object: note.object, to: requestID) { reply.arrived = true }
        }
        defer { center.removeObserver(token) }
        center.postNotificationName(requestName(bundleID), object: requestID, deliverImmediately: true)

        let deadline = Date().addingTimeInterval(timeout)
        while keepWaiting(replied: reply.arrived, now: Date(), deadline: deadline) {
            _ = RunLoop.main.run(mode: .default, before: min(deadline, Date().addingTimeInterval(pollInterval)))
        }
        Log.info(reply.arrived
            ? "Another copy (\(others)) answered — handing over and exiting"
            : "Another copy (\(others)) is running but did not answer in \(Int(timeout))s — starting anyway",
            tag: "SingleInstance")
        return reply.arrived
    }

    public static func answerRequests(show: @escaping () -> Void) -> NSObjectProtocol? {
        guard let bundleID = appBundleID else { return nil }
        let center = DistributedNotificationCenter.default()
        return center.addObserver(forName: requestName(bundleID), object: nil, queue: .main) { note in
            guard let requestID = note.object as? String else { return }
            center.postNotificationName(replyName(bundleID), object: requestID, deliverImmediately: true)
            Log.info("A second copy was launched — bringing this one forward", tag: "SingleInstance")
            show()
        }
    }
}
