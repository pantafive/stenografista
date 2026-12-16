import Foundation

enum ModelMaintenance {
    static var currentModelIDs: Set<String> { Set(Config.summaryModelChoices.map(\.id)) }

    static func isCurrent(_ id: String) -> Bool { currentModelIDs.contains(id) }

    static var summaryCacheDir: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches")
        return caches.appendingPathComponent("models/mlx-community", isDirectory: true)
    }

    static var legacyGigaAMCacheDir: URL {
        summaryCacheDir.deletingLastPathComponent().appendingPathComponent("kruatech/gigaam-v3-mlx", isDirectory: true)
    }

    static func deleteLegacyGigaAMCache(at dir: URL? = nil) {
        let target = dir ?? legacyGigaAMCacheDir
        let fm = FileManager.default
        guard fm.fileExists(atPath: target.path) else { return }
        do {
            try fm.removeItem(at: target)
            Log.info("Deleted retired GigaAM v3 weights at \(target.path)", tag: "ModelMaintenance")
        } catch {
            Log.info("Failed to delete \(target.path): \(error)", tag: "ModelMaintenance")
            return
        }
        let owner = target.deletingLastPathComponent()
        if (try? fm.contentsOfDirectory(atPath: owner.path))?.isEmpty == true {
            try? fm.removeItem(at: owner)
        }
    }

    // MARK: - Queue migration

    static func migrate(queue: [PendingResummarize], to target: String)
        -> (queue: [PendingResummarize], migrated: Int) {
        var migrated = 0
        let out = queue.map { task -> PendingResummarize in
            guard !isCurrent(task.settings.model) else { return task }
            migrated += 1
            let s = task.settings
            let settings = RecordingMetadata.SummarySettings(
                model: Config.offeredSummaryModel(for: s.model, fallback: target),
                language: s.language, customPrompt: s.customPrompt)
            return PendingResummarize(mergedPath: task.mergedPath, srtPath: task.srtPath, settings: settings)
        }
        return (out, migrated)
    }

    // MARK: - Disk reclaim

    static func orphanedIDs(presentRepos: [String], keep: Set<String>) -> [String] {
        presentRepos.map { "mlx-community/" + $0 }.filter { !keep.contains($0) }
    }

    @discardableResult
    static func deleteOrphanedSummaryModels(in dir: URL? = nil) -> [String] {
        let keep = currentModelIDs
        guard !keep.isEmpty else { return [] }

        let cacheDir = dir ?? summaryCacheDir
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: cacheDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        else { return [] }

        let presentRepos = entries.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        }.map { $0.lastPathComponent }
        let toDelete = Set(orphanedIDs(presentRepos: presentRepos, keep: keep))

        var deleted: [String] = []
        for entry in entries {
            let id = "mlx-community/" + entry.lastPathComponent
            guard toDelete.contains(id) else { continue }
            do {
                try fm.removeItem(at: entry)
                deleted.append(id)
                Log.info("Deleted retired summary model: \(id)", tag: "ModelMaintenance")
            } catch {
                Log.info("Failed to delete \(id): \(error)", tag: "ModelMaintenance")
            }
        }
        return deleted
    }
}
