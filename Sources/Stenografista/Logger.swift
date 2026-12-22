import Foundation

public enum Log {
    public static let appLogPath = NSHomeDirectory() + "/Library/Logs/Stenografista/stenografista.log"

    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let queue = DispatchQueue(label: "com.pantafive.stenografista.log")

    private static var logFile: LogFile?

    public static func configure(file path: String?) {
        queue.async { logFile = path.flatMap { LogFile(path: $0) } }
    }

    public static func info(_ message: String, tag: String) {
        let timestamp = formatter.string(from: Date())
        let line = Data("[\(timestamp)] [\(tag)] \(message)\n".utf8)
        queue.async {
            try? FileHandle.standardError.write(contentsOf: line)
            logFile?.append(line)
        }
    }

    // MARK: - Throttled logging

    private struct ThrottleState {
        var lastEmit: Date
        var suppressed: Int
    }
    private static var throttleStates: [String: ThrottleState] = [:]

    public static func throttled(_ message: String, tag: String, key: String, minInterval: TimeInterval = 60) {
        let now = Date()
        queue.async {
            if let state = throttleStates[key], now.timeIntervalSince(state.lastEmit) < minInterval {
                throttleStates[key]?.suppressed += 1
                return
            }
            let suppressed = throttleStates[key]?.suppressed ?? 0
            throttleStates[key] = ThrottleState(lastEmit: now, suppressed: 0)
            var rendered = message
            if suppressed > 0 { rendered += " (repeated \(suppressed)× since last shown)" }
            let line = Data("[\(formatter.string(from: now))] [\(tag)] \(rendered)\n".utf8)
            try? FileHandle.standardError.write(contentsOf: line)
            logFile?.append(line)
        }
    }
}
