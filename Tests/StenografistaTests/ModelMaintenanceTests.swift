import Foundation
@testable import Stenografista
import Testing

@Suite("ModelMaintenance")
struct ModelMaintenanceTests {
    private func task(model: String) -> PendingResummarize {
        PendingResummarize(
            mergedPath: "/tmp/\(model)_merged.m4a",
            srtPath: "/tmp/\(model)_transcript.srt",
            settings: RecordingMetadata.SummarySettings(
                model: model, language: "ru", customPrompt: "focus on decisions"))
    }

    // MARK: - Retired GigaAM v3 weights

    @Test func legacyGigaAMCacheIsTheV3HubSnapshot() {
        let path = ModelMaintenance.legacyGigaAMCacheDir.path
        #expect(path.hasSuffix("/Library/Caches/models/kruatech/gigaam-v3-mlx"))
    }

    @Test func deletesLegacyGigaAMCacheAndEmptyOwnerDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("kruatech/gigaam-v3-mlx")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data([1]).write(to: legacy.appendingPathComponent("weights.fp16.safetensors"))

        ModelMaintenance.deleteLegacyGigaAMCache(at: legacy)

        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("kruatech").path))
        #expect(FileManager.default.fileExists(atPath: root.path))
    }

    @Test func keepsOwnerDirectoryWithOtherRepos() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appendingPathComponent("kruatech/gigaam-v3-mlx")
        let sibling = root.appendingPathComponent("kruatech/other")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)

        ModelMaintenance.deleteLegacyGigaAMCache(at: legacy)

        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        #expect(FileManager.default.fileExists(atPath: sibling.path))
    }

    // MARK: - Queue migration

    @Test func migratesRetiredTaskOntoTarget() {
        let queue = [task(model: "mlx-community/Qwen3.5-4B-MLX-4bit")]
        let (out, migrated) = ModelMaintenance.migrate(queue: queue, to: Config.defaultSummaryModel)

        #expect(migrated == 1)
        #expect(out[0].settings.model == Config.defaultSummaryModel)
        #expect(out[0].settings.language == "ru")
        #expect(out[0].settings.customPrompt == "focus on decisions")
        #expect(out[0].mergedPath == queue[0].mergedPath)
        #expect(out[0].srtPath == queue[0].srtPath)
    }

    @Test func leavesOfferedModelUntouched() {
        let queue = [task(model: "mlx-community/Qwen3-8B-4bit-AWQ")]
        let (out, migrated) = ModelMaintenance.migrate(queue: queue, to: Config.defaultSummaryModel)

        #expect(migrated == 0)
        #expect(out[0].settings.model == "mlx-community/Qwen3-8B-4bit-AWQ")
    }

    @Test func migratesOnlyRetiredInMixedQueue() {
        let queue = [
            task(model: "mlx-community/gemma-4-e4b-it-4bit"),
            task(model: "mlx-community/Qwen2.5-3B-Instruct-4bit"),
            task(model: "mlx-community/gemma-4-12B-it-4bit")
        ]
        let (out, migrated) = ModelMaintenance.migrate(queue: queue, to: "mlx-community/Qwen3-8B-4bit-AWQ")

        #expect(migrated == 1)
        #expect(out[0].settings.model == "mlx-community/gemma-4-e4b-it-4bit")
        #expect(out[1].settings.model == "mlx-community/Qwen3-8B-4bit-AWQ")
        #expect(out[2].settings.model == "mlx-community/gemma-4-12B-it-4bit")
    }

    @Test func migratesRetiredQwenTasksOntoTheirGemmaReplacements() {
        let queue = [
            task(model: "mlx-community/Qwen3-4B-Instruct-2507-4bit"),
            task(model: "mlx-community/Qwen3-14B-4bit")
        ]
        let (out, migrated) = ModelMaintenance.migrate(queue: queue, to: "mlx-community/Qwen3-8B-4bit-AWQ")

        #expect(migrated == 2)
        #expect(out[0].settings.model == "mlx-community/gemma-4-e4b-it-4bit")
        #expect(out[1].settings.model == "mlx-community/gemma-4-12B-it-4bit")
    }

    @Test func emptyQueueIsNoOp() {
        let (out, migrated) = ModelMaintenance.migrate(queue: [], to: Config.defaultSummaryModel)
        #expect(migrated == 0)
        #expect(out.isEmpty)
    }

    // MARK: - Orphan selection (pure)

    @Test func orphanedIDsKeepsCurrentChoices() {
        let present = ["gemma-4-e4b-it-4bit", "Qwen3.5-4B-MLX-4bit", "Qwen2.5-3B-Instruct-4bit"]
        let keep = ModelMaintenance.currentModelIDs
        let orphans = ModelMaintenance.orphanedIDs(presentRepos: present, keep: keep)

        #expect(orphans.contains("mlx-community/Qwen3.5-4B-MLX-4bit"))
        #expect(orphans.contains("mlx-community/Qwen2.5-3B-Instruct-4bit"))
        #expect(!orphans.contains("mlx-community/gemma-4-e4b-it-4bit"))
    }

    // MARK: - Disk reclaim

    @Test func deletesOnlyRetiredModelDirs() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mm-test-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }

        let current = ["gemma-4-e4b-it-4bit", "Qwen3-8B-4bit-AWQ", "gemma-4-12B-it-4bit"]
        let retired = ["Qwen3.5-4B-MLX-4bit", "Qwen3-4B-Instruct-2507-4bit", "Qwen3-14B-4bit"]
        for name in current + retired {
            let d = root.appendingPathComponent(name)
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
            try "weights".write(to: d.appendingPathComponent("model.safetensors"), atomically: true, encoding: .utf8)
        }

        let deleted = ModelMaintenance.deleteOrphanedSummaryModels(in: root)

        #expect(Set(deleted) == Set(retired.map { "mlx-community/" + $0 }))
        for name in current { #expect(fm.fileExists(atPath: root.appendingPathComponent(name).path)) }
        for name in retired { #expect(!fm.fileExists(atPath: root.appendingPathComponent(name).path)) }
    }

    @Test func missingCacheDirIsNoOp() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("nope-\(UUID().uuidString)")
        #expect(ModelMaintenance.deleteOrphanedSummaryModels(in: missing).isEmpty)
    }
}
