import Foundation

public struct SummaryGeneration: Sendable {
    public let text: String
    public let truncated: Bool
    public let tokens: Int
    public let maxTokens: Int
    public let engineStop: String

    public init(text: String, truncated: Bool, tokens: Int = 0, maxTokens: Int = 0, engineStop: String = "") {
        self.text = text
        self.truncated = truncated
        self.tokens = tokens
        self.maxTokens = maxTokens
        self.engineStop = engineStop
    }
}

public protocol SummaryEngine: Sendable {
    func summarize(transcript: String, systemPrompt: String, userPrompt: String) async throws -> String
    func summarize(transcript: String, systemPrompt: String, userPrompt: String, maxTokens: Int) async throws -> String
    func summarize(transcript: String, systemPrompt: String, userPrompt: String,
                   maxTokens: Int, temperature: Float, repetitionPenalty: Float) async throws -> String
    func generate(transcript: String, systemPrompt: String, userPrompt: String,
                  maxTokens: Int, temperature: Float, repetitionPenalty: Float) async throws -> SummaryGeneration
    func availableModels() async -> [String]
    func isAvailable() async -> Bool
}

extension SummaryEngine {
    public func summarize(transcript: String, systemPrompt: String, userPrompt: String, maxTokens _: Int) async throws -> String {
        try await summarize(transcript: transcript, systemPrompt: systemPrompt, userPrompt: userPrompt)
    }

    public func summarize(transcript: String, systemPrompt: String, userPrompt: String,
                          maxTokens: Int, temperature _: Float, repetitionPenalty _: Float) async throws -> String {
        try await summarize(transcript: transcript, systemPrompt: systemPrompt, userPrompt: userPrompt, maxTokens: maxTokens)
    }
}

public enum SummarizerError: Error, CustomStringConvertible {
    case emptyTranscript
    case emptySummary
    case engineUnavailable(String)
    case pipelineAborted(reason: String)

    public var description: String {
        switch self {
        case .emptyTranscript:
            return "Transcript is empty, nothing to summarize"
        case .emptySummary:
            return "Summary is empty, nothing to title"
        case .engineUnavailable(let reason):
            return "Summary engine unavailable: \(reason)"
        case .pipelineAborted(let reason):
            return "Summarization pipeline aborted: \(reason)"
        }
    }
}

public final class Summarizer: @unchecked Sendable {
    private let engine: SummaryEngine
    private let promptLock = NSLock()
    private var _promptTemplate: SummaryPrompt
    private var _customPrompt: String?
    private var _summaryLanguage: String?
    private var _summaryModel: String
    private var _saveSummaryDebug: Bool
    private var _hostName: String?
    private var _speakerNames: [String: String]?
    private var _memoryRetryLevel: Int = 0

    public var onSummaryComplete: ((String, Result<String, Error>) -> Void)?

    public var onTitleComplete: ((String, Result<String, Error>) -> Void)?

    /// Called when summarization progress changes (stage transitions). Thread-safe, called from background.
    public var onProgress: ((PipelineProgress) -> Void)?

    private let inflightGroup = DispatchGroup()

    private var inflightTask: Task<Void, Never>?
    private let inflightTaskLock = NSLock()

    private func log(_ message: String) { Log.info(message, tag: "Summarizer") }

    public init(
        engine: SummaryEngine,
        promptTemplate: SummaryPrompt = .meetingSummary,
        customPrompt: String? = nil,
        summaryLanguage: String? = nil,
        summaryModel: String = Config.defaultSummaryModel,
        saveSummaryDebug: Bool = false
    ) {
        self.engine = engine
        self._promptTemplate = promptTemplate
        self._customPrompt = customPrompt
        self._summaryLanguage = summaryLanguage
        self._summaryModel = summaryModel
        self._saveSummaryDebug = saveSummaryDebug
    }

    /// Update prompt template at runtime. Thread-safe.
    public func setPromptTemplate(_ template: SummaryPrompt) {
        promptLock.lock()
        defer { promptLock.unlock() }
        self._promptTemplate = template
    }

