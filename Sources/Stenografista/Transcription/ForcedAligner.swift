import AudioCommon
import Foundation
import os
import Qwen3ASR

public final class ForcedAligner: @unchecked Sendable {
    private static let logger = Logger(subsystem: "dev.pantafive.stenografista", category: "ForcedAligner")

    public static let maxChunkDuration: Double = 300.0

    public static let alignerSampleRate: Int = 24000

    static let downloadBase = URL.cachesDirectory.appending(path: "qwen3-speech", directoryHint: .isDirectory)

    private var aligner: Qwen3ForcedAligner?
    private let lock = NSLock()

    private let language: String?

    public init(language: String? = nil) {
        self.language = language
    }

    // MARK: - Model Lifecycle

    public func loadModels() async throws {
        MLXMemoryLimits.apply()
        let pinned = HubModelPins.forcedAligner
        Self.logger.info("Loading forced aligner model: \(pinned.repoId)")
        let directory = try await ModelLoadCoordinator.run("forced-aligner") { heartbeat in
            try await HubModelStore.directory(for: pinned, downloadBase: Self.downloadBase) { progress in
                heartbeat()
                Self.logger.info("Aligner download: \(Int(progress.fractionCompleted * 100))%")
            }
        }
        let model = try Self.loadAligner(from: directory)
        lock.withLock { aligner = model }
        Self.logger.info("Forced aligner model loaded")
    }

    static func loadAligner(from directory: URL) throws -> Qwen3ForcedAligner {
        let variant = ForcedAlignerVariant.mlx4bit
        let model = Qwen3ForcedAligner(
            audioConfig: .forcedAligner,
            textConfig: variant.textConfig,
            useFloatTextDecoder: variant.usesFloatTextDecoder
        )
        let tokenizer = Qwen3Tokenizer()
        try tokenizer.load(from: directory.appendingPathComponent("vocab.json"))
        model.tokenizer = tokenizer
        try WeightLoader.loadForcedAlignerWeights(into: model, from: directory)
        return model
    }

    public func unloadModels() {
        lock.withLock { aligner = nil }
        Self.logger.info("Forced aligner model unloaded")
    }

    public var isLoaded: Bool {
        lock.withLock { aligner != nil }
    }

    // MARK: - Alignment

    public func align(
        words: [TranscriptionWord],
        audioSamples: [Float],
        sttSampleRate: Int,
        detectedLanguage: String? = nil
    ) throws -> [TranscriptionWord] {
        guard !words.isEmpty else { return words }

        let model: Qwen3ForcedAligner = try lock.withLock {
            guard let m = aligner else { throw ForcedAlignerError.modelsNotLoaded }
            return m
        }

        let samples: [Float]
        if sttSampleRate != Self.alignerSampleRate {
            samples = Self.resample(audioSamples, from: sttSampleRate, to: Self.alignerSampleRate)
        } else {
            samples = audioSamples
        }

        let audioDuration = Double(samples.count) / Double(Self.alignerSampleRate)
        let langHint = Self.languageHint(configured: language, detected: detectedLanguage)
        Log.info(
            "Language hint=\(langHint) (configured=\(language ?? "auto"), detected=\(detectedLanguage ?? "none"))",
            tag: "ForcedAligner"
        )

        if audioDuration <= Self.maxChunkDuration {
            return alignChunk(words: words, audioSamples: samples, model: model, language: langHint)
        }

        Self.logger.info("Audio \(String(format: "%.1f", audioDuration))s exceeds chunk limit, splitting into chunks")
        return alignChunked(words: words, audioSamples: samples, model: model, language: langHint)
    }

    // MARK: - Chunked Alignment

    private func alignChunked(
        words: [TranscriptionWord],
        audioSamples: [Float],
        model: Qwen3ForcedAligner,
        language: String
    ) -> [TranscriptionWord] {
        let chunks = splitIntoChunks(words: words, maxDuration: Self.maxChunkDuration)
        var result: [TranscriptionWord] = []

        for (chunkIdx, chunk) in chunks.enumerated() {
            guard let first = chunk.first, let last = chunk.last else { continue }

            let padding = 1.0
            let startTime = max(0, first.startTime - padding)
            let endTime = min(Double(audioSamples.count) / Double(Self.alignerSampleRate), last.endTime + padding)

            let startSample = Int(startTime * Double(Self.alignerSampleRate))
            let endSample = min(Int(endTime * Double(Self.alignerSampleRate)), audioSamples.count)

            guard startSample < endSample else {
                result.append(contentsOf: chunk)
                continue
            }

            let chunkAudio = Array(audioSamples[startSample..<endSample])

            let dur = String(format: "%.1f", endTime - startTime)
            Self.logger.info("Aligning chunk \(chunkIdx + 1)/\(chunks.count): \(chunk.count) words, \(dur)s")

            let aligned = alignChunk(
                words: chunk,
                audioSamples: chunkAudio,
                model: model,
                language: language,
                audioOffset: startTime
            )
            result.append(contentsOf: aligned)
        }

        return result
    }

