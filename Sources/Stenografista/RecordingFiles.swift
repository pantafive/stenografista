import Foundation

enum RecordingFiles {
    static let lock = NSRecursiveLock()
    private static var deleted: Set<String> = []

    static func write(to path: String, _ body: () throws -> Void) throws {
        try lock.withLock {
            guard !isDeleted(path) else { throw CancellationError() }
            try body()
        }
    }

    static func delete(_ mergedPath: String, _ moveAway: ([String]) -> Void) {
        let recording = URL(fileURLWithPath: mergedPath)
        let stamp = PathUtils.timestampPrefix(fromMergedFilename: recording.lastPathComponent)
        let prefix = recording.deletingLastPathComponent().appendingPathComponent(stamp + "_").path
        lock.withLock {
            deleted.insert(prefix)
            moveAway(files(prefix))
        }
    }

    static func isDeleted(_ path: String) -> Bool {
        lock.withLock { deleted.contains { path.hasPrefix($0) && files($0).isEmpty } }
    }

    private static func files(_ prefix: String) -> [String] {
        let start = URL(fileURLWithPath: prefix)
        let folder = start.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix(start.lastPathComponent) }.map { folder.appendingPathComponent($0).path }
    }
}