    /// Update custom prompt text at runtime. Thread-safe.
    public func setCustomPrompt(_ prompt: String?) {
        promptLock.lock()
        defer { promptLock.unlock() }
        self._customPrompt = prompt
    }

    /// Update summary language at runtime. Thread-safe.
    public func setSummaryLanguage(_ language: String?) {
        promptLock.lock()
        defer { promptLock.unlock() }
        self._summaryLanguage = language
    }

    /// Update summary model ID at runtime. Thread-safe.
    public func setSummaryModel(_ model: String) {
        promptLock.lock()
        defer { promptLock.unlock() }
        self._summaryModel = model
    }

    /// Update save-summary-debug flag at runtime. Thread-safe.
    public func setSaveSummaryDebug(_ enabled: Bool) {
        promptLock.lock()
        defer { promptLock.unlock() }
        self._saveSummaryDebug = enabled
    }

    /// Update host display name at runtime. Thread-safe.
    public func setHostName(_ name: String?) {
        promptLock.lock()
        defer { promptLock.unlock() }
        self._hostName = name
    }

    public var speakerNames: [String: String]? {
        get { promptLock.withLock { _speakerNames } }
        set { promptLock.withLock { _speakerNames = newValue } }
    }

    public var memoryRetryLevel: Int {
        get { promptLock.withLock { _memoryRetryLevel } }
        set { promptLock.withLock { _memoryRetryLevel = newValue } }
    }

    public func availableModels() async -> [String] {
        await engine.availableModels()
    }

    public func isAvailable() async -> Bool {
        await engine.isAvailable()
    }

