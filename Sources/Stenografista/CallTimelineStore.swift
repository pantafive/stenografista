import Foundation

public final class CallTimelineStore: @unchecked Sendable {
    static let marginMs: Double = 30_000
    static let graceAfterRecording: TimeInterval = 30

    struct Target {
        let mergedPath: String
        let startedAt: Date
        var endedAt: Date?
        var calls: [String: [String: Any]]
    }

    private let queue = DispatchQueue(label: "com.pantafive.stenografista.call-timeline")
    private var target: Target?
    private let lock = NSLock()
    private var _lastContact: Date?
    private var _lastService: String?

    public init() {
        target = nil
    }

    public var lastContact: (at: Date, service: String?)? {
        lock.lock()
        defer { lock.unlock() }
        return _lastContact.map { ($0, _lastService) }
    }

    // MARK: - Recording

    public func setActiveRecording(mergedPath: String?, at now: Date = Date()) {
        queue.async {
            if let mergedPath {
                guard self.target?.mergedPath != mergedPath else { return }
                self.target = Target(mergedPath: mergedPath, startedAt: now, endedAt: nil, calls: [:])
            } else if self.target?.endedAt == nil {
                self.target?.endedAt = now
            }
        }
    }

    public func discardRecording(mergedPath: String) {
        queue.async {
            if self.target?.mergedPath == mergedPath { self.target = nil }
            try? FileManager.default.removeItem(atPath: CallIdentityMatcher.callFilePath(for: mergedPath))
        }
    }

    public var isRecording: Bool {
        queue.sync { target != nil && target?.endedAt == nil }
    }

    func flush() { queue.sync { _ = target } }

    // MARK: - Ingest

    public func ingest(_ envelope: [String: Any], from source: String, now: Date = Date()) {
        guard let payload = envelope["payload"] as? [String: Any] else { return }
        let service = payload["service"] as? String
        lock.lock()
        let isNew = _lastContact.map { now.timeIntervalSince($0) > 60 } ?? true
        _lastContact = now
        _lastService = service
        lock.unlock()
        if isNew { Log.info("Call timeline contact from \(source), service \(service ?? "unknown")", tag: "CallIdentity") }
        queue.sync { store(payload, envelope: envelope, now: now) }
    }

    private func store(_ payload: [String: Any], envelope: [String: Any], now: Date) {
        guard var target else { return }
        if let ended = target.endedAt, now.timeIntervalSince(ended) > Self.graceAfterRecording { self.target = nil; return }
        let timeline = payload["timeline"] as? [String: Any]
        let key = [payload["host"], timeline?["startedAt"], envelope["tabId"], envelope["frameId"]]
            .map { $0.map { "\($0)" } ?? "-" }.joined(separator: "|")
        let from = target.startedAt.timeIntervalSince1970 * 1000 - Self.marginMs
        let to = target.endedAt.map { $0.timeIntervalSince1970 * 1000 + Self.marginMs }
        let path = CallIdentityMatcher.callFilePath(for: target.mergedPath)
        if target.calls.isEmpty, let data = FileManager.default.contents(atPath: path),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let calls = root["calls"] as? [String: [String: Any]] {
            target.calls = calls
        }
        target.calls[key] = Self.trim(payload, fromMs: from, toMs: to)
        self.target = target
        do {
            let data = try JSONSerialization.data(withJSONObject: ["protocol": 1, "calls": target.calls], options: [.sortedKeys])
            try RecordingFiles.write(to: path) { try data.write(to: URL(fileURLWithPath: path), options: .atomic) }
        } catch {
            Log.info("Call timeline write failed: \(error)", tag: "CallIdentity")
        }
    }

    static func trim(_ payload: [String: Any], fromMs: Double, toMs: Double?) -> [String: Any] {
        func inside(_ seg: [String: Any]) -> Bool {
            guard let start = seg["startMs"] as? Double, let end = seg["endMs"] as? Double else { return false }
            return end >= fromMs && (toMs.map { start <= $0 } ?? true)
        }
        var out = payload
        out.removeValue(forKey: "speakers")
        guard var timeline = payload["timeline"] as? [String: Any] else { return out }
        timeline["segments"] = (timeline["segments"] as? [[String: Any]] ?? []).filter(inside)
        timeline.removeValue(forKey: "open")
        if var me = timeline["self"] as? [String: Any] {
            me["segments"] = (me["segments"] as? [[String: Any]] ?? []).filter(inside)
            let mute = me["mute"] as? [[String: Any]] ?? []
            let time = { (m: [String: Any]) in m["t"] as? Double ?? 0 }
            let before = mute.last { time($0) < fromMs }
            let within = mute.filter { entry in time(entry) >= fromMs && (toMs.map { time(entry) <= $0 } ?? true) }
            me["mute"] = (before.map { [$0] } ?? []) + within
            timeline["self"] = me
        }
        out["timeline"] = timeline
        return out
    }
}