    func splitIntoChunks(words: [TranscriptionWord], maxDuration: Double) -> [[TranscriptionWord]] {
        guard let first = words.first else { return [] }

        var chunks: [[TranscriptionWord]] = []
        var currentChunk: [TranscriptionWord] = []
        var chunkStartTime = first.startTime

        for word in words {
            let chunkDuration = word.endTime - chunkStartTime
            if chunkDuration > maxDuration, !currentChunk.isEmpty {
                chunks.append(currentChunk)
                currentChunk = [word]
                chunkStartTime = word.startTime
            } else {
                currentChunk.append(word)
            }
        }

        if !currentChunk.isEmpty {
            chunks.append(currentChunk)
        }

        return chunks
    }

    // MARK: - Single Chunk Alignment

    private func alignChunk(
        words: [TranscriptionWord],
        audioSamples: [Float],
        model: Qwen3ForcedAligner,
        language: String,
        audioOffset: Double = 0.0
    ) -> [TranscriptionWord] {
        let text = words.map { $0.text }.joined(separator: " ")

        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else {
            return words
        }

        let aligned: [AlignedWord] = model.align(
            audio: audioSamples,
            text: text,
            sampleRate: Self.alignerSampleRate,
            language: language
        )

        guard !aligned.isEmpty else {
            Self.logger.info("Aligner returned 0 words — keeping original timestamps")
            return words
        }

        let zeroDurCount = aligned.filter { $0.startTime == $0.endTime }.count
        let zeroDurRate = Double(zeroDurCount) / Double(aligned.count)
        if zeroDurRate > 0.2 {
            let pct = String(format: "%.0f", zeroDurRate * 100)
            Self.logger.warning(
                "Aligner chunk: \(zeroDurCount)/\(aligned.count) zero-dur (\(pct)%) — fallback to Whisper"
            )
            return words
        }

        return mapAlignedToOriginal(original: words, aligned: aligned, audioOffset: audioOffset)
    }

    private func mapAlignedToOriginal(
        original: [TranscriptionWord],
        aligned: [AlignedWord],
        audioOffset: Double
    ) -> [TranscriptionWord] {
        if original.count == aligned.count {
            let result = zip(original, aligned).map { orig, al in
                TranscriptionWord(
                    text: orig.text,
                    startTime: Double(al.startTime) + audioOffset,
                    endTime: Double(al.endTime) + audioOffset,
                    confidence: orig.confidence
                )
            }

            let zeroDurCount = result.filter { $0.startTime == $0.endTime }.count
            if zeroDurCount > 0 {
                Self.logger.info(
                    "Fast path: \(original.count) words, \(zeroDurCount) zero-dur from aligner (kept for fixZeroDurationWords)"
                )
            }

            return result
        }

        Self.logger.info("Word count mismatch: original=\(original.count), aligned=\(aligned.count) — using text matching")
        return matchByText(original: original, aligned: aligned, audioOffset: audioOffset)
    }

