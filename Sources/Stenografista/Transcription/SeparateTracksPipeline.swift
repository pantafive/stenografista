import Foundation

public struct SeparateTracksPipeline: TranscriptionPipeline {
    let speechRecognizer: SpeechRecognizer
    private let speakerDiarizer: SpeakerDiarizer?
    private let vad: VoiceActivityDetector?
    private let echoFilter: EchoFilter?
    private let speakerClusterer: SpeakerClusterer?

    public var recognizers: [SpeechRecognizer] { [speechRecognizer] }
    public var diarizer: SpeakerDiarizer? { speakerDiarizer }
    public var voiceActivityDetector: VoiceActivityDetector? { vad }

    public init(
        speechRecognizer: SpeechRecognizer,
        speakerDiarizer: SpeakerDiarizer? = nil,
        vad: VoiceActivityDetector? = nil,
        echoFilter: EchoFilter? = nil,
        speakerClusterer: SpeakerClusterer? = nil
    ) {
        self.speechRecognizer = speechRecognizer
        self.speakerDiarizer = speakerDiarizer
        self.vad = vad
        self.echoFilter = echoFilter
        self.speakerClusterer = speakerClusterer
    }

    public struct Transcripts: Codable, Sendable {
        public let micWords: [TranscriptionWord]
        public let systemWords: [TranscriptionWord]
        public let isSingleTrack: Bool
        public let micHasAudio: Bool
        public let systemHasAudio: Bool

        public init(micWords: [TranscriptionWord], systemWords: [TranscriptionWord], isSingleTrack: Bool,
                    micHasAudio: Bool, systemHasAudio: Bool) {
            self.micWords = micWords
            self.systemWords = systemWords
            self.isSingleTrack = isSingleTrack
            self.micHasAudio = micHasAudio
            self.systemHasAudio = systemHasAudio
        }
    }

    public struct DiarizationInput: Sendable {
        public let micSamples: [Float]
        public let systemSamples: [Float]

        public init(micSamples: [Float], systemSamples: [Float]) {
            self.micSamples = micSamples
            self.systemSamples = systemSamples
        }
    }

    @preconcurrency
    public func run(
        m4aPath: String,
        trackExtractor: TrackExtracting,
        sttSampleRate: Int,
        onProgress: (@Sendable (PipelineProgress) -> Void)? = nil
    ) async throws -> PipelineResult {
        let (transcripts, input) = try await transcribeTracks(
            m4aPath: m4aPath, trackExtractor: trackExtractor, sttSampleRate: sttSampleRate, onProgress: onProgress
        )
        return try await diarizeAndLabel(
            transcripts, input: input, sttSampleRate: sttSampleRate,
            callTimeline: CallTimelineContext.load(forRecording: m4aPath), onProgress: onProgress
        )
    }