    public func summarizeAsync(_ result: TranscriptionResult, for mergedPath: String) {
        let group = inflightGroup
        group.enter()
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            defer { group.leave() }
            guard let self else { return }
            do {
                let summary = try await self.summarize(result, for: mergedPath)
                if Task.isCancelled {
                    self.onSummaryComplete?(mergedPath, .failure(CancellationError()))
                } else {
                    self.onSummaryComplete?(mergedPath, .success(summary))
                }
            } catch {
                if Task.isCancelled {
                    self.onSummaryComplete?(mergedPath, .failure(CancellationError()))
                } else {
                    self.log("Summarization failed for \(mergedPath): \(error)")
                    self.onSummaryComplete?(mergedPath, .failure(error))
                }
            }
        }
        inflightTaskLock.lock()
        inflightTask = task
        inflightTaskLock.unlock()
    }

    public func generateTitleAsync(_ summaryText: String, for mergedPath: String) {
        let group = inflightGroup
        group.enter()
        let metaPath = PathUtils.metaPath(for: mergedPath)
        let language = RecordingMetadataStore.load(from: metaPath)?.summaryLanguage
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            defer { group.leave() }
            guard let self else { return }
            do {
                let title = try await self.generateTitle(summaryText, language: language)
                guard !Task.isCancelled else { return }
                RecordingMetadataStore.savePipelineTitle(title, to: metaPath)
                self.onTitleComplete?(mergedPath, .success(title))
            } catch {
                guard !Task.isCancelled else { return }
                self.log("Title generation failed for \(mergedPath): \(error)")
                self.onTitleComplete?(mergedPath, .failure(error))
            }
        }
        inflightTaskLock.lock()
        inflightTask = task
        inflightTaskLock.unlock()
    }

    public func generateTitle(_ summaryText: String, language summaryLanguage: String? = nil) async throws -> String {
        let source = String(summaryText.prefix(2000)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { throw SummarizerError.emptySummary }

        let language = Self.languageName(for: summaryLanguage ?? SummaryPipeline.detectLanguage(source))
        let systemPrompt = "You write short factual titles for recordings. You answer with the title and nothing else."
        let userPrompt = """
            Below is a summary of a recorded conversation. Write a title for that recording \
            in \(language), 3 to 7 words, naming what was actually discussed. Never use a \
            person's name. Output only the title, on one line, with no quotes and no explanation.

            \(source)
            """
        let raw = try await engine.summarize(
            transcript: source,
            systemPrompt: systemPrompt,
            userPrompt: userPrompt,
            maxTokens: 48,
            temperature: 0.4,
            repetitionPenalty: 1.15
        )
        return Self.cleanTitle(raw, fallbackSource: source)
    }

    static let titleCharacterLimit = 60

    static func cleanTitle(_ raw: String, fallbackSource: String) -> String {
        var result = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.hasPrefix("# ") { result = String(result.dropFirst(2)) }
        if result.lowercased().hasPrefix("title:") {
            result = String(result.dropFirst(6))
        }
        result = result
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'«»“”"))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let words = result.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty, words.count <= 12, result.count <= titleCharacterLimit else {
            return fallbackTitle(from: fallbackSource)
        }
        return result
    }

    static func fallbackTitle(from summary: String) -> String {
        let terminators: Set<Character> = [".", "!", "?", "…", "\n", "。", "！", "？"]
        let firstSentence = summary.split(whereSeparator: { terminators.contains($0) }).first.map(String.init) ?? summary
        let opening = firstSentence
            .split(whereSeparator: \.isWhitespace)
            .prefix(7)
            .joined(separator: " ")
        return capToTitleLength(opening)
    }

    static func capToTitleLength(_ text: String) -> String {
        guard text.count > titleCharacterLimit else { return text }
        let cut = text.prefix(titleCharacterLimit)
        if let lastSpace = cut.lastIndex(where: \.isWhitespace) {
            let head = cut[..<lastSpace].trimmingCharacters(in: .whitespacesAndNewlines)
            if !head.isEmpty { return head }
        }
        return String(cut).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func cancel() {
        inflightTaskLock.lock()
        let task = inflightTask
        inflightTask = nil
        inflightTaskLock.unlock()
        task?.cancel()
        log("Cancelled in-flight summarization")
    }

    @discardableResult
    public func waitForCompletion(timeout: TimeInterval = 600) -> Bool {
        let result = inflightGroup.wait(timeout: .now() + timeout)
        return result == .success
    }

    public func summarize(_ result: TranscriptionResult, for mergedPath: String) async throws -> String {
        let hostName = readHostName()
        let transcript = Self.formatTranscript(result, hostName: hostName, speakerNames: speakerNames)
        guard !transcript.isEmpty else {
            throw SummarizerError.emptyTranscript
        }

        log("Starting summarization: \(mergedPath)")

        let debugLogger = PipelineDebugLogger()
        let transcriptWords = transcript.split(separator: " ").count
        debugLogger.setHeader(
            model: readSummaryModel(),
            transcriptWords: transcriptWords
        )

        let template = readPromptTemplate()
        let customAddition = (template == .custom) ? readCustomPrompt() : nil
        log("Using narrative summary pipeline\(customAddition != nil ? " (+ custom instructions)" : "")")
        let pipeline = SummaryPipeline(
            engine: engine,
            targetLanguage: readSummaryLanguage(),
            hostName: hostName,
            speakerNames: speakerNames,
            customAddition: customAddition,
            debugLogger: debugLogger,
            retryLevel: memoryRetryLevel
        )
        let finalSummary = try await pipeline.summarize(result: result, onProgress: onProgress)
        try Task.checkCancellation()

        if readSaveSummaryDebug(), debugLogger.hasContent {
            let debugPath = PathUtils.summaryDebugPath(for: mergedPath)
            do {
                try debugLogger.write(to: debugPath)
                log("Wrote debug log: \(debugPath)")
            } catch {
                log("Failed to write debug log: \(error)")
            }
        }

        let summaryPath = Self.summaryPath(for: mergedPath)
        try RecordingFiles.write(to: summaryPath) { try finalSummary.write(toFile: summaryPath, atomically: true, encoding: .utf8) }
        log("Wrote summary: \(summaryPath)")

        if let language = pipeline.resolvedLanguage {
            RecordingMetadataStore.saveSummaryLanguage(language, to: PathUtils.metaPath(for: mergedPath))
        }

        return finalSummary
    }

    // MARK: - Path Derivation

    public static func summaryPath(for mergedPath: String) -> String {
        PathUtils.summaryPath(for: mergedPath)
    }

    // MARK: - Transcript Formatting

    public static func formatTranscript(
        _ result: TranscriptionResult,
        hostName: String? = nil,
        speakerNames: [String: String]? = nil,
        withSpeakers: Bool = true
    ) -> String {
        guard withSpeakers else {
            return result.segments.map(\.text).joined(separator: "\n")
        }
        return result.segments.map { segment in
            let label = humanReadableLabel(segment.speaker, hostName: hostName)
            let displayName = speakerNames?[label] ?? label
            return "[\(displayName)] \(segment.text)"
        }.joined(separator: "\n")
    }

    public static func humanReadableLabel(_ speaker: String, hostName: String? = nil) -> String {
        switch speaker {
        case "You":     return hostName ?? "Host"
        case "Them":    return "Speaker 1"
        case "Unknown": return "Unknown Speaker"
        default:
            if speaker.hasPrefix("S"), let n = Int(speaker.dropFirst()) {
                return "Speaker \(n)"
            }
            return speaker
        }
    }

    // MARK: - Helpers

    /// Read the current summary language. Thread-safe.
    private func readSummaryLanguage() -> String? {
        promptLock.lock()
        defer { promptLock.unlock() }
        return _summaryLanguage
    }

    /// Read the current prompt template. Thread-safe.
    private func readPromptTemplate() -> SummaryPrompt {
        promptLock.lock()
        defer { promptLock.unlock() }
        return _promptTemplate
    }

    /// Read the user's custom prompt addition. Returns nil when empty/blank. Thread-safe.
    private func readCustomPrompt() -> String? {
        promptLock.lock()
        defer { promptLock.unlock() }
        guard let text = _customPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }

    /// Read the current summary model ID. Thread-safe.
    func readSummaryModel() -> String {
        promptLock.lock()
        defer { promptLock.unlock() }
        return _summaryModel
    }

    /// Read the current save-summary-debug flag. Thread-safe.
    private func readSaveSummaryDebug() -> Bool {
        promptLock.lock()
        defer { promptLock.unlock() }
        return _saveSummaryDebug
    }

    /// Read the current host name. Thread-safe.
    private func readHostName() -> String? {
        promptLock.lock()
        defer { promptLock.unlock() }
        return _hostName
    }

    static func languageName(for code: String) -> String {
        let locale = Locale(identifier: "en")
        if let name = locale.localizedString(forLanguageCode: code) {
            return name
        }
        return code
    }

    // MARK: - Deduplication

    static func deduplicateLines(_ text: String) -> String {
        let paragraphs = text.components(separatedBy: "\n\n")
        var dedupedParagraphs = [String]()
        for para in paragraphs {
            let trimmed = para.trimmingCharacters(in: .whitespaces)
            if let last = dedupedParagraphs.last {
                if last.trimmingCharacters(in: .whitespaces) == trimmed {
                    continue
                }
            }
            dedupedParagraphs.append(para)
        }
        let afterParagraphDedup = dedupedParagraphs.joined(separator: "\n\n")

        let lines = afterParagraphDedup.components(separatedBy: "\n")
        var dedupedLines = [String]()
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let last = dedupedLines.last {
                if last.trimmingCharacters(in: .whitespaces) == trimmed {
                    continue
                }
            }
            dedupedLines.append(line)
        }

        var result = dedupedLines
        for blockSize in 2...4 {
            var cleaned = [String]()
            var i = 0
            while i < result.count {
                if i + blockSize * 2 <= result.count {
                    let block1 = result[i..<(i + blockSize)].map { $0.trimmingCharacters(in: .whitespaces) }
                    let block2 = result[(i + blockSize)..<(i + blockSize * 2)].map { $0.trimmingCharacters(in: .whitespaces) }
                    if block1 == block2 {
                        cleaned.append(contentsOf: result[i..<(i + blockSize)])
                        i += blockSize * 2
                        continue
                    }
                }
                cleaned.append(result[i])
                i += 1
            }
            result = cleaned
        }

        return result.joined(separator: "\n")
    }
}
