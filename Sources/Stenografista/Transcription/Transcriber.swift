import Foundation

public final class Transcriber: @unchecked Sendable {
    private let pipeline: TranscriptionPipeline
    private let trackExtractor: TrackExtracting

    private let sttSampleRate: Int = 16000

    public var onTranscriptionComplete: ((String, Result<TranscriptionResult, Error>) -> Void)?

    /// Called when pipeline progress changes (stage transitions). Thread-safe, called from background.
    public var onProgress: (@Sendable (PipelineProgress) -> Void)?

    public var onModelsReady: ((Result<Void, Error>) -> Void)?

    private let modelStateLock = NSLock()
    private var _modelsReady = false
    private var _modelLoadingError: Error?

    /// Track whether models are loaded. Thread-safe.
    public var modelsReady: Bool {
        modelStateLock.lock()
        defer { modelStateLock.unlock() }
        return _modelsReady
    }

    public var modelLoadingError: Error? {
        modelStateLock.lock()
        defer { modelStateLock.unlock() }
        return _modelLoadingError
    }

    private var modelLoadingTask: Task<Void, Error>?
    private var retiredLoadingTask: Task<Void, Error>?

    private let inflightGroup = DispatchGroup()

    private var inflightTask: Task<Void, Never>?
    private let inflightTaskLock = NSLock()

    private let debugFilesLock = NSLock()
    private var _savesDebugFiles: Bool

    var savesDebugFiles: Bool {
        get { debugFilesLock.withLock { _savesDebugFiles } }
        set { debugFilesLock.withLock { _savesDebugFiles = newValue } }
    }

    public init(
        pipeline: TranscriptionPipeline,
        trackExtractor: TrackExtracting = TrackExtractor(),
        savesDebugFiles: Bool = false
    ) {
        self.pipeline = pipeline
        self.trackExtractor = trackExtractor
        self._savesDebugFiles = savesDebugFiles
    }

    public convenience init(
        speechRecognizer: SpeechRecognizer,
        speakerDiarizer: SpeakerDiarizer? = nil,
        trackExtractor: TrackExtracting = TrackExtractor()
    ) {
        let pipeline = SeparateTracksPipeline(
            speechRecognizer: speechRecognizer,
            speakerDiarizer: speakerDiarizer
        )
        self.init(pipeline: pipeline, trackExtractor: trackExtractor)
    }

    public func startLoadingModels() {
        guard modelLoadingTask == nil else { return }
        let previous = retiredLoadingTask
        modelLoadingTask = Task.detached(priority: .userInitiated) { [weak self] in
            _ = await previous?.result
            guard let self else { return }
            do {
                await self.loadVoiceActivityDetector()
                for recognizer in self.pipeline.recognizers {
                    try await recognizer.loadModels()
                }
                try await self.loadDiarizer()
                if let aligner = self.pipeline.forcedAligner {
                    do {
                        try await aligner.loadModels()
                    } catch {
                        self.log("Forced aligner model loading failed (alignment disabled): \(error)")
                    }
                }
                try Task.checkCancellation()
                self.modelStateLock.withLock { self._modelsReady = true }
                self.log("Models ready")
                self.onModelsReady?(.success(()))
            } catch {
                guard !Task.isCancelled else {
                    self.releaseModels()
                    self.log("Model loading cancelled")
                    return
                }
                self.log("Model loading failed (will not retry): \(error)")
                self.modelStateLock.withLock { self._modelLoadingError = error }
                self.onModelsReady?(.failure(error))
                throw error
            }
        }
    }

    private func loadVoiceActivityDetector() async {
        guard let vad = pipeline.voiceActivityDetector else { return }
        do {
            try await vad.loadModel()
            log("VAD model loaded")
        } catch {
            log("VAD model failed to load: \(error) — VAD will pass audio through unfiltered")
        }
    }

    private func loadDiarizer() async throws {
        guard let diarizer = pipeline.diarizer else { return }
        do {
            try await diarizer.loadModels()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            log("Diarizer model loading failed (speaker labels disabled for now): \(error)")
        }
    }