    @preconcurrency
    public func transcribeTracks(
        m4aPath: String,
        trackExtractor: TrackExtracting,
        sttSampleRate: Int,
        onProgress: (@Sendable (PipelineProgress) -> Void)? = nil
    ) async throws -> (Transcripts, DiarizationInput) {
        onProgress?(.extractingAudio)
        let trackCount = try await trackExtractor.audioTrackCount(from: m4aPath)
        let isSingleTrack = trackCount < 2

        if isSingleTrack {
            Log.info("Single-track file detected (\(trackCount) tracks) — using track 0 as mix, no speaker separation", tag: "SeparatePipeline")
        }

        let micSamples = try await trackExtractor.extractTrack(
            at: isSingleTrack ? 0 : 1, from: m4aPath, targetSampleRate: Float64(sttSampleRate)
        )
        let systemSamples: [Float] = isSingleTrack ? [] : try await trackExtractor.extractTrack(
            at: 2, from: m4aPath, targetSampleRate: Float64(sttSampleRate)
        )

        let micStats = AudioAnalysis.audioStats(micSamples)
        let micDur = String(format: "%.2f", Double(micSamples.count) / Double(sttSampleRate))
        Log.info("Mic track: \(micSamples.count) samples, \(micDur)s, " +
            "RMS=\(String(format: "%.6f", micStats.rms)), peak=\(String(format: "%.6f", micStats.peak))", tag: "SeparatePipeline")

        if !isSingleTrack {
            let systemStats = AudioAnalysis.audioStats(systemSamples)
            let sysDur = String(format: "%.2f", Double(systemSamples.count) / Double(sttSampleRate))
            Log.info("System track: \(systemSamples.count) samples, \(sysDur)s, " +
                "RMS=\(String(format: "%.6f", systemStats.rms)), peak=\(String(format: "%.6f", systemStats.peak))", tag: "SeparatePipeline")
        }

        let micHasAudio = try await TranscriptionUtils.isTranscribable(
            micSamples, sampleRate: sttSampleRate, quietSpeechDetector: vad
        )
        let systemHasAudio = try await TranscriptionUtils.isTranscribable(
            systemSamples, sampleRate: sttSampleRate, quietSpeechDetector: vad
        )

        let micStatus = micHasAudio ? "audio" : "silent/skipped"
        let sysStatus = isSingleTrack ? "N/A" : (systemHasAudio ? "audio" : "silent/skipped")
        Log.info("Extracted tracks: mic=\(micSamples.count) samples (\(micStatus)), " +
            "system=\(systemSamples.count) samples (\(sysStatus))", tag: "SeparatePipeline")

        if let gigaamMLX = speechRecognizer as? GigaAMMLXSpeechRecognizer {
            gigaamMLX.onPercentProgress = { percent in
                onProgress?(.transcribingPercent(percent))
            }
        }
        if let whisperKit = speechRecognizer as? WhisperKitSpeechRecognizer {
            whisperKit.onChunkProgress = { window, total in
                let percent = Int(Double(window) / Double(total) * 100)
                onProgress?(.transcribingPercent(percent))
            }
        }

        // Run STT sequentially — recognizers are stateful, not thread-safe
        let totalTracks = (micHasAudio ? 1 : 0) + (systemHasAudio ? 1 : 0)
        var currentTrack = 0

        var micDropped = 0
        var systemDropped = 0

        let micResult: [TranscriptionWord]
        if micHasAudio {
            currentTrack += 1
            onProgress?(.transcribing(track: currentTrack, of: totalTracks))
            let micCompaction = try await applyVAD(samples: micSamples, sampleRate: sttSampleRate, label: "mic")
            let audioDuration = Double(micCompaction.samples.count) / Double(sttSampleRate)
            Log.info("Transcribing mic track (\(String(format: "%.1f", audioDuration))s)...", tag: "SeparatePipeline")
            let rawMicResult = try await TranscriptionUtils.transcribeWithTimeout(
                recognizer: speechRecognizer, samples: micCompaction.samples, sampleRate: sttSampleRate,
                speechRanges: micCompaction.speechRanges, audioDuration: audioDuration, label: "mic"
            )
            let remappedMic = vad?.remapTimestamps(rawMicResult, map: micCompaction.segmentMap, sampleRate: sttSampleRate)
                ?? rawMicResult
            let cleanedMic = TranscriptCleaner.cleanAndLog(remappedMic, tag: "SeparatePipeline/mic")
            micResult = TranscriptionUtils.filterSilenceHallucinations(
                words: cleanedMic, samples: micSamples, sampleRate: sttSampleRate
            )
            micDropped = cleanedMic.count - micResult.count
        } else {
            micResult = []
        }

        let systemResult: [TranscriptionWord]
        if systemHasAudio {
            currentTrack += 1
            onProgress?(.transcribing(track: currentTrack, of: totalTracks))
            let sysCompaction = try await applyVAD(samples: systemSamples, sampleRate: sttSampleRate, label: "system")
            let audioDuration = Double(sysCompaction.samples.count) / Double(sttSampleRate)
            Log.info("Transcribing system track (\(String(format: "%.1f", audioDuration))s)...", tag: "SeparatePipeline")
            let rawSysResult = try await TranscriptionUtils.transcribeWithTimeout(
                recognizer: speechRecognizer, samples: sysCompaction.samples, sampleRate: sttSampleRate,
                speechRanges: sysCompaction.speechRanges, audioDuration: audioDuration, label: "system"
            )
            let remappedSys = vad?.remapTimestamps(rawSysResult, map: sysCompaction.segmentMap, sampleRate: sttSampleRate)
                ?? rawSysResult
            let cleanedSys = TranscriptCleaner.cleanAndLog(remappedSys, tag: "SeparatePipeline/system")
            systemResult = TranscriptionUtils.filterSilenceHallucinations(
                words: cleanedSys, samples: systemSamples, sampleRate: sttSampleRate
            )
            systemDropped = cleanedSys.count - systemResult.count
        } else {
            systemResult = []
        }

        if micDropped > 0 || systemDropped > 0 {
            Log.info("Silence filter: words below the track's noise floor removed or joined to a neighbour: " +
                "mic=\(micDropped) system=\(systemDropped)", tag: "SeparatePipeline")
        }

        Log.info("STT complete: mic=\(micResult.count) words, system=\(systemResult.count) words", tag: "SeparatePipeline")

        let transcripts = Transcripts(micWords: micResult, systemWords: systemResult, isSingleTrack: isSingleTrack,
                                      micHasAudio: micHasAudio, systemHasAudio: systemHasAudio)
        return (transcripts, DiarizationInput(micSamples: micSamples, systemSamples: systemSamples))
    }

