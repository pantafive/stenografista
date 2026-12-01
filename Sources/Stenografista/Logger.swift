import Foundation

public enum Log {
    public static let appLogPath = NSHomeDirectory() + "/Library/Logs/Stenografista/stenografista.log"

    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let queue = DispatchQueue(label: "com.pantafive.stenografista.log")

    private static var logFile: FileHandle?

    public static func configure(file path: String?) {
        queue.async {
            try? logFile?.close()
            logFile = path.flatMap(openForAppending)
        }
    }

    private static func openForAppending(_ path: String) -> FileHandle? {
        let dir = URL(fileURLWithPath: path).deletingLastPathComponent().path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        let handle = FileHandle(forWritingAtPath: path)
        _ = try? handle?.seekToEnd()
        return handle
    }

    public static func info(_ message: String, tag: String) {
        let timestamp = formatter.string(from: Date())
        let line = Data("[\(timestamp)] [\(tag)] \(message)\n".utf8)
        queue.async {
            try? FileHandle.standardError.write(contentsOf: line)
            try? logFile?.write(contentsOf: line)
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
            try? logFile?.write(contentsOf: line)
        }
    }
}