    public func waitForModels() async throws {
        guard let task = modelLoadingTask else {
            throw TranscriberError.modelsNotStarted
        }
        try await task.value
    }

    public func transcribeAsync(_ mergedPath: String) {
        if let loadError = modelLoadingError {
            log("Transcription failed for \(mergedPath): model loading previously failed (\(loadError))")
            onTranscriptionComplete?(mergedPath, .failure(loadError))
            return
        }
        inflightTaskLock.lock()
        let existingTask = inflightTask
        inflightTask = nil
        inflightTaskLock.unlock()
        if let existingTask {
            existingTask.cancel()
            log("Cancelled previous in-flight transcription before starting new one")
        }
        let group = inflightGroup
        group.enter()
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            defer { group.leave() }
            guard let self else { return }
            do {
                let result = try await self.transcribe(mergedPath)
                guard !Task.isCancelled else {
                    self.onTranscriptionComplete?(mergedPath, .failure(CancellationError()))
                    return
                }
                self.onTranscriptionComplete?(mergedPath, .success(result))
            } catch {
                if Task.isCancelled || error is CancellationError {
                    self.onTranscriptionComplete?(mergedPath, .failure(CancellationError()))
                    return
                }
                self.log("Transcription failed for \(mergedPath): \(error)")
                self.onTranscriptionComplete?(mergedPath, .failure(error))
            }
        }
        inflightTaskLock.lock()
        inflightTask = task
        inflightTaskLock.unlock()
    }

    public func cancel() {
        inflightTaskLock.lock()
        let task = inflightTask
        inflightTask = nil
        inflightTaskLock.unlock()
        task?.cancel()
        retireLoadingTask()
        log("Cancelled in-flight transcription")
    }

    @discardableResult
    public func waitForCompletion(timeout: TimeInterval = 300) -> Bool {
        let result = inflightGroup.wait(timeout: .now() + timeout)
        return result == .success
    }

    public func resetModelLoadingError() {
        modelStateLock.withLock { _modelLoadingError = nil }
        modelLoadingTask = nil
    }

    public func unloadModels() {
        retireLoadingTask()
        releaseModels()
        log("Models unloaded to free memory")
    }

    private func retireLoadingTask() {
        guard let task = modelLoadingTask else { return }
        task.cancel()
        retiredLoadingTask = task
        modelLoadingTask = nil
    }

    private func releaseModels() {
        for recognizer in pipeline.recognizers {
            recognizer.unloadModels()
        }
        pipeline.diarizer?.unloadModels()
        pipeline.forcedAligner?.unloadModels()
        pipeline.voiceActivityDetector?.unloadModel()
        modelStateLock.withLock { _modelsReady = false }
    }

    private func log(_ message: String) { Log.info(message, tag: "Transcriber") }

    public func runPipeline(_ mergedPath: String) async throws -> PipelineResult {
        log("Running STT pipeline (raw): \(mergedPath)")

        if !modelsReady, modelLoadingTask != nil {
            log("Waiting for models to finish loading...")
            try await waitForModels()
        }

        let progressCallback = onProgress
        return try await pipeline.run(
            m4aPath: mergedPath, trackExtractor: trackExtractor, sttSampleRate: sttSampleRate,
            onProgress: progressCallback
        )
    }

    public func postProcess(_ pipelineResult: PipelineResult, mergedPath: String) throws -> TranscriptionResult {
        let rawSegments = Self.groupIntoSegments(pipelineResult.labeledWords)

        let isMultiTrack = pipeline is MergedTrackPipeline && pipelineResult.diarization?.failure == nil
        let (reconstructed, debugEntries) = TranscriptReconstruction.reconstruct(
            rawSegments, isMultiTrack: isMultiTrack
        )
        log("Reconstruction: \(rawSegments.count) segments → \(reconstructed.count) segments (\(debugEntries.count) decisions)")

        if savesDebugFiles {
            Self.writeDebugFiles(debugEntries, attribution: pipelineResult.attributionDebug, mergedPath: mergedPath)
        }

        let result = TranscriptionResult(
            segments: reconstructed,
            speakers: pipelineResult.speakers,
            duration: pipelineResult.duration,
            speakerEmbeddings: pipelineResult.speakerEmbeddings,
            diarizationFailure: pipelineResult.diarization?.failure
        )

        onProgress?(.writingTranscript)
        let srtPath = Self.transcriptPath(for: mergedPath)
        try Self.writeSRT(result, to: srtPath)
        log("Wrote transcript: \(srtPath)")

        return result
    }

    public func transcribe(_ mergedPath: String) async throws -> TranscriptionResult {
        log("Starting transcription: \(mergedPath)")

        if !modelsReady, modelLoadingTask != nil {
            log("Waiting for models to finish loading...")
            try await waitForModels()
        }

        let progressCallback = onProgress
        let pipelineResult = try await pipeline.run(
            m4aPath: mergedPath, trackExtractor: trackExtractor, sttSampleRate: sttSampleRate,
            onProgress: progressCallback
        )
        try Task.checkCancellation()

        RecordingMetadataStore.setMicEchoSegmentsDropped(
            pipelineResult.micEchoSegmentsDropped, at: PathUtils.metaPath(for: mergedPath)
        )
        RecordingMetadataStore.setDiarization(pipelineResult.diarization, at: PathUtils.metaPath(for: mergedPath))
        RecordingMetadataStore.setCallNames(
            pipelineResult.callNames, voiceSeconds: pipelineResult.callVoiceSeconds, at: PathUtils.metaPath(for: mergedPath)
        )

        let rawSegments = Self.groupIntoSegments(pipelineResult.labeledWords)

        let isMultiTrack = pipeline is MergedTrackPipeline && pipelineResult.diarization?.failure == nil
        let (reconstructed, debugEntries) = TranscriptReconstruction.reconstruct(
            rawSegments, isMultiTrack: isMultiTrack
        )
        log("Reconstruction: \(rawSegments.count) segments → \(reconstructed.count) segments (\(debugEntries.count) decisions)")

        if savesDebugFiles {
            Self.writeDebugFiles(debugEntries, attribution: pipelineResult.attributionDebug, mergedPath: mergedPath)
        }

        let result = TranscriptionResult(
            segments: reconstructed,
            speakers: pipelineResult.speakers,
            duration: pipelineResult.duration,
            speakerEmbeddings: pipelineResult.speakerEmbeddings,
            diarizationFailure: pipelineResult.diarization?.failure
        )

        onProgress?(.writingTranscript)
        let srtPath = Self.transcriptPath(for: mergedPath)
        try Self.writeSRT(result, to: srtPath)
        log("Wrote transcript: \(srtPath)")

        return result
    }

    // MARK: - Path Derivation

    public static func transcriptPath(for mergedPath: String) -> String {
        PathUtils.transcriptPath(for: mergedPath)
    }

    public static func mergedPath(fromMicPath micPath: String) -> String {
        PathUtils.mergedPath(fromMicPath: micPath)
    }

    // MARK: - Backward Compatibility (delegating to extracted utilities)

    public static func assignSpeakerLabels(
        words: [TranscriptionWord],
        diarizationSegments: [DiarizationSegment]
    ) -> [String] {
        SpeakerAttribution.assignSpeakerLabels(words: words, diarizationSegments: diarizationSegments)
    }

    static func readableSpeakerId(_ rawId: String) -> String {
        SpeakerAttribution.readableSpeakerId(rawId)
    }

    struct AudioStats {
        let rms: Float
        let peak: Float
    }

    static func audioStats(_ samples: [Float]) -> AudioStats {
        let stats = AudioAnalysis.audioStats(samples)
        return AudioStats(rms: stats.rms, peak: stats.peak)
    }

    static func hasAudio(_ samples: [Float], rmsThreshold: Float = 1e-3, peakThreshold: Float = 0.01) -> Bool {
        AudioAnalysis.hasAudio(samples, rmsThreshold: rmsThreshold, peakThreshold: peakThreshold)
    }

    // MARK: - Segment Grouping

    static func groupIntoSegments(_ labeledWords: [LabeledWord]) -> [TranscriptSegment] {
        guard !labeledWords.isEmpty else { return [] }

        var segments = [TranscriptSegment]()
        var currentSpeaker = labeledWords[0].speaker
        var currentWords = [TranscriptionWord]()

        for labeled in labeledWords {
            if labeled.speaker != currentSpeaker {
                if !currentWords.isEmpty {
                    segments.append(makeSegment(speaker: currentSpeaker, words: currentWords))
                }
                currentSpeaker = labeled.speaker
                currentWords = [labeled.word]
            } else {
                currentWords.append(labeled.word)
            }
        }

        if !currentWords.isEmpty {
            segments.append(makeSegment(speaker: currentSpeaker, words: currentWords))
        }

        return segments
    }

    private static func makeSegment(speaker: String, words: [TranscriptionWord]) -> TranscriptSegment {
        precondition(!words.isEmpty, "makeSegment called with empty words array")
        let text = words.dropFirst().reduce(words[0].text.trimmingCharacters(in: .whitespaces)) { text, word in
            text + WordSpacing.separator(after: text, before: word) + word.text.trimmingCharacters(in: .whitespaces)
        }
        return TranscriptSegment(
            speaker: speaker,
            // words is non-empty (precondition above)
            // swiftlint:disable:next force_unwrapping
            startTime: words.first!.startTime,
            // words is non-empty (precondition above)
            // swiftlint:disable:next force_unwrapping
            endTime: words.last!.endTime,
            text: text,
            words: words
        )
    }

    // MARK: - Debug Files

    private static func writeDebugFiles(
        _ reconstruction: [ReconstructionDebugEntry], attribution: AttributionDebugReport?, mergedPath: String
    ) {
        if !reconstruction.isEmpty {
            let path = PathUtils.derivedPath(from: mergedPath, suffix: "reconstruction_debug", ext: "json")
            writeReconstructionDebug(reconstruction, to: path)
        }
        if let attribution {
            let path = PathUtils.derivedPath(from: mergedPath, suffix: "attribution_debug", ext: "json")
            writeAttributionDebug(attribution, to: path)
        }
    }

    static func writeReconstructionDebug(_ entries: [ReconstructionDebugEntry], to path: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(entries)
            try RecordingFiles.write(to: path) { try data.write(to: URL(fileURLWithPath: path), options: .atomic) }
        } catch {
            Log.info("Failed to write reconstruction debug log: \(error)", tag: "Transcriber")
        }
    }

    static func writeAttributionDebug(_ report: AttributionDebugReport, to path: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(report)
            try RecordingFiles.write(to: path) { try data.write(to: URL(fileURLWithPath: path), options: .atomic) }
        } catch {
            Log.info("Failed to write attribution debug log: \(error)", tag: "Transcriber")
        }
    }

    // MARK: - SRT Output

    static func writeSRT(_ result: TranscriptionResult, to path: String) throws {
        var srt = ""
        for (index, segment) in result.segments.enumerated() {
            let srtText = segment.text.replacingOccurrences(of: "\n\n", with: "\n", options: .literal)
            srt += "\(index + 1)\n"
            srt += "\(srtTime(segment.startTime)) --> \(srtTime(segment.endTime))\n"
            srt += "[\(segment.speaker)] \(srtText)\n"
            srt += "\n"
        }
        try RecordingFiles.write(to: path) { try srt.write(toFile: path, atomically: true, encoding: .utf8) }
    }

    private static func srtTime(_ seconds: Double) -> String {
        let h = Int(seconds) / 3600
        let m = (Int(seconds) % 3600) / 60
        let s = Int(seconds) % 60
        let ms = Int((seconds - Double(Int(seconds))) * 1000)
        return String(format: "%02d:%02d:%02d,%03d", h, m, s, ms)
    }
}

public enum TranscriberError: Error, CustomStringConvertible {
    case modelsNotStarted
    case sttTimeout(track: String, timeout: Double)

    public var description: String {
        switch self {
        case .modelsNotStarted:
            return "Model loading was never started. Call startLoadingModels() first."
        case .sttTimeout(let track, let timeout):
            return "STT timed out on \(track) track after \(String(format: "%.0f", timeout))s"
        }
    }
}