    @preconcurrency
    public func diarizeAndLabel(
        _ transcripts: Transcripts,
        input: DiarizationInput,
        sttSampleRate: Int,
        callTimeline: CallTimelineContext? = nil,
        onProgress: (@Sendable (PipelineProgress) -> Void)? = nil
    ) async throws -> PipelineResult {
        let micResult = transcripts.micWords
        let systemResult = transcripts.systemWords
        let micSamples = input.micSamples
        let systemSamples = input.systemSamples
        let systemHasAudio = transcripts.systemHasAudio

        if transcripts.isSingleTrack {
            return try await processSingleTrack(
                allWords: micResult,
                micSamples: micSamples,
                micHasAudio: transcripts.micHasAudio,
                sttSampleRate: sttSampleRate,
                onProgress: onProgress
            )
        }

        var system = SystemSpeakers()
        if systemHasAudio, !systemResult.isEmpty {
            if let callTimeline, let fromCall = try await speakersFromCall(
                callTimeline, words: systemResult, samples: systemSamples, sampleRate: sttSampleRate, onProgress: onProgress
            ) {
                system = fromCall
            } else if let diarizer = speakerDiarizer {
                system = try await speakersFromDiarizer(
                    diarizer, samples: systemSamples, sampleRate: sttSampleRate, onProgress: onProgress
                )
            }
        }
        let diarizationSegments = system.segments
        let rawEmbeddings = system.embeddings
        let diarization = system.summary

        let systemSpeakerLabels: [String]
        if let labels = system.labels {
            systemSpeakerLabels = labels
        } else if let segments = diarizationSegments, !segments.isEmpty {
            systemSpeakerLabels = SpeakerAttribution.assignSpeakerLabels(
                words: systemResult, diarizationSegments: segments
            )
        } else if diarizationSegments != nil {
            Log.info("Diarizer returned 0 segments — labeling system words as Unknown", tag: "SeparatePipeline")
            systemSpeakerLabels = [String](repeating: "Unknown", count: systemResult.count)
        } else {
            systemSpeakerLabels = [String](repeating: "Unknown", count: systemResult.count)
        }

        let micEcho = MicEchoFilter.filter(
            micWords: micResult, systemWords: systemResult, systemLabels: systemSpeakerLabels
        )
        if micEcho.droppedSegments > 0 {
            Log.info("Mic echo filter: dropped \(micEcho.droppedSegments) mic segments " +
                "(\(micEcho.droppedWords) words) duplicating far-end speech", tag: "SeparatePipeline")
        }
        let micWords = micEcho.micWords

        let (filteredSystemWords, filteredSystemLabels) = TranscriptionUtils.filterEchoOverlap(
            micWords: TranscriptionUtils.isTranscribable(micSamples) ? micWords : [],
            systemWords: systemResult, systemSpeakerLabels: systemSpeakerLabels
        )

        let labeledWords = TranscriptionUtils.labelWords(
            micWords: micWords, systemWords: filteredSystemWords, systemSpeakerLabels: filteredSystemLabels
        )
        let speakers = TranscriptionUtils.collectSpeakers(
            micWords: micWords, systemSpeakerLabels: filteredSystemLabels
        )

        let micDuration = Double(micSamples.count) / Double(sttSampleRate)
        let systemDuration = Double(systemSamples.count) / Double(sttSampleRate)
        let duration = (max(micDuration, systemDuration) * 1000).rounded() / 1000

        let embs = Self.rekeyEmbeddings(rawEmbeddings)
        return PipelineResult(
            labeledWords: labeledWords, speakers: speakers, duration: duration, speakerEmbeddings: embs,
            micEchoSegmentsDropped: micEcho.droppedSegments, diarization: diarization,
            callNames: system.callNames?.filter { speakers.contains($0.key) },
            callVoiceSeconds: system.voiceSeconds?.filter { speakers.contains($0.key) }
        )
    }

