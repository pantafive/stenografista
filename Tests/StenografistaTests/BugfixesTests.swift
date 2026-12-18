import AppKit
import Foundation
@testable import Stenografista
import Testing

// MARK: - Persistent processing status survives a YAML round-trip

@Test func bug_processingStatus_survivesYAMLRoundTrip() throws {
    var meta = RecordingMetadata(createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    meta.processing = RecordingMetadata.ProcessingStatus(
        summaryAttempts: 2,
        terminal: .failed,
        lastReason: "Summarization crashed 3× — model too large"
    )

    let parsed = try #require(RecordingMetadata.parse(yaml: meta.toYAML()))
    let p = try #require(parsed.processing)
    #expect(p.summaryAttempts == 2)
    #expect(p.terminal == .failed)
    #expect(p.lastReason == "Summarization crashed 3× — model too large")
}

@Test func bug_processingStatus_noSpeechRoundTrip() throws {
    var meta = RecordingMetadata(createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    meta.processing = RecordingMetadata.ProcessingStatus(terminal: .noSpeech, lastReason: "No speech detected")

    let parsed = try #require(RecordingMetadata.parse(yaml: meta.toYAML()))
    #expect(parsed.processing?.terminal == .noSpeech)
    #expect(parsed.processing?.lastReason == "No speech detected")
    #expect(parsed.processing?.summaryAttempts == 0)
}

@Test func bug_processingStatus_absentWhenClean() throws {
    let meta = RecordingMetadata(createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    #expect(!meta.toYAML().contains("processing:"))
    let parsed = try #require(RecordingMetadata.parse(yaml: meta.toYAML()))
    #expect(parsed.processing == nil)
}

// MARK: - Watcher excludes terminal paths

@Test func bug_watcher_excludesTerminalPath_stopsSummarizeLoop() {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let prefix = "2026-01-06_10-00-00"
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("\(prefix)_merged.m4a").path
    let srtPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("\(prefix)_transcript.srt").path
    FileManager.default.createFile(atPath: mergedPath, contents: Data())
    FileManager.default.createFile(atPath: srtPath, contents: Data())

    let watcher = OutputDirectoryWatcher(outputDirectory: tmpDir, minFileAge: 0)

    #expect(watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true)
        == .summarize(mergedPath: mergedPath, srtPath: srtPath))

    #expect(watcher.scanOnce(transcriptionEnabled: true, summaryEnabled: true,
                             excludePaths: [mergedPath]) == nil)
}

@Test func bug_scanTerminalPaths_picksUpPersistedTerminalState() throws {
    let tmpDir = makeTmpDir()
    defer { cleanup(tmpDir) }

    let failedPrefix = "2026-01-08_10-00-00"
    let normalPrefix = "2026-06-09_10-00-00"
    let failedMerged = URL(fileURLWithPath: tmpDir).appendingPathComponent("\(failedPrefix)_merged.m4a").path
    let normalMerged = URL(fileURLWithPath: tmpDir).appendingPathComponent("\(normalPrefix)_merged.m4a").path

    var failedMeta = RecordingMetadata(createdAt: Date(timeIntervalSince1970: 1_700_000_000))
    failedMeta.processing = RecordingMetadata.ProcessingStatus(
        summaryAttempts: 3, terminal: .failed, lastReason: "crashed 3×")
    try RecordingMetadataStore.save(failedMeta, to: PathUtils.metaPath(for: failedMerged))
    try RecordingMetadataStore.save(RecordingMetadata(createdAt: Date(timeIntervalSince1970: 1_700_000_100)),
                                    to: PathUtils.metaPath(for: normalMerged))

    let terminal = PostRecordingPipeline.scanTerminalPaths(in: tmpDir)
    #expect(terminal.contains(failedMerged))
    #expect(!terminal.contains(normalMerged))
}

// MARK: - Memory requirement per summary model

