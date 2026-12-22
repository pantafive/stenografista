import Foundation

public enum AudioCleanup {
    // MARK: - Auto-cleanup

    @discardableResult
    public static func cleanOldAudio(directory: String, olderThanDays days: Int) -> Int {
        guard days > 0 else { return 0 }

        let fm = FileManager.default
        let url = URL(fileURLWithPath: directory)

        guard let contents = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.creationDateKey],
            options: .skipsHiddenFiles
        ) else {
            Log.info("AudioCleanup: could not read directory \(directory)", tag: "AudioCleanup")
            return 0
        }

        let threshold = Date().addingTimeInterval(-Double(days) * 86400)
        let mergedFiles = contents.filter { $0.lastPathComponent.hasSuffix("_merged.m4a") }

        var deletedCount = 0

        for fileURL in mergedFiles {
            let creationDate: Date
            if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
               let date = attrs[.creationDate] as? Date {
                creationDate = date
            } else {
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
                let filename = fileURL.lastPathComponent
                let prefix = PathUtils.timestampPrefix(fromMergedFilename: filename)
                creationDate = formatter.date(from: prefix) ?? Date()
            }

            guard creationDate < threshold else { continue }

            let transcriptPath = PathUtils.transcriptPath(for: fileURL.path)
            guard fm.fileExists(atPath: transcriptPath) else {
                Log.info("AudioCleanup: skipping \(fileURL.lastPathComponent) — no transcript", tag: "AudioCleanup")
                continue
            }

            let deleted = deleteAudio(mergedPath: fileURL.path)
            if !deleted.isEmpty {
                deletedCount += 1
                Log.info("AudioCleanup: deleted \(deleted.count) audio file(s) for \(fileURL.lastPathComponent)", tag: "AudioCleanup")
            }
        }

        if deletedCount > 0 {
            Log.info("AudioCleanup: cleaned \(deletedCount) session(s) older than \(days) day(s)", tag: "AudioCleanup")
        }

        return deletedCount
    }

    // MARK: - WAV cleanup

    @discardableResult
    public static func deleteWAVs(mergedPath: String) -> Int {
        let fm = FileManager.default
        let mergedURL = URL(fileURLWithPath: mergedPath)
        let dirURL = mergedURL.deletingLastPathComponent()
        let prefix = PathUtils.timestampPrefix(fromMergedFilename: mergedURL.lastPathComponent)

        let wavs = [
            dirURL.appendingPathComponent("\(prefix)_mic.wav").path,
            dirURL.appendingPathComponent("\(prefix)_system.wav").path
        ]

        var deleted = 0
        for path in wavs where fm.fileExists(atPath: path) {
            do {
                try fm.removeItem(atPath: path)
                deleted += 1
            } catch {
                Log.info("AudioCleanup: failed to delete \(path): \(error.localizedDescription)", tag: "AudioCleanup")
            }
        }
        return deleted
    }

    // MARK: - Single session cleanup

    @discardableResult
    public static func deleteAudio(mergedPath: String) -> [String] {
        let fm = FileManager.default
        var deleted: [String] = []
        for path in audioPaths(mergedPath: mergedPath) {
            guard fm.fileExists(atPath: path) else { continue }
            do {
                try fm.removeItem(atPath: path)
                deleted.append(path)
            } catch {
                Log.info("AudioCleanup: failed to delete \(path): \(error.localizedDescription)", tag: "AudioCleanup")
            }
        }
        return deleted
    }

    public static func audioPaths(mergedPath: String) -> [String] {
        let mergedURL = URL(fileURLWithPath: mergedPath)
        let dirURL = mergedURL.deletingLastPathComponent()
        let prefix = PathUtils.timestampPrefix(fromMergedFilename: mergedURL.lastPathComponent)
        return [
            mergedPath,
            dirURL.appendingPathComponent("\(prefix)_mic.wav").path,
            dirURL.appendingPathComponent("\(prefix)_system.wav").path
        ] + PathUtils.transcriptDebugSuffixes.map { PathUtils.derivedPath(from: mergedPath, suffix: $0, ext: "json") }
    }

    // MARK: - Immediate cleanup

    @discardableResult
    public static func cleanImmediately(mergedPath: String) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: mergedPath) else { return false }

        let transcriptPath = PathUtils.transcriptPath(for: mergedPath)
        guard fm.fileExists(atPath: transcriptPath) else {
            let name = URL(fileURLWithPath: mergedPath).lastPathComponent
            Log.info("AudioCleanup: immediate cleanup skipped — no transcript for \(name)", tag: "AudioCleanup")
            return false
        }

        let deleted = deleteAudio(mergedPath: mergedPath)
        if !deleted.isEmpty {
            let filename = URL(fileURLWithPath: mergedPath).lastPathComponent
            Log.info("AudioCleanup: immediately deleted \(deleted.count) file(s) for \(filename)", tag: "AudioCleanup")
            return true
        }
        return false
    }

    // MARK: - Storage info

    public static func audioStorageInfo(directory: String) -> (bytes: Int64, count: Int) {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: directory)

        guard let contents = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey],
            options: .skipsHiddenFiles
        ) else {
            return (0, 0)
        }

        let mergedFiles = contents.filter { $0.lastPathComponent.hasSuffix("_merged.m4a") }
        var totalBytes: Int64 = 0

        for fileURL in mergedFiles {
            if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
               let size = attrs[.size] as? Int64 {
                totalBytes += size
            }
        }

        return (totalBytes, mergedFiles.count)
    }
}
