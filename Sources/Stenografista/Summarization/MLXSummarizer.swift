import Darwin
import Foundation
import Hub
import MLX
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Tokenizers

public final class MLXSummarizer: SummaryEngine, @unchecked Sendable {
    public let modelID: String

    private var containerTask: Task<ModelContainer, Error>?
    private let taskLock = NSLock()

    public var onDownloadProgress: ((PipelineProgress) -> Void)?

    private func log(_ message: String) { Log.info(message, tag: "MLX") }

    public init(modelID: String = "mlx-community/Qwen3-4B-Instruct-2507-4bit") {
        self.modelID = modelID
    }

    // MARK: - SummaryEngine

    public func summarize(transcript: String, systemPrompt: String, userPrompt: String) async throws -> String {
        try await summarize(transcript: transcript, systemPrompt: systemPrompt, userPrompt: userPrompt, maxTokens: 8192)
    }

    public func summarize(transcript: String, systemPrompt: String, userPrompt: String, maxTokens: Int) async throws -> String {
        try await summarize(transcript: transcript, systemPrompt: systemPrompt,
                            userPrompt: userPrompt, maxTokens: maxTokens, temperature: 0.7, repetitionPenalty: 1.25)
    }

    public func summarize(transcript: String, systemPrompt: String, userPrompt: String,
                          maxTokens: Int, temperature: Float, repetitionPenalty: Float) async throws -> String {
        try await generate(transcript: transcript, systemPrompt: systemPrompt, userPrompt: userPrompt,
                           maxTokens: maxTokens, temperature: temperature, repetitionPenalty: repetitionPenalty).text
    }

    public func generate(transcript _: String, systemPrompt: String, userPrompt: String,
                         maxTokens: Int, temperature: Float, repetitionPenalty: Float) async throws -> SummaryGeneration {
        let container = try await loadContainer()
        let context: [String: any Sendable]? = Self.isQwenModel(modelID)
            ? ["enable_thinking": false] : nil
        let session = ChatSession(container, instructions: systemPrompt,
                                  additionalContext: context)
        var params = GenerateParameters(
            maxTokens: maxTokens,
            kvBits: 4,
            temperature: temperature,
            topP: 0.8,
            repetitionPenalty: repetitionPenalty,
            repetitionContextSize: 256
        )
        params.quantizedKVStart = 16384
        session.generateParameters = params

        var response = ""
        var reportedLength = false
        var generated = 0
        var engineStop = ""
        for try await item in session.streamDetails(to: userPrompt, images: [], videos: []) {
            if let chunk = item.chunk { response += chunk }
            if let info = item.info {
                if case .length = info.stopReason { reportedLength = true }
                generated = info.generationTokenCount
                engineStop = "\(info.stopReason)"
            }
        }
        return SummaryGeneration(
            text: Self.stripThinkingTokens(response),
            truncated: Self.hitTokenCap(reportedLength: reportedLength, generated: generated, maxTokens: maxTokens),
            tokens: generated, maxTokens: maxTokens, engineStop: engineStop
        )
    }

    static func hitTokenCap(reportedLength: Bool, generated: Int, maxTokens: Int) -> Bool {
        reportedLength || (maxTokens > 0 && generated >= maxTokens)
    }

    static func stripThinkingTokens(_ text: String) -> String {
        var result = text.replacingOccurrences(
            of: "<think>[\\s\\S]*?</think>",
            with: "",
            options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: "<think>[\\s\\S]*$",
            with: "",
            options: .regularExpression
        )
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)

        let reasoningPrefixes = [
            "Thinking Process", "Thinking:",
            "The user", "Wait!", "Wait,", "Wait...",
            "Let me think", "Let me ", "Let's ",
            "I need to", "I should", "I will",
            "Okay,", "Okay so", "Okay.",
            "1. **Analyze", "1.  **Analyze",
            "Step 1:", "First,"
        ]