    private struct SystemSpeakers {
        var segments: [DiarizationSegment]?
        var embeddings: [String: [Float]]?
        var summary: DiarizationSummary?
        var callNames: [String: String]?
        var labels: [String]?
        var voiceSeconds: [String: Double]?
    }

    private func speakersFromCall(
        _ context: CallTimelineContext,
        words: [TranscriptionWord],
        samples: [Float],
        sampleRate: Int,
        onProgress: (@Sendable (PipelineProgress) -> Void)?
    ) async throws -> SystemSpeakers? {
        let duration = Double(samples.count) / Double(sampleRate)
        guard let plan = CallTimelineAttribution.plan(context: context, systemWords: words, audioDuration: duration)
        else { return nil }
        let coverage = Int((plan.coverage * 100).rounded())
        guard plan.isUsable else {
            Log.info("Call timeline covers \(coverage)% of system words — running diarization instead", tag: "SeparatePipeline")
            return nil
        }
        onProgress?(.diarizing)
        Log.info("Call timeline: \(plan.speakerCount) speakers, clock shift \(Int(plan.shiftMs)) ms, " +
            "\(coverage)% of system words covered, \(plan.uncoveredRegions.count) uncovered stretches to diarize",
            tag: "SeparatePipeline")
        var diarize: CallTimelineAttribution.Diarize?
        if let diarizer = speakerDiarizer {
            diarize = { masked in
                let found = try await speakersFromDiarizer(diarizer, samples: masked, sampleRate: sampleRate, onProgress: nil)
                return CallTimelineAttribution.Diarized(
                    segments: found.segments ?? [], embeddings: found.embeddings, summary: found.summary
                )
            }
        }
        let outcome = try await CallTimelineAttribution.label(
            words: words, plan: plan, samples: samples, sampleRate: sampleRate,
            clusterer: speakerClusterer, diarize: diarize
        )
        return SystemSpeakers(embeddings: outcome.embeddings, summary: outcome.summary,
                              callNames: outcome.callNames, labels: outcome.labels, voiceSeconds: outcome.voiceSeconds)
    }

