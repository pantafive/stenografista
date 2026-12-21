import Foundation
import GigaAM
import MLX

public final class GigaAMMLXSpeechRecognizer: SpeechRecognizer, @unchecked Sendable {
    public static let defaultModel: GigaAMModel = .multilingualV2RNNT

    /// The languages GigaAM Multilingual v2 knows, from its `gigaam.json`.
    static let modelLanguages: Set<String> = [
        "ru", "en", "kk", "ky", "uz", "be", "fr", "es", "ba", "ka", "hy",
        "ro", "tk", "az", "tg", "de", "it", "nl", "pl", "pt", "tt"
    ]

    /// Russian calls carry English terms. `nil`, for Auto-detect or a language the model does not know,
    /// leaves the language to the model.
    static func languageHint(for language: String?) -> String? {
        guard let language, modelLanguages.contains(language) else { return nil }
        return language == "ru" ? "ru-en" : language
    }

    private let modelSampleRate = 16000

    private let gigaAMModel: GigaAMModel
    private let store: ModelStore
    let languageHint: String?
    private let retireLegacyCache: () -> Void
    private var transcriber: GigaAM.Transcriber?
    private let lock = NSLock()

    /// Called with the share of the current `transcribe` call that is complete, in percent.
    public var onPercentProgress: (@Sendable (Int) -> Void)?

    public init(
        model: GigaAMModel = GigaAMMLXSpeechRecognizer.defaultModel,
        store: ModelStore = .default,
        language: String? = nil,
        retireLegacyCache: (() -> Void)? = nil
    ) {
        self.gigaAMModel = model
        self.store = store
        self.languageHint = Self.languageHint(for: language)
        self.retireLegacyCache = retireLegacyCache ?? { ModelMaintenance.deleteLegacyGigaAMCache() }
    }

    public func loadModels() async throws {
        MLXMemoryLimits.apply()
        let model = gigaAMModel
        let store = store
        let languageHint = languageHint
        let unreadable = InvalidModelCount()
        let loaded = try await ModelLoadCoordinator.run("gigaam-asr", isRetryable: Self.isRetryable) { heartbeat in
            try await Self.mapCancellation {
                if !store.isDownloaded(model) {
                    let tracker = ProgressTracker()
                    try await store.download(model) { progress in
                        heartbeat()
                        let pct = (Int(progress.fractionCompleted * 100) / 10) * 10
                        if pct != tracker.lastPct {
                            tracker.lastPct = pct
                            Log.info("Fetching GigaAM \(model): \(pct)%", tag: "GigaAM-MLX")
                        }
                    }
                }
                heartbeat()
                do {
                    return try await GigaAM.Transcriber(model: model, store: store, language: languageHint)
                } catch let error as GigaAMError where error.code == .invalidModel {
                    // A read can fail transiently under memory pressure; a model that fails twice is damaged,
                    // for example by a cache cleaner, and the next attempt downloads it again.
                    unreadable.count += 1
                    if unreadable.count > 1 {
                        try store.remove(model)
                    }
                    throw error
                }
            }
        }
        lock.withLock { transcriber = loaded }
        Log.info("GigaAM \(model) loaded from \(store.directory.path)", tag: "GigaAM-MLX")
        retireLegacyCache()
    }

    public func transcribe(_ samples: [Float], sampleRate: Int) async throws -> [TranscriptionWord] {
        try await transcribe(samples, sampleRate: sampleRate, speechRanges: nil)
    }

    public func transcribe(
        _ samples: [Float], sampleRate: Int, speechRanges: [Range<TimeInterval>]?
    ) async throws -> [TranscriptionWord] {
        let loaded: GigaAM.Transcriber = try lock.withLock {
            guard let t = transcriber else { throw GigaAMMLXError.modelsNotLoaded }
            return t
        }
        guard sampleRate == modelSampleRate else {
            throw GigaAMMLXError.unsupportedSampleRate(sampleRate)
        }

        guard samples.count >= 320 else {
            Log.info("Skipping audio shorter than 20 ms", tag: "GigaAM-MLX")
            return []
        }

        let report = onPercentProgress
        let tracker = ProgressTracker()
        let start = CFAbsoluteTimeGetCurrent()
        let segmentation = Self.segmentation(speechRanges: speechRanges)
        let transcript = try await Self.mapCancellation {
            try await loaded.transcribe(
                samples: samples, sampleRate: Double(self.modelSampleRate), segmentation: segmentation
            ) { progress in
                let pct = Int(progress.fractionCompleted * 100)
                if pct != tracker.lastPct {
                    tracker.lastPct = pct
                    report?(pct)
                }
            }
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        let duration = Double(samples.count) / Double(modelSampleRate)
        Log.info(
            "GigaAM MLX decoded \(String(format: "%.1f", duration))s in \(String(format: "%.2f", elapsed))s "
                + "(\(String(format: "%.1f", duration / max(elapsed, 0.001)))x RT): "
                + "\(transcript.segments.count) segment(s), \(transcript.words.count) words",
            tag: "GigaAM-MLX"
        )
        return transcript.words.map { w in
            TranscriptionWord(text: w.text, startTime: w.start.rounded3(), endTime: w.end.rounded3())
        }
    }

    public func unloadModels() {
        lock.withLock { transcriber = nil }
        Memory.clearCache()
    }

    /// The app's speech regions keep words that the library's detector scores as pauses; regions over 30 s are
    /// split by the library's detector. Without regions, one pass over several utterances drops words, so the
    /// library's detector splits even short audio.
    static func segmentation(speechRanges: [Range<TimeInterval>]?) -> Segmentation {
        guard let speechRanges else { return .voiceActivity() }
        return .ranges(speechRanges)
    }

    /// Disk, checksum and language failures repeat on every attempt; a download would also start from zero.
    static func isRetryable(_ error: Error) -> Bool {
        guard let error = error as? GigaAMError else { return true }
        return !terminalCodes.contains(error.code)
    }

    private static let terminalCodes: Set<GigaAMError.Code> = [.storageFailed, .checksumMismatch, .unsupportedLanguage]

    /// The library reports cancellation as a `GigaAMError`; callers here test for `CancellationError`.
    static func mapCancellation<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as GigaAMError where error.code == .cancelled {
            throw CancellationError()
        }
    }
}

private final class InvalidModelCount: @unchecked Sendable {
    var count = 0
}

public enum GigaAMMLXError: Error, CustomStringConvertible {
    case modelsNotLoaded
    case unsupportedSampleRate(Int)

    public var description: String {
        switch self {
        case .modelsNotLoaded:
            return "GigaAM models not loaded. Call loadModels() first."
        case .unsupportedSampleRate(let rate):
            return "GigaAM requires 16kHz audio, got \(rate)Hz."
        }
    }
}