    func matchByText(
        original: [TranscriptionWord],
        aligned: [AlignedWord],
        audioOffset: Double
    ) -> [TranscriptionWord] {
        let searchWindow = 10
        var result: [TranscriptionWord] = []
        var matchedFlags: [Bool] = []
        var mismatchedTokens: [(original: String, aligned: String)] = []
        var alignedIdx = 0

        for orig in original {
            let origNorm = Self.normalizeWord(orig.text)

            var found = false
            for searchIdx in alignedIdx..<min(alignedIdx + searchWindow, aligned.count) {
                let alignNorm = Self.normalizeWord(aligned[searchIdx].text)
                if Self.wordsMatch(origNorm, alignNorm) {
                    if alignNorm != origNorm {
                        mismatchedTokens.append((original: origNorm, aligned: alignNorm))
                    }
                    result.append(TranscriptionWord(
                        text: orig.text,
                        startTime: Double(aligned[searchIdx].startTime) + audioOffset,
                        endTime: Double(aligned[searchIdx].endTime) + audioOffset,
                        confidence: orig.confidence
                    ))
                    alignedIdx = searchIdx + 1
                    found = true
                    matchedFlags.append(true)
                    break
                }
            }
            if found { continue }

            let concatSearchLimit = min(alignedIdx + searchWindow, aligned.count)
            for concatStart in alignedIdx..<concatSearchLimit {
                for concatLen in 2...3 {
                    let concatEnd = concatStart + concatLen
                    guard concatEnd <= aligned.count else { break }
                    let joined = aligned[concatStart..<concatEnd]
                        .map { Self.normalizeWord($0.text) }
                        .joined()
                    if joined == origNorm {
                        let startTime = Double(aligned[concatStart].startTime) + audioOffset
                        let endTime = Double(aligned[concatEnd - 1].endTime) + audioOffset
                        result.append(TranscriptionWord(
                            text: orig.text,
                            startTime: startTime,
                            endTime: endTime,
                            confidence: orig.confidence
                        ))
                        alignedIdx = concatEnd
                        found = true
                        matchedFlags.append(true)
                        break
                    }
                }
                if found { break }
            }
            if found { continue }

            result.append(orig)
            matchedFlags.append(false)
        }

        let matchedCount = matchedFlags.filter { $0 }.count
        let total = original.count
        let matchRate = total > 0 ? Double(matchedCount) / Double(total) : 1.0

        let ratePercent = String(format: "%.1f", matchRate * 100)
        Self.logger.info(
            "matchByText: \(total) Whisper words, \(matchedCount) matched, rate=\(ratePercent)%"
        )

        if !mismatchedTokens.isEmpty {
            let preview = mismatchedTokens.prefix(10).map { "'\($0.original)'→'\($0.aligned)'" }.joined(separator: ", ")
            Self.logger.info("matchByText: mismatched tokens (first \(min(10, mismatchedTokens.count))): \(preview)")
        }

        if matchRate < 0.5 {
            let origPreview = original.prefix(20).map { $0.text }.joined(separator: " ")
            let alignPreview = aligned.prefix(20).map { $0.text }.joined(separator: " ")
            let rateStr = String(format: "%.1f", matchRate * 100)
            Self.logger.warning(
                "matchByText: rate \(rateStr)% < 50% — discarding. orig[:20]=[\(origPreview)] align[:20]=[\(alignPreview)]"
            )
            return original
        }

        var interpolatedCount = 0
        result = Self.interpolateUnmatched(
            result: result,
            matchedFlags: matchedFlags,
            interpolatedCount: &interpolatedCount
        )
        if interpolatedCount > 0 {
            Self.logger.info("matchByText: interpolated \(interpolatedCount) unmatched words")
        }

        result = Self.enforceMonotonicity(result, originalCount: total)

        return result
    }

    private static func normalizeWord(_ text: String) -> String {
        text.lowercased()
            .trimmingCharacters(in: .punctuationCharacters)
            .trimmingCharacters(in: .whitespaces)
    }

    static func wordsMatch(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        if a.isEmpty || b.isEmpty { return false }

        let minLen = min(a.count, b.count)

        if minLen >= 5, levenshtein(a, b) <= 1 { return true }

        if minLen >= 6, commonPrefixLength(a, b) >= 4 { return true }

        return false
    }

    static func levenshtein(_ a: String, _ b: String) -> Int {
        let aChars = Array(a)
        let bChars = Array(b)
        let m = aChars.count
        let n = bChars.count

        if m == 0 { return n }
        if n == 0 { return m }

        var prev = Array(0...n)
        var curr = [Int](repeating: 0, count: n + 1)

        for i in 1...m {
            curr[0] = i
            for j in 1...n {
                if aChars[i - 1] == bChars[j - 1] {
                    curr[j] = prev[j - 1]
                } else {
                    curr[j] = 1 + min(prev[j - 1], prev[j], curr[j - 1])
                }
            }
            swap(&prev, &curr)
        }
        return prev[n]
    }

    static func commonPrefixLength(_ a: String, _ b: String) -> Int {
        var count = 0
        for (ca, cb) in zip(a, b) {
            if ca == cb { count += 1 } else { break }
        }
        return count
    }