@Test func bug_memoryRequired_8B_exceeds4Bbaseline() {
    let fourB = MemoryPressureGuard.summarizationMinimumBytes(forModel: "mlx-community/Qwen3-4B-Instruct-2507-4bit")
    let eightB = MemoryPressureGuard.summarizationMinimumBytes(forModel: "mlx-community/Qwen3-8B-4bit")
    let awq = MemoryPressureGuard.summarizationMinimumBytes(forModel: "mlx-community/Qwen3-8B-4bit-AWQ")

    #expect(fourB == MemoryPressureGuard.summarizationMinimumBytes)
    #expect(eightB > fourB)
    #expect(awq == eightB)
    #expect(eightB >= 3_500_000_000)
}

@Test func bug_memoryAdmission_requiresNormalPressureAndEnoughBytes() {
    let need: UInt64 = 4_750_000_000
    #expect(MemoryPressureGuard.admits(pressure: .normal, availableBytes: need, requiredBytes: need))
    #expect(MemoryPressureGuard.admits(pressure: nil, availableBytes: need + 1, requiredBytes: need))
    #expect(!MemoryPressureGuard.admits(pressure: .normal, availableBytes: need - 1, requiredBytes: need))
    #expect(!MemoryPressureGuard.admits(pressure: .warn, availableBytes: 2 * need, requiredBytes: need))
    #expect(!MemoryPressureGuard.admits(pressure: .critical, availableBytes: 2 * need, requiredBytes: need))
}

@Test func bug_memoryPoll_resumesOnlyRecordingsWhoseRequirementFits() {
    let deferred: [String: UInt64] = [
        "transcribe.m4a": MemoryPressureGuard.transcriptionMinimumBytes,
        "summarize-8b.m4a": MemoryPressureGuard.summarizationMinimumBytes(forModel: "mlx-community/Qwen3-8B-4bit-AWQ")
    ]
    #expect(PostRecordingPipeline.resumablePaths(deferred, pressure: .normal, availableBytes: 3_000_000_000)
        == ["transcribe.m4a"])
    #expect(PostRecordingPipeline.resumablePaths(deferred, pressure: .normal, availableBytes: 5_000_000_000)
        == ["transcribe.m4a", "summarize-8b.m4a"])
    #expect(PostRecordingPipeline.resumablePaths(deferred, pressure: .warn, availableBytes: 5_000_000_000).isEmpty)
}

@Test func bug_paramBillions_parsesAWQid() {
    #expect(MemoryPressureGuard.paramBillions(in: "mlx-community/Qwen3-8B-4bit-AWQ") == 8)
    #expect(MemoryPressureGuard.paramBillions(in: "mlx-community/Qwen3-4B-Instruct-2507-4bit") == 4)
    #expect(MemoryPressureGuard.paramBillions(in: "mlx-community/Qwen3-14B-4bit") == 14)
}

@Test func bug_paramBillions_readsEffectiveAndMixtureOfExpertsNames() {
    #expect(MemoryPressureGuard.paramBillions(in: "mlx-community/gemma-4-e4b-it-4bit") == 4)
    #expect(MemoryPressureGuard.paramBillions(in: "mlx-community/gemma-4-12B-it-4bit") == 12)
}

@Test func bug_memoryRequired_gemma4_coversMeasuredPeak() {
    let e4b = MemoryPressureGuard.summarizationMinimumBytes(forModel: "mlx-community/gemma-4-e4b-it-4bit")
    let twelve = MemoryPressureGuard.summarizationMinimumBytes(forModel: "mlx-community/gemma-4-12B-it-4bit")
    #expect(e4b == 5_300_000_000)
    #expect(e4b >= 5_250_000_000)
    #expect(twelve == 9_000_000_000)
    #expect(twelve >= 8_760_000_000)
}

@Test func bug_memoryRequired_qwen8BKeepsSizeEstimate() {
    let gib = 1_073_741_824.0
    #expect(MemoryPressureGuard.summarizationMinimumBytes(forModel: "mlx-community/Qwen3-8B-4bit-AWQ")
        == MemoryPressureGuard.summarizationMinimumBytes + UInt64(4 * 0.72 * gib))
}