        for prefix in reasoningPrefixes {
            guard trimmed.hasPrefix(prefix) else { continue }

            let lines = trimmed.components(separatedBy: "\n")
            var contentLines = [String]()
            var inReasoningBlock = true

            for line in lines {
                let stripped = line.trimmingCharacters(in: .whitespaces)
                if isReasoningLine(stripped) {
                    if !contentLines.isEmpty, !inReasoningBlock {
                        break
                    }
                    inReasoningBlock = true
                } else if !stripped.isEmpty {
                    inReasoningBlock = false
                    contentLines.append(line)
                } else if !contentLines.isEmpty {
                    contentLines.append(line)
                }
            }

            while contentLines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                contentLines.removeLast()
            }

            if !contentLines.isEmpty {
                return contentLines.joined(separator: "\n")
            }
            break
        }

        return trimmed.isEmpty ? text.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
    }

    private static func isReasoningLine(_ line: String) -> Bool {
        if line.isEmpty { return false }
        let reasoningMarkers = [
            "Thinking Process", "Thinking:",
            "Wait...", "Wait,", "Wait!", "Wait ",
            "Okay,", "Okay.", "Okay so",
            "Actually,", "Actually ",
            "Let me ", "Let's ",
            "I need to", "I should", "I will",
            "Hmm", "Ah,",
            "Looking at", "Checking ",
            "The user", "The system", "The prompt",
            "**Analyze", "**Draft", "**Refine", "**Final",
            "Does it", "Is it", "Should I",
            "Step ", "First,"
        ]
        if line.range(of: "^\\d+\\.\\s+\\*\\*", options: .regularExpression) != nil { return true }
        if line.hasPrefix("* ") || line.hasPrefix("- ") {
            let metaKeywords = ["Wait", "Actually", "check", "should", "need", "implies", "means"]
            if metaKeywords.contains(where: { line.contains($0) }) { return true }
        }
        return reasoningMarkers.contains(where: { line.hasPrefix($0) })
    }

    static func isQwenModel(_ modelID: String) -> Bool {
        let lower = modelID.lowercased()
        return lower.contains("qwen3")
    }

    // swiftlint:disable:next async_without_await - required by SummaryEngine protocol
    public func availableModels() async -> [String] {
        return [modelID]
    }

    // swiftlint:disable:next async_without_await - required by SummaryEngine protocol
    public func isAvailable() async -> Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    // MARK: - Memory Management

    static func availableMemory() -> UInt64 {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return UInt64.max }
        let pageSize = UInt64(vm_kernel_page_size)
        let total = ProcessInfo.processInfo.physicalMemory
        let active = UInt64(stats.active_count) * pageSize
        let wired = UInt64(stats.wire_count) * pageSize
        let reserve: UInt64 = 1024 * 1024 * 1024
        let committed = active + wired + reserve
        return total > committed ? total - committed : 0
    }

    public static func clearMemoryCache() {
        Memory.clearCache()
        Log.info("Cleared MLX buffer cache", tag: "MLX")
    }

    public func unload() {
        taskLock.withLock {
            containerTask = nil
        }
        Memory.clearCache()
        log("Model unloaded and buffer cache cleared")
    }

    // MARK: - Model Loading

    static func minMemoryRequired(for modelID: String) -> UInt64 {
        MemoryPressureGuard.summarizationMinimumBytes(forModel: modelID)
    }

    private static func modelSizeLabel(for modelID: String) -> String {
        if let b = MemoryPressureGuard.paramBillions(in: modelID) {
            return b == b.rounded() ? "\(Int(b))B" : "\(b)B"
        }
        return "LLM"
    }

    private func loadContainer() async throws -> ModelContainer {
        let task: Task<ModelContainer, Error> = taskLock.withLock {
            if let existing = containerTask { return existing }
            let id = modelID
            let progressCallback = onDownloadProgress
            let t = Task<ModelContainer, Error> {
                try await Self.loadModelContainer(id: id, progressCallback: progressCallback)
            }
            containerTask = t
            return t
        }
        do {
            return try await task.value
        } catch {
            taskLock.withLock { containerTask = nil }
            throw MLXSummarizerError.wrap(error, modelID: modelID)
        }
    }

    private static func loadModelContainer(
        id: String,
        progressCallback: ((PipelineProgress) -> Void)?
    ) async throws -> ModelContainer {
        Memory.clearCache()
        Log.info("Cleared MLX buffer cache before model load", tag: "MLX")

        MLXMemoryLimits.apply()

        let required = minMemoryRequired(for: id)
        let available = availableMemory()
        let availableMB = available / 1024 / 1024
        let requiredMB = required / 1024 / 1024
        let sizeLabel = modelSizeLabel(for: id)
        Log.info("Available memory: \(availableMB) MB, required for \(sizeLabel): \(requiredMB) MB", tag: "MLX")
        if available < required {
            Log.info("Insufficient memory for \(sizeLabel) model — skipping summarization", tag: "MLX")
            throw MLXSummarizerError.modelLoadFailed(
                modelID: id,
                detail: "Not enough memory for \(sizeLabel) model: "
                    + "\(availableMB) MB available, \(requiredMB) MB required. "
                    + "Try a smaller model or close other apps."
            )
        }

        Log.info("Loading model: \(id)", tag: "MLX")

        guard let pinned = HubModelPins.summaryModels[id] else {
            throw MLXSummarizerError.modelLoadFailed(
                modelID: id, detail: "No pinned revision for \(id); add it to HubModelPins.summaryModels"
            )
        }
        let tokenizerLoader = #huggingFaceTokenizerLoader()
        let tracker = ProgressTracker()
        let directory = try await ModelLoadCoordinator.run("summary:\(id)") { heartbeat in
            try await HubModelStore.directory(for: pinned, downloadBase: Self.modelCacheBase) { progress in
                heartbeat()
                let pct = (Int(progress.fractionCompleted * 100) / 10) * 10
                if pct != tracker.lastPct {
                    tracker.lastPct = pct
                    Log.info("Fetching \(id): \(pct)%", tag: "MLX")
                    progressCallback?(pct < 100 ? .downloadingModel(percent: pct) : .loadingModelWeights)
                }
            }
        }
        progressCallback?(.loadingModelWeights)
        let container = try await MLXLMCommon.loadModelContainer(from: directory, using: tokenizerLoader)

        let snapshot = Memory.snapshot()
        let activeMB = snapshot.activeMemory / 1024 / 1024
        let cacheMB = snapshot.cacheMemory / 1024 / 1024
        let peakMB = snapshot.peakMemory / 1024 / 1024
        Log.info(
            "Memory after model load: active=\(activeMB)MB"
                + " cache=\(cacheMB)MB peak=\(peakMB)MB",
            tag: "MLX"
        )

        Log.info("Model loaded: \(id)", tag: "MLX")
        return container
    }

    static let modelCacheBase: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        ?? FileManager.default.temporaryDirectory

    static func cleanUpOrphanedModelCaches(modelIDs: [String]) {
        let oldHubRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/huggingface/hub")
        for id in modelIDs {
            let dirName = "models--" + id.replacingOccurrences(of: "/", with: "--")
            let stale = oldHubRoot.appendingPathComponent(dirName)
            guard FileManager.default.fileExists(atPath: stale.path) else { continue }
            do {
                try FileManager.default.removeItem(at: stale)
                Log.info("Removed orphaned summary-model cache: \(dirName)", tag: "MLX")
            } catch {
                Log.info("Could not remove orphaned cache \(dirName): \(error)", tag: "MLX")
            }
        }
    }
}

public enum MLXSummarizerError: Error, CustomStringConvertible {
    case modelDownloadFailed(modelID: String, detail: String)
    case modelLoadFailed(modelID: String, detail: String)

    static func wrap(_ error: Error, modelID: String) -> Self {
        let msg = "\(error)"
        if msg.contains("fileNotFound") || msg.contains("404") || msg.contains("download") {
            return .modelDownloadFailed(
                modelID: modelID,
                detail: "Check internet connection. If problem persists, clear cache: rm -rf ~/Library/Caches/models"
            )
        }
        return .modelLoadFailed(modelID: modelID, detail: msg)
    }

    public var description: String {
        switch self {
        case .modelDownloadFailed(let modelID, let detail):
            return "Failed to download model \(modelID). \(detail)"
        case .modelLoadFailed(let modelID, let detail):
            return "Failed to load model \(modelID): \(detail)"
        }
    }
}

final class ProgressTracker: @unchecked Sendable {
    var lastPct = -1
    var sentLoadingWeights = false
}
