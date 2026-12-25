import Foundation
import NaturalLanguage

public final class SummaryPipeline: @unchecked Sendable {
    private let engine: SummaryEngine
    private let debugLogger: PipelineDebugLogger?
    private let targetLanguage: String?
    private let hostName: String?
    private let speakerNames: [String: String]?
    private let customAddition: String?

    private let retryLevel: Int

    public private(set) var resolvedLanguage: String?

    private var singlePassWordLimit: Int {
        switch retryLevel {
        case 0: return 4500
        case 1: return 3000
        default: return 1800
        }
    }

    private var chunkWordSize: Int {
        switch retryLevel {
        case 0: return 3500
        case 1: return 2500
        default: return 1500
        }
    }

    private let narrateTemperature: Float = 0.4
    private let fuseTemperature: Float = 0.45
    private let narrateRepetitionPenalty: Float = 1.15

    private func log(_ message: String) { Log.info(message, tag: "Pipeline") }

    static func resolveLanguage(_ override: String?, transcript: String) -> String {
        if let code = override, !code.isEmpty, code.lowercased() != "auto" {
            return code
        }
        return detectLanguage(transcript)
    }

    private static let cyrillicScriptLanguages: [NLLanguage] =
        [.russian, .ukrainian, .bulgarian, .kazakh, .mongolian]

    static func detectLanguage(_ text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let dominant = recognizer.dominantLanguage ?? .english

        let cyrillic = text.unicodeScalars.lazy.filter { (0x0400...0x04FF).contains($0.value) }.count
        let letters = text.unicodeScalars.lazy.filter { CharacterSet.letters.contains($0) }.count
        let substantiallyCyrillic = letters > 0 && Double(cyrillic) / Double(letters) >= 0.15

        guard substantiallyCyrillic, !cyrillicScriptLanguages.contains(dominant) else {
            return dominant.rawValue
        }
        let constrained = NLLanguageRecognizer()
        constrained.languageConstraints = cyrillicScriptLanguages
        constrained.processString(text)
        return (constrained.dominantLanguage ?? .russian).rawValue
    }

    public init(
        engine: SummaryEngine,
        targetLanguage: String? = nil,
        hostName: String? = nil,
        speakerNames: [String: String]? = nil,
        customAddition: String? = nil,
        debugLogger: PipelineDebugLogger? = nil,
        retryLevel: Int = 0
    ) {
        self.engine = engine
        self.targetLanguage = targetLanguage
        self.hostName = hostName
        self.speakerNames = speakerNames
        self.customAddition = customAddition
        self.debugLogger = debugLogger
        self.retryLevel = retryLevel
    }

    public func summarize(
        result: TranscriptionResult,
        onProgress: ((PipelineProgress) -> Void)?
    ) async throws -> String {
        let transcript = Summarizer.formatTranscript(result, withSpeakers: false)
        guard !transcript.isEmpty else {
            throw SummarizerError.emptyTranscript
        }

        let wordCount = Self.wordCount(transcript)
        let lengthPolicy = SummaryLengthPolicy.forTranscript(wordCount: wordCount)

        if lengthPolicy.skipSummary {
            log("Transcript too short (\(wordCount) words), skipping summary")
            return ""
        }

        let language = Self.resolveLanguage(targetLanguage, transcript: transcript)
        resolvedLanguage = language
        let languageClause = NarrativePrompts.languageClause(targetLanguage: language)

        onProgress?(.summarizing)
        var summary: String
        if wordCount > singlePassWordLimit {
            log("Long transcript (\(wordCount) words), using map-reduce")
            summary = try await mapReduce(
                segments: result.segments,
                languageClause: languageClause,
                onProgress: onProgress
            )
        } else {
            summary = try await singlePass(
                transcript: transcript,
                languageClause: languageClause,
                maxTokens: lengthPolicy.maxTokens
            )
        }

        summary = Self.deduplicateIfNeeded(summary)

        if wordCount <= singlePassWordLimit, Self.isRegurgitation(summary, of: transcript) {
            log("Single-pass echoed the transcript — falling back to map-reduce")
            summary = Self.deduplicateIfNeeded(try await mapReduce(
                segments: result.segments, languageClause: languageClause, onProgress: onProgress))
        }

        if let issue = Self.validateOutput(summary) {
            log("Summarize validation failed: \(issue), retrying")
            if wordCount > singlePassWordLimit {
                summary = try await mapReduce(segments: result.segments, languageClause: languageClause, onProgress: onProgress)
            } else {
                summary = try await singlePass(transcript: transcript, languageClause: languageClause, maxTokens: lengthPolicy.maxTokens)
            }
            summary = Self.deduplicateIfNeeded(summary)
            if let issue = Self.validateOutput(summary) {
                log("Summarize retry also failed: \(issue), aborting")
                throw SummarizerError.pipelineAborted(reason: issue)
            }
        }

        if Self.isRegurgitation(summary, of: transcript) {
            log("Output still echoes the transcript after fallback, aborting")
            throw SummarizerError.pipelineAborted(reason: "output echoes the transcript (regurgitation)")
        }

        summary = NameScrubber.scrub(summary, language: language)
        return summary
    }