@Test func bug_memoryRequired_everyOfferedModelHasAThreshold() {
    for choice in Config.summaryModelChoices {
        #expect(MemoryPressureGuard.summarizationMinimumBytes(forModel: choice.id)
            > MemoryPressureGuard.summarizationMinimumBytes, "\(choice.id)")
    }
}

@Test func bug_paramBillions_parsesLowercaseSizeButNotBitWidth() {
    #expect(MemoryPressureGuard.paramBillions(in: "mlx-community/gemma-3-text-4b-it-4bit") == 4)
    #expect(MemoryPressureGuard.paramBillions(in: "mlx-community/gemma-3-text-12b-it-4bit") == 12)
    #expect(MemoryPressureGuard.paramBillions(in: "mlx-community/some-model-4bit") == nil)
    #expect(MemoryPressureGuard.paramBillions(in: "mlx-community/model-7b") == 7)
}

@Test func bug_mlxMinMemory_reconciledWithGuard() {
    let id = "mlx-community/Qwen3-8B-4bit-AWQ"
    #expect(MLXSummarizer.minMemoryRequired(for: id)
        == MemoryPressureGuard.summarizationMinimumBytes(forModel: id))
}

@Test func bug_defaultSummaryModel_isGemma4E4B() {
    #expect(Config.defaultSummaryModel == "mlx-community/gemma-4-e4b-it-4bit")
    #expect(Config.summaryModelChoices.first?.id == Config.defaultSummaryModel)
}

@Test func bug_summaryModelChoices_matchPins() {
    let offered = Set(Config.summaryModelChoices.map(\.id))
    #expect(offered == Set(HubModelPins.summaryModels.keys))
    for (id, pin) in HubModelPins.summaryModels {
        #expect(pin.repoId == id)
        #expect(pin.revision.count == 40)
        #expect(pin.files.keys.contains("config.json"), "\(id)")
        #expect(pin.files.keys.contains("tokenizer.json"), "\(id)")
        #expect(pin.files.keys.contains { $0.hasSuffix(".safetensors") }, "\(id)")
    }
}

@Test func bug_gemmaPins_includeChatTemplateAndGenerationConfig() {
    for id in Config.summaryModelChoices.map(\.id) where id.contains("gemma-4") {
        let files = HubModelPins.summaryModels[id]?.files ?? [:]
        #expect(files["chat_template.jinja"] != nil, "\(id)")
        #expect(files["generation_config.json"] != nil, "\(id)")
    }
}

@Test func bug_retiredSummaryModels_areNotOfferedAndMapToOfferedModels() {
    let offered = Set(Config.summaryModelChoices.map(\.id))
    for (retired, replacement) in Config.retiredSummaryModelReplacements {
        #expect(!offered.contains(retired))
        #expect(offered.contains(replacement))
        #expect(Config.offeredSummaryModel(for: retired) == replacement)
    }
    #expect(Config.offeredSummaryModel(for: "mlx-community/Unknown-4bit") == Config.defaultSummaryModel)
    #expect(Config.offeredSummaryModel(for: "mlx-community/Unknown-4bit", fallback: "x") == "x")
    for id in offered { #expect(Config.offeredSummaryModel(for: id, fallback: "x") == id) }
}

@Test func bug_availableMemory_countsReclaimableInactive_soHeavyWorkIsAdmitted() {
    let mb: UInt64 = 1_048_576
    let available = MemoryPressureGuard.reclaimableAdjustedBytes(
        freePages: 174, purgeablePages: 189, inactivePages: 11320, pageSize: mb)

    #expect((174 + 189) * mb < MemoryPressureGuard.summarizationMinimumBytes(
        forModel: "mlx-community/Qwen3-8B-4bit-AWQ"))
    #expect(available >= MemoryPressureGuard.summarizationMinimumBytes(
        forModel: "mlx-community/Qwen3-8B-4bit-AWQ"))
    #expect(available >= MemoryPressureGuard.transcriptionMinimumBytes)
}