    private func speakersFromDiarizer(
        _ diarizer: SpeakerDiarizer,
        samples: [Float],
        sampleRate: Int,
        onProgress: (@Sendable (PipelineProgress) -> Void)?
    ) async throws -> SystemSpeakers {
        onProgress?(.diarizing)
        Log.info("Running speaker diarization on system track...", tag: "SeparatePipeline")
        let step = try await DiarizationStep.run(diarizer, samples: samples, sampleRate: sampleRate, tag: "SeparatePipeline")
        var segments = step.segments
        var embeddings: [String: [Float]]?
        Log.info("Diarization complete: \(segments.count) segments", tag: "SeparatePipeline")

        if let clusterer = speakerClusterer, !segments.isEmpty {
            let clusterResult = await clusterer.clusterSpeakers(
                segments: segments, audioSamples: samples, sampleRate: sampleRate,
                windowed: step.summary.windowCount != nil
            )
            segments = clusterResult.segments
            embeddings = clusterResult.speakerEmbeddings
        }
        if let echoFilter, !segments.isEmpty {
            segments = await echoFilter.filterEcho(segments: segments, systemSamples: samples, sampleRate: sampleRate)
        }
        return SystemSpeakers(
            segments: SpeakerAttribution.fillDiarizationGaps(segments), embeddings: embeddings, summary: step.summary
        )
    }

    private func processSingleTrack(
        allWords: [TranscriptionWord],
        micSamples: [Float],
        micHasAudio: Bool,
        sttSampleRate: Int,
        onProgress: (@Sendable (PipelineProgress) -> Void)?
    ) async throws -> PipelineResult {
        var labeledWords: [LabeledWord]
        var speakers: [String]
        var singleTrackEmbeddings: [String: [Float]]?
        var diarization: DiarizationSummary?

        if let diarizer = speakerDiarizer, micHasAudio, !allWords.isEmpty {
            onProgress?(.diarizing)
            Log.info("Running speaker diarization on single track...", tag: "SeparatePipeline")
            let step = try await DiarizationStep.run(
                diarizer, samples: micSamples, sampleRate: sttSampleRate, tag: "SeparatePipeline"
            )
            diarization = step.summary
            var segments = step.segments
            Log.info("Diarization complete: \(segments.count) segments", tag: "SeparatePipeline")

            if let clusterer = speakerClusterer, !segments.isEmpty {
                let clusterResult = await clusterer.clusterSpeakers(
                    segments: segments, audioSamples: micSamples, sampleRate: sttSampleRate,
                    windowed: step.summary.windowCount != nil
                )
                segments = clusterResult.segments
                singleTrackEmbeddings = clusterResult.speakerEmbeddings
            }

            if !segments.isEmpty {
                let diarizedLabels = SpeakerAttribution.assignSpeakerLabels(words: allWords, diarizationSegments: segments)
                labeledWords = zip(allWords, diarizedLabels).map { LabeledWord(word: $0.0, speaker: $0.1) }
                speakers = []
                for lw in labeledWords where !speakers.contains(lw.speaker) { speakers.append(lw.speaker) }
            } else {
                labeledWords = allWords.map { LabeledWord(word: $0, speaker: "Unknown") }
                speakers = allWords.isEmpty ? [] : ["Unknown"]
            }
        } else {
            labeledWords = allWords.map { LabeledWord(word: $0, speaker: "Unknown") }
            speakers = allWords.isEmpty ? [] : ["Unknown"]
        }

        let duration = (Double(micSamples.count) / Double(sttSampleRate) * 1000).rounded() / 1000
        let embs = Self.rekeyEmbeddings(singleTrackEmbeddings)
        return PipelineResult(labeledWords: labeledWords, speakers: speakers, duration: duration, speakerEmbeddings: embs,
                              diarization: diarization)
    }

    private static func rekeyEmbeddings(_ raw: [String: [Float]]?) -> [String: [Float]]? {
        guard let raw, !raw.isEmpty else { return nil }
        var result: [String: [Float]] = [:]
        for (rawId, emb) in raw {
            result[SpeakerAttribution.readableSpeakerId(rawId)] = emb
        }
        return result
    }

    private func applyVAD(
        samples: [Float],
        sampleRate: Int,
        label _: String
    ) async throws -> VoiceActivityDetector.Compaction {
        guard let vad else {
            return VoiceActivityDetector.passthrough(samples: samples, sampleRate: sampleRate)
        }
        return try await vad.filter(samples: samples, sampleRate: sampleRate)
    }
}
