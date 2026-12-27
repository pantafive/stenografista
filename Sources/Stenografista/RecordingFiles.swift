import Foundation

enum RecordingFiles {
    static let lock = NSRecursiveLock()
    static let lockedSuffix = "locked"
    private static var deleted: Set<String> = []

    static func write(to path: String, _ body: () throws -> Void) throws {
        try lock.withLock {
            guard !isDeleted(path) else { throw CancellationError() }
            try body()
        }
    }

    static func delete(_ mergedPath: String, _ moveAway: ([String]) -> Void) {
        let prefix = prefix(mergedPath)
        unlessLocked(mergedPath) {
            deleted.insert(prefix)
            let files = files(prefix)
            let neighbours = ["merged.m4a", "transcript.srt"]
                .flatMap { end in files.filter { $0.hasSuffix("_" + end) }.map { String($0.dropLast(end.count)) } }
                .filter { $0 != prefix }
            moveAway(files.filter { file in !neighbours.contains { file.hasPrefix($0) } })
        }
    }

    @discardableResult
    static func unlessLocked<Removed>(_ mergedPath: String, _ remove: () -> Removed) -> Removed? {
        lock.withLock { isLocked(mergedPath) ? nil : remove() }
    }

    static func isLocked(_ mergedPath: String) -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: prefix(mergedPath) + lockedSuffix)
            return true
        } catch CocoaError.fileReadNoSuchFile {
            return false
        } catch {
            return true
        }
    }

    static func setLocked(_ locked: Bool, _ mergedPath: String) throws {
        let mark = prefix(mergedPath) + lockedSuffix
        try write(to: mark) {
            if locked {
                try Data().write(to: URL(fileURLWithPath: mark))
            } else if isLocked(mergedPath) {
                try FileManager.default.removeItem(atPath: mark)
            }
        }
    }

    static func isDeleted(_ path: String) -> Bool {
        lock.withLock { deleted.contains { path.hasPrefix($0) && files($0).isEmpty } }
    }

    private static func prefix(_ mergedPath: String) -> String {
        let recording = URL(fileURLWithPath: mergedPath)
        let stamp = PathUtils.timestampPrefix(fromMergedFilename: recording.lastPathComponent)
        return recording.deletingLastPathComponent().appendingPathComponent(stamp + "_").path
    }

    private static func files(_ prefix: String) -> [String] {
        let start = URL(fileURLWithPath: prefix)
        let folder = start.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix(start.lastPathComponent) }.map { folder.appendingPathComponent($0).path }
    }
}
