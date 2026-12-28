import Foundation

public struct MicRestart: Sendable, Equatable {
    public enum Reason: String, Sendable {
        case configurationChange
        case defaultInputChanged
        case engineStopped
    }

    public var atSeconds: Double
    public var gapMs: Int?
    public var from: String?
    public var to: String?
    public var reason: Reason

    public init(atSeconds: Double, gapMs: Int? = nil, from: String?, to: String?, reason: Reason) {
        self.atSeconds = atSeconds
        self.gapMs = gapMs
        self.from = from
        self.to = to
        self.reason = reason
    }
}

struct MicRouteGuard {
    static let routeSettle: TimeInterval = 1.5
    static let settleWindow: TimeInterval = 1.5
    static let settleDeadline: TimeInterval = 5
    static let aliveWithin: TimeInterval = 1
    static let debounce: TimeInterval = 0.5
    static let retryDelay: TimeInterval = 2
    static let stallAfter: TimeInterval = 5
    static let stormWindow: TimeInterval = 30
    static let stormLimit = 3

    enum ConfigChangeAction: Equatable {
        case restart(after: TimeInterval)
        case verify(after: TimeInterval)
    }

    private(set) var restarts: [Date] = []

    static func configChangeAction(now: Date, attachedAt: Date, engineRunning: Bool) -> ConfigChangeAction {
        guard engineRunning, now.timeIntervalSince(attachedAt) <= settleWindow else {
            return .restart(after: debounce)
        }
        let untilDeadline = attachedAt.addingTimeInterval(settleDeadline).timeIntervalSince(now)
        return .verify(after: max(untilDeadline, debounce))
    }

    static func isFlowing(lastBufferAt: Date?, attachedAt: Date, now: Date) -> Bool {
        guard let last = lastBufferAt, last > attachedAt else { return false }
        return now.timeIntervalSince(last) < aliveWithin
    }

    static func isStalled(lastBufferAt: Date?, attachedAt: Date, now: Date) -> Bool {
        guard now.timeIntervalSince(attachedAt) >= stallAfter else { return false }
        let latest = max(lastBufferAt ?? attachedAt, attachedAt)
        return now.timeIntervalSince(latest) >= stallAfter
    }

    static func isSilent(lastBufferAt: Date?, attachedAt: Date, now: Date) -> Bool {
        (lastBufferAt ?? .distantPast) <= attachedAt && now.timeIntervalSince(attachedAt) >= stallAfter
    }

    func deferral(now: Date) -> Date? {
        let recent = restarts.filter { now.timeIntervalSince($0) < Self.stormWindow }
        guard recent.count >= Self.stormLimit, let oldest = recent.min() else { return nil }
        return oldest.addingTimeInterval(Self.stormWindow)
    }

    mutating func record(_ now: Date) {
        restarts = restarts.filter { now.timeIntervalSince($0) < Self.stormWindow } + [now]
    }

    static func gapMs(since lastOldBuffer: Date, firstBufferAt: Date, carried: TimeInterval) -> Int {
        Int((max(firstBufferAt.timeIntervalSince(lastOldBuffer) - carried, 0) * 1000).rounded())
    }
}
