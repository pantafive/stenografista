import AVFoundation
import Foundation

public enum MergeRecovery {
    @discardableResult
    public static func recoverCorruptMerges(directory: String) async -> Int {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: directory)

        guard let contents = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles
        ) else {
            log("Could not read directory \(directory)")
            return 0
        }

        let mergedFiles = contents.filter { $0.lastPathComponent.hasSuffix("_merged.m4a") }

        guard !mergedFiles.isEmpty else { return 0 }

        log("Scanning \(mergedFiles.count) session(s) for corrupt M4A files...")

        var recoveredCount = 0

        for fileURL in mergedFiles {
            let mergedPath = fileURL.path
            let filename = fileURL.lastPathComponent

            let prefix = PathUtils.timestampPrefix(fromMergedFilename: filename)
            let dirURL = URL(fileURLWithPath: mergedPath).deletingLastPathComponent()
            let micPath = dirURL.appendingPathComponent("\(prefix)_mic.wav").path
            let systemPath = dirURL.appendingPathComponent("\(prefix)_system.wav").path

            let micExists = fm.fileExists(atPath: micPath)
            let systemExists = fm.fileExists(atPath: systemPath)
            guard micExists || systemExists else { continue }

            let isValid = await AudioMerger.validateM4A(mergedPath)
            if isValid { continue }

            log("Corrupt M4A found: \(filename)")

            log("  Sibling WAVs found (mic=\(micExists), system=\(systemExists)), attempting re-merge...")

            try? fm.removeItem(atPath: mergedPath)

            let merger = AudioMerger()
            do {
                try await merger.merge(micPath: micPath, systemPath: systemPath, outputPath: mergedPath)
            } catch {
                log("  Re-merge failed for \(filename): \(error)")
                continue
            }

            let recoveredValid = await AudioMerger.validateM4A(mergedPath)
            if recoveredValid {
                log("  Recovery successful: \(filename)")
                recoveredCount += 1
            } else {
                log("  Re-merge produced invalid M4A for \(filename) — WAVs preserved")
            }
        }

        if recoveredCount > 0 {
            log("Recovery complete: \(recoveredCount) session(s) recovered")
        }

        return recoveredCount
    }

    private static func log(_ message: String) {
        Log.info(message, tag: "MergeRecovery")
    }
}
