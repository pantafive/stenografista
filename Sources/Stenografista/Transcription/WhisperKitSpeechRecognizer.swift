import Foundation
import WhisperKit

public final class WhisperKitSpeechRecognizer: SpeechRecognizer, @unchecked Sendable {
    // cachesDirectory always returns a non-empty array in the user domain on macOS.
    // swiftlint:disable:next force_unwrapping
    static let downloadBase: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!

    private var pipe: WhisperKit?
    private let lock = NSLock()
    private let modelName: String
    private let language: String?
    private var detected: String?

    public var onChunkProgress: ((_ window: Int, _ total: Int) -> Void)?

    public var detectedLanguage: String? { lock.withLock { detected } }

    public init(model: String = "openai_whisper-small", language: String? = nil) {
        self.modelName = model
        self.language = language
    }

    public func loadModels() async throws {
        if let cachedPath = cachedModelFolder(variant: modelName) {
            log("Cache hit — loading \(modelName) from local cache: \(cachedPath)")
            let config = WhisperKitConfig(
                downloadBase: Self.downloadBase,
                modelFolder: cachedPath,
                verbose: false,
                logLevel: .none
            )
            do {
                let whisper = try await WhisperKit(config)
                lock.withLock { pipe = whisper }
                return
            } catch {
                log("Cached model corrupt — deleting \(cachedPath) and re-downloading: \(error)")
                try? FileManager.default.removeItem(atPath: cachedPath)
            }
        }

        log("Downloading \(modelName) from HuggingFace")
        let variant = modelName
        try await ModelLoadCoordinator.run("whisper:\(variant)", stallTimeout: .seconds(1800)) { [self] _ in
            let config = WhisperKitConfig(
                model: variant,
                downloadBase: Self.downloadBase,
                verbose: false,
                logLevel: .none
            )
            let whisper = try await WhisperKit(config)
            lock.withLock { pipe = whisper }
        }
    }

    func cachedModelFolder(variant: String) -> String? {
        let fm = FileManager.default
        let repoSubpath = "models/argmaxinc/whisperkit-coreml/\(variant)"
        let marker = "AudioEncoder.mlmodelc"

        let cachesPath = Self.downloadBase.appendingPathComponent(repoSubpath).path
        if fm.fileExists(atPath: "\(cachesPath)/\(marker)") {
            return cachesPath
        }

        let docsDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Documents/huggingface")
        let oldPath = docsDir.appendingPathComponent(repoSubpath).path
        if fm.fileExists(atPath: "\(oldPath)/\(marker)") {
            return oldPath
        }

        return nil
    }

    static func makeDecodingOptions(language: String?) -> DecodingOptions {
        DecodingOptions(
            verbose: false,
            task: .transcribe,
            language: language,
            temperatureFallbackCount: 0,
            usePrefillPrompt: true,
            detectLanguage: language == nil,
            wordTimestamps: true,
            compressionRatioThreshold: nil,
            logProbThreshold: nil,
            noSpeechThreshold: nil,
            chunkingStrategy: .vad
        )
    }

    public func transcribe(_ samples: [Float], sampleRate: Int) async throws -> [TranscriptionWord] {
        let whisper: WhisperKit = try lock.withLock {
            guard let p = pipe else { throw WhisperKitSpeechRecognizerError.modelsNotLoaded }
            detected = nil
            return p
        }

        let audioDuration = Double(samples.count) / Double(sampleRate)
        log("Starting WhisperKit transcribe: \(String(format: "%.1f", audioDuration))s audio, model=\(modelName)")

        let options = Self.makeDecodingOptions(language: language)

        let totalWindows = max(1, Int((audioDuration / 30).rounded(.up)))
        let callback: TranscriptionCallback = { [self] progress in
            self.onChunkProgress?(min(progress.windowId + 1, totalWindows), totalWindows)
            return nil
        }

        let start = CFAbsoluteTimeGetCurrent()
        let windows = try await decodeWindows(whisper, samples: samples, options: options, callback: callback)
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        log("WhisperKit transcribe done: \(String(format: "%.1f", elapsed))s elapsed (\(String(format: "%.1fx", audioDuration / elapsed)) realtime)")

        if language == nil {
            recordDetectedLanguage(from: windows.map { window in
                LanguageWindow(
                    language: window.language,
                    duration: window.segments.reduce(0.0) { $0 + Double(max(0, $1.end - $1.start)) }
                )
            })
        }

        return Self.words(from: windows, specialTokenBegin: whisper.tokenizer?.specialTokens.specialTokenBegin ?? .max)
    }

    static func words(
        from windows: [(language: String?, segments: [TranscriptionSegment])], specialTokenBegin: Int
    ) -> [TranscriptionWord] {
        let languagesWithoutSpaces: Set<String?> = ["zh", "yue", "ja", "th", "lo", "my"]
        var words = [TranscriptionWord]()
        for window in windows {
            let writtenWithoutSpaces = languagesWithoutSpaces.contains(window.language)
            for segment in window.segments {
                guard let timings = segment.words else { continue }
                var startsPhrase = timings.first?.tokens.first == segment.tokens.first { $0 < specialTokenBegin }
                for timing in timings {
                    let text = timing.word.trimmingCharacters(in: CharacterSet.whitespaces)
                    startsPhrase = startsPhrase || timing.word.first?.isWhitespace == true
                    guard !text.isEmpty else { continue }
                    let attachment: Attachment = startsPhrase ? .afterMark : .always
                    words.append(TranscriptionWord(
                        text: text,
                        startTime: Double(timing.start).rounded3(),
                        endTime: Double(timing.end).rounded3(),
                        confidence: timing.probability,
                        attachment: writtenWithoutSpaces ? attachment : nil
                    ))
                    startsPhrase = false
                }
            }
        }

        return words
    }