@Test func availableMemory_leavesFileCachesOutUnderSwap() {
    // A 32 GB Mac with 4.6 of 6.1 GB swap used and 505,642 file-backed pages, at normal pressure.
    let available = MemoryPressureGuard.reclaimableAdjustedBytes(
        freePages: 70266, purgeablePages: 764, inactivePages: 598_006, pageSize: 16384)

    #expect(available == (70266 + 764 + 299_003) * 16384)
    #expect(available >= MemoryPressureGuard.transcriptionMinimumBytes(for: .gigaam))
    #expect(available < MemoryPressureGuard.summarizationMinimumBytes(forModel: "mlx-community/gemma-4-12B-it-4bit"))
}

@Test func memoryPressureStopsWorkWhateverTheCount() {
    for pressure in [MemoryPressureGuard.PressureLevel.warn, .critical] {
        #expect(!MemoryPressureGuard.admits(pressure: pressure, availableBytes: .max, requiredBytes: 1))
    }
    #expect(MemoryPressureGuard.admits(pressure: .normal, availableBytes: 6_000_000_000,
                                       requiredBytes: MemoryPressureGuard.transcriptionMinimumBytes(for: .gigaam)))
}

@Test func bug_memoryBreakdown_reportsReclaimableInactive() {
    let breakdown = MemoryPressureGuard.memoryBreakdown()
    #expect(breakdown.contains("avail="))
    #expect(breakdown.contains("inactive="))
    #expect(breakdown.contains("fileBacked="))
    #expect(breakdown.contains("total="))
}

// MARK: - File-local helpers (the watcher test file's are private to that file)

private func makeTmpDir() -> String {
    let dir = NSTemporaryDirectory() + "stenoBugfix-" + UUID().uuidString
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    return dir
}

private func cleanup(_ dir: String) {
    try? FileManager.default.removeItem(atPath: dir)
}

@Test @MainActor func bug_recordingsWindow_joinsTheActiveSpace_evenOverFullScreenApps() {
    let window = HideOnCloseWindow(
        contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
        styleMask: [.titled], backing: .buffered, defer: true
    )
    #expect(window.collectionBehavior.contains(.moveToActiveSpace))
    #expect(window.collectionBehavior.contains(.fullScreenAuxiliary))
}

@Test func bug_memoryShortfall_namesPressureWhenBytesSuffice() {
    let page: UInt64 = 16_384
    let mbPages: UInt64 = 1_048_576 / page
    let available = MemoryPressureGuard.reclaimableAdjustedBytes(freePages: 84 * mbPages, purgeablePages: 0,
                                                                  inactivePages: 6_956 * mbPages, pageSize: page)
    let required = MemoryPressureGuard.transcriptionMinimumBytes
    #expect(available >= required)
    #expect(!MemoryPressureGuard.admits(pressure: .warn, availableBytes: available, requiredBytes: required))
    #expect(MemoryPressureGuard.shortfall(pressure: .warn, availableBytes: available, requiredBytes: required)
        == "System memory pressure is high (3562 MB available, 1907 MB needed)")
    #expect(MemoryPressureGuard.shortfall(pressure: .normal, availableBytes: 1_048_576_000, requiredBytes: required)
        == "Not enough free memory (1000 MB available, 1907 MB needed)")
    #expect(MemoryPressureGuard.shortfall(pressure: .critical, availableBytes: available, requiredBytes: required)
        == "System memory pressure is critical (3562 MB available, 1907 MB needed)")
    #expect(MemoryPressureGuard.shortfall(pressure: nil, availableBytes: 1_048_576_000, requiredBytes: required)
        == "Not enough free memory (1000 MB available, 1907 MB needed)")
    #expect(MemoryPressureGuard.shortfall(pressure: .warn, availableBytes: .max, requiredBytes: required)
        == "System memory pressure is high (? MB available, 1907 MB needed)")
    let admission = MemoryPressureGuard.Admission(pressure: .warn, availableBytes: available, requiredBytes: required)
    #expect(!admission.admitted)
    #expect(admission.shortfall.hasPrefix("System memory pressure is high"))
}