    private static func interpolateUnmatched(
        result: [TranscriptionWord],
        matchedFlags: [Bool],
        interpolatedCount: inout Int
    ) -> [TranscriptionWord] {
        var out = result

        var i = 0
        while i < out.count {
            guard !matchedFlags[i] else { i += 1; continue }

            var runEnd = i
            while runEnd < out.count, !matchedFlags[runEnd] {
                runEnd += 1
            }

            let predIdx = (0..<i).reversed().first { matchedFlags[$0] }
            let succIdx = (runEnd..<out.count).first { matchedFlags[$0] }

            let spanStart: Double
            let spanEnd: Double

            switch (predIdx, succIdx) {
            case (let p?, let s?):
                spanStart = out[p].endTime
                spanEnd = out[s].startTime
            case (let p?, nil):
                spanStart = out[p].endTime
                spanEnd = out[p].endTime + Double(runEnd - i) * 0.1
            case (nil, let s?):
                spanStart = max(0, out[s].startTime - Double(runEnd - i) * 0.1)
                spanEnd = out[s].startTime
            case (nil, nil):
                i = runEnd
                continue
            }

            let spanDuration = max(0, spanEnd - spanStart)

            let totalChars = (i..<runEnd).reduce(0) { $0 + max(1, out[$1].text.count) }

            var cursor = spanStart
            for idx in i..<runEnd {
                let charFrac = Double(max(1, out[idx].text.count)) / Double(totalChars)
                let wordDur = spanDuration * charFrac
                let newStart = cursor
                let newEnd = cursor + wordDur
                out[idx] = TranscriptionWord(
                    text: out[idx].text,
                    startTime: newStart,
                    endTime: newEnd,
                    confidence: out[idx].confidence
                )
                cursor = newEnd
                interpolatedCount += 1
            }

            i = runEnd
        }

        return out
    }

    private static func enforceMonotonicity(_ words: [TranscriptionWord], originalCount: Int) -> [TranscriptionWord] {
        guard !words.isEmpty else { return words }

        let minDuration = 0.040
        var out = words
        var correctionCount = 0

        for i in 0..<out.count {
            if out[i].endTime - out[i].startTime < minDuration {
                out[i] = TranscriptionWord(
                    text: out[i].text,
                    startTime: out[i].startTime,
                    endTime: out[i].startTime + minDuration,
                    confidence: out[i].confidence
                )
                correctionCount += 1
            }

            if i + 1 < out.count, out[i + 1].startTime < out[i].startTime {
                out[i + 1] = TranscriptionWord(
                    text: out[i + 1].text,
                    startTime: out[i].startTime,
                    endTime: max(out[i + 1].endTime, out[i].startTime + minDuration),
                    confidence: out[i + 1].confidence
                )
                correctionCount += 1
            }
        }

        let correctionRate = originalCount > 0 ? Double(correctionCount) / Double(originalCount) : 0.0
        if correctionRate > 0.1 {
            let rateStr = String(format: "%.1f", correctionRate * 100)
            Self.logger.warning(
                "matchByText: monotonicity/duration corrections applied to \(correctionCount)/\(originalCount) words (\(rateStr)% > 10% threshold)"
            )
        } else if correctionCount > 0 {
            Self.logger.info("matchByText: \(correctionCount) monotonicity/duration corrections applied")
        }

        return out
    }

    // MARK: - Helpers

    static func languageHint(configured: String?, detected: String?) -> String {
        mapLanguageHint(configured ?? detected)
    }

    static func mapLanguageHint(_ code: String?) -> String {
        guard let code = code?.lowercased() else { return "English" }
        switch code {
        case "en", "english": return "English"
        case "ru", "russian": return "Russian"
        case "zh", "chinese": return "Chinese"
        case "ja", "japanese": return "Japanese"
        case "ko", "korean": return "Korean"
        case "fr", "french": return "French"
        case "de", "german": return "German"
        case "es", "spanish": return "Spanish"
        case "pt", "portuguese": return "Portuguese"
        case "it", "italian": return "Italian"
        case "ar", "arabic": return "Arabic"
        default: return "English"
        }
    }

    static func resample(_ samples: [Float], from sourceSR: Int, to targetSR: Int) -> [Float] {
        guard sourceSR != targetSR, !samples.isEmpty else { return samples }
        let ratio = Double(targetSR) / Double(sourceSR)
        let outputCount = Int(Double(samples.count) * ratio)
        var output = [Float](repeating: 0, count: outputCount)

        for i in 0..<outputCount {
            let srcPos = Double(i) / ratio
            let srcIdx = Int(srcPos)
            let frac = Float(srcPos - Double(srcIdx))

            if srcIdx + 1 < samples.count {
                output[i] = samples[srcIdx] * (1.0 - frac) + samples[srcIdx + 1] * frac
            } else if srcIdx < samples.count {
                output[i] = samples[srcIdx]
            }
        }

        return output
    }
}

// MARK: - Errors

public enum ForcedAlignerError: Error, CustomStringConvertible {
    case modelsNotLoaded

    public var description: String {
        switch self {
        case .modelsNotLoaded:
            return "Forced aligner models not loaded. Call loadModels() first."
        }
    }
}