    // MARK: - Single pass

    private func singlePass(transcript: String, languageClause: String, maxTokens: Int) async throws -> String {
        let system = NarrativePrompts.system
        let user = NarrativePrompts.narrate(transcript: transcript, languageClause: languageClause, customAddition: customAddition)
        let start = CFAbsoluteTimeGetCurrent()
        let generation = try await engine.generate(
            transcript: transcript,
            systemPrompt: system,
            userPrompt: user,
            maxTokens: maxTokens,
            temperature: narrateTemperature,
            repetitionPenalty: narrateRepetitionPenalty
        )
        let duration = CFAbsoluteTimeGetCurrent() - start
        let (result, note) = finish(generation, phase: "narrate")
        debugLogger?.logPhase(name: "Narrate\(note)", systemPrompt: system, userPrompt: user, output: result, duration: duration)
        return result
    }

    // MARK: - Truncation

    private func finish(_ generation: SummaryGeneration, phase: String) -> (text: String, note: String) {
        let engine = generation.engineStop.isEmpty ? "" : " engine=\(generation.engineStop)"
        let budget = "tokens=\(generation.tokens)/\(generation.maxTokens)\(engine)"
        guard generation.truncated else {
            log("phase=\(phase) stop=stop \(budget)")
            return (generation.text, "")
        }
        let trimmed = Self.trimTruncatedTail(generation.text)
        let removed = Self.wordCount(generation.text) - Self.wordCount(trimmed)
        log("phase=\(phase) stop=length \(budget) trimmed=\(removed) words")
        return (trimmed, " (stop=length, trimmed \(removed) words)")
    }

    static func trimTruncatedTail(_ text: String) -> String {
        let terminators: Set<Character> = [".", "!", "?", "…", "。", "！", "？"]
        let closers: Set<Character> = ["»", "\"", "”", "'", "’", ")", "]", "」", "』", "）"]
        let chars = Array(text)

        var cut: Int?
        var i = 0
        while i < chars.count {
            guard terminators.contains(chars[i]) else {
                i += 1
                continue
            }
            if chars[i] == ".", i + 1 < chars.count, chars[i + 1].isNumber {
                i += 1
                continue
            }
            var end = i + 1
            while end < chars.count, terminators.contains(chars[end]) || closers.contains(chars[end]) {
                end += 1
            }
            cut = end
            i = end
        }

        guard let cut, !String(chars[cut...]).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return text
        }