    private func decodeWindows(
        _ whisper: WhisperKit,
        samples: [Float],
        options: DecodingOptions,
        callback: @escaping TranscriptionCallback
    ) async throws -> [(language: String?, segments: [TranscriptionSegment])] {
        let windowSamples = whisper.featureExtractor.windowSamples ?? Constants.defaultWindowSamples

        guard samples.count > windowSamples else {
            let results = try await whisper.transcribe(audioArray: samples, decodeOptions: options, callback: callback)
            return results.map { (language: $0.language, segments: $0.segments) }
        }

        let chunker = VADAudioChunker(vad: whisper.voiceActivityDetector)
        let chunks = try await chunker.chunkAll(
            audioArray: samples, maxChunkLength: windowSamples, decodeOptions: options)

        var chunkOptions = options
        chunkOptions.clipTimestamps = []
        let chunkOptionsPerChunk: [DecodingOptions?] = Array(repeating: chunkOptions, count: chunks.count)

        var results = await whisper.transcribeWithOptions(
            audioArrays: chunks.map(\.audioSamples),
            decodeOptionsArray: chunkOptionsPerChunk,
            seekOffsets: chunks.map(\.seekOffsetIndex),
            callback: callback
        )

        let failed = Self.failedIndices(in: results)
        if !failed.isEmpty {
            log("\(failed.count) of \(chunks.count) chunks failed to decode — retrying each on its own")
            let retryOptions: [DecodingOptions?] = [chunkOptions]
            for index in failed {
                if case .failure(let error) = results[index] {
                    log("chunk \(index + 1)/\(chunks.count) failed: \(error)")
                }
                let retried = await whisper.transcribeWithOptions(
                    audioArrays: [chunks[index].audioSamples],
                    decodeOptionsArray: retryOptions,
                    seekOffsets: [chunks[index].seekOffsetIndex]
                )
                guard let outcome = retried.first else { continue }
                results = Self.replacing(results, at: index, with: outcome)
            }
            let stillFailing = Self.failedIndices(in: results)
            if stillFailing.isEmpty {
                log("all \(failed.count) retried chunks decoded on the second attempt")
            } else {
                log("\(stillFailing.count) of \(chunks.count) chunks failed twice — that audio is missing from the transcript")
            }
        }

        return chunker
            .updateSeekOffsetsForResults(chunkedResults: results, audioChunks: chunks)
            .map { (language: $0.language, segments: $0.segments) }
    }

    static func failedIndices<Success>(in results: [Result<Success, any Error>]) -> [Int] {
        results.indices.filter { index in
            if case .failure = results[index] { return true }
            return false
        }
    }

    static func replacing<Success>(
        _ results: [Result<Success, any Error>], at index: Int, with outcome: Result<Success, any Error>
    ) -> [Result<Success, any Error>] {
        guard results.indices.contains(index) else { return results }
        var updated = results
        updated[index] = outcome
        return updated
    }

    public func unloadModels() {
        lock.withLock { pipe = nil }
    }

    private func log(_ message: String) { Log.info(message, tag: "WhisperKit") }

    private func recordDetectedLanguage(from windows: [LanguageWindow]) {
        let vote = Self.majorityLanguage(across: windows)
        lock.withLock { detected = vote.language }

        guard let winner = vote.language else {
            log("Language detection returned nothing across \(windows.count) windows — aligner keeps its default hint")
            return
        }
        let tally = vote.tallies
            .map { "\($0.language) \($0.windows)w/\(String(format: "%.1f", $0.seconds))s" }
            .joined(separator: ", ")
        log("Detected language=\(winner) (\(windows.count) windows: \(tally))")
    }
}

// MARK: - Recording-Level Language Vote

extension WhisperKitSpeechRecognizer {
    struct LanguageWindow: Sendable, Equatable {
        let language: String?
        let duration: Double
    }

    struct LanguageTally: Sendable, Equatable {
        let language: String
        let windows: Int
        let seconds: Double
    }

    struct LanguageVote: Sendable, Equatable {
        let language: String?
        let tallies: [LanguageTally]
    }

    static func majorityLanguage(across windows: [LanguageWindow]) -> LanguageVote {
        var seconds = [String: Double]()
        var counts = [String: Int]()
        var order = [String]()

        for window in windows {
            guard let code = window.language, !code.isEmpty, window.duration > 0 else { continue }
            if counts[code] == nil { order.append(code) }
            seconds[code, default: 0] += window.duration
            counts[code, default: 0] += 1
        }

        let ranked = order.enumerated().sorted { lhs, rhs in
            let leftSeconds = seconds[lhs.element] ?? 0
            let rightSeconds = seconds[rhs.element] ?? 0
            if leftSeconds != rightSeconds { return leftSeconds > rightSeconds }
            let leftCount = counts[lhs.element] ?? 0
            let rightCount = counts[rhs.element] ?? 0
            if leftCount != rightCount { return leftCount > rightCount }
            return lhs.offset < rhs.offset
        }
        let tallies = ranked.map {
            LanguageTally(language: $0.element, windows: counts[$0.element] ?? 0, seconds: seconds[$0.element] ?? 0)
        }
        return LanguageVote(language: tallies.first?.language, tallies: tallies)
    }
}

public enum WhisperKitSpeechRecognizerError: Error, CustomStringConvertible {
    case modelsNotLoaded

    public var description: String {
        switch self {
        case .modelsNotLoaded:
            return "WhisperKit models not loaded. Call loadModels() first."
        }
    }
}