        let kept = String(chars[..<cut])
        let total = wordCount(text)
        let removed = total - wordCount(kept)
        guard total > 0, removed * 100 < total * 15 else { return text }
        return kept
    }

    private static func wordCount(_ text: String) -> Int {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex).count
    }

    // MARK: - Map-reduce

    private func mapReduce(
        segments: [TranscriptSegment],
        languageClause: String,
        onProgress: ((PipelineProgress) -> Void)?
    ) async throws -> String {
        let chunks = chunkSegments(segments)
        log("Map-reduce over \(chunks.count) chunks")

        var partials = [String]()
        for (i, chunk) in chunks.enumerated() {
            onProgress?(.summarizingChunk(chunk: i + 1, of: chunks.count))
            let chunkTranscript = chunk.map(\.text).joined(separator: "\n")

            let system = NarrativePrompts.system
            let user = NarrativePrompts.chunk(
                partIndex: i + 1, partCount: chunks.count,
                transcript: chunkTranscript, languageClause: languageClause, customAddition: customAddition
            )
            let start = CFAbsoluteTimeGetCurrent()
            let generation = try await engine.generate(
                transcript: chunkTranscript, systemPrompt: system, userPrompt: user,
                maxTokens: 700, temperature: narrateTemperature, repetitionPenalty: narrateRepetitionPenalty
            )
            let duration = CFAbsoluteTimeGetCurrent() - start
            let (partial, note) = finish(generation, phase: "map \(i + 1)/\(chunks.count)")
            debugLogger?.logPhase(
                name: "Map chunk \(i + 1)/\(chunks.count)\(note)",
                systemPrompt: system, userPrompt: user, output: partial, duration: duration
            )
            partials.append(partial)
        }

        if partials.count == 1 { return partials[0] }

        let system = NarrativePrompts.system
        let user = NarrativePrompts.fuse(partials: partials, languageClause: languageClause, customAddition: customAddition)
        let start = CFAbsoluteTimeGetCurrent()
        let generation = try await engine.generate(
            transcript: "", systemPrompt: system, userPrompt: user,
            maxTokens: 1280, temperature: fuseTemperature, repetitionPenalty: narrateRepetitionPenalty
        )
        let duration = CFAbsoluteTimeGetCurrent() - start
        let (fused, note) = finish(generation, phase: "fuse")
        debugLogger?.logPhase(name: "Fuse\(note)", systemPrompt: system, userPrompt: user, output: fused, duration: duration)
        return fused
    }

    // MARK: - Chunking

    private func chunkSegments(_ segments: [TranscriptSegment]) -> [[TranscriptSegment]] {
        guard !segments.isEmpty else { return [] }

        var chunks = [[TranscriptSegment]]()
        var current = [TranscriptSegment]()
        var currentWords = 0

        for segment in segments {
            let segmentWords = Self.wordCount(segment.text)
            if currentWords + segmentWords > chunkWordSize, !current.isEmpty {
                chunks.append(current)
                current = []
                currentWords = 0
            }
            current.append(segment)
            currentWords += segmentWords
        }

        if !current.isEmpty {
            chunks.append(current)
        }

        return chunks
    }

    // MARK: - Validation

    public static func validateOutput(_ output: String) -> String? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmed.count < 20, wordCount(trimmed) < 5 {
            return "output too short (\(trimmed.count) chars)"
        }

        let stripped = trimmed
            .replacingOccurrences(of: "^[\\s*•\\-]+", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)

        let instructionPatterns = [
            "Task:", "Your job is to", "Your task is to",
            "You are a", "You check", "You write",
            "Output only the", "Write in the same language",
            "Input:", "Input Format:", "Input Text:",
            "Content:", "Content Requirements:",
            "Constraints:", "Constraint:",
            "Goal:", "Format:"
        ]
        let lower = stripped.lowercased()
        for pattern in instructionPatterns where lower.hasPrefix(pattern.lowercased()) {
            return "instruction leak detected: starts with '\(pattern)'"
        }

        let metaKeywords = ["task:", "input:", "output:", "constraints:", "format:", "goal:"]
        let bulletLines = trimmed.split(separator: "\n").filter {
            let s = $0.trimmingCharacters(in: .whitespaces)
            return s.hasPrefix("* ") || s.hasPrefix("- ")
        }
        if bulletLines.count >= 2 {
            let metaCount = bulletLines.filter { line in
                let lineLower = line.lowercased()
                return metaKeywords.contains(where: { lineLower.contains($0) })
            }.count
            if metaCount == bulletLines.count {
                return "all bullets are meta-commentary"
            }
        }

        let lines = trimmed.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.count >= 5 {
            let uniqueLines = Set(lines)
            let duplicateRatio = 1.0 - Double(uniqueLines.count) / Double(lines.count)
            if duplicateRatio > 0.3 {
                return "high repetition (\(Int(duplicateRatio * 100))% duplicate lines)"
            }
        }

        return nil
    }

    static func deduplicateIfNeeded(_ text: String) -> String {
        Summarizer.deduplicateLines(text)
    }

    // MARK: - Regurgitation detection

    static func echoRatio(_ summary: String, of source: String) -> Double {
        let out = wordBigrams(summary)
        guard !out.isEmpty else { return 0 }
        return Double(out.intersection(wordBigrams(source)).count) / Double(out.count)
    }

    static func isRegurgitation(_ summary: String, of source: String) -> Bool {
        let words = summary.split { $0 == " " || $0 == "\n" }.count
        return words >= 50 && echoRatio(summary, of: source) > 0.5
    }

    private static func wordBigrams(_ text: String) -> Set<String> {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard words.count > 1 else { return [] }
        return Set(zip(words, words.dropFirst()).map { "\($0.0) \($0.1)" })
    }
}
