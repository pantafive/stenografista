import Foundation
import os

public struct MergedTrackPipeline: TranscriptionPipeline {
    private static let logger = Logger(subsystem: "dev.pantafive.stenografista", category: "MergedTrackPipeline")
    private let speechRecognizer: SpeechRecognizer
    private let speakerDiarizer: SpeakerDiarizer?
    private let wordAligner: ForcedAligner?
    private let vad: VoiceActivityDetector?
    private let echoFilter: EchoFilter?
    private let speakerClusterer: SpeakerClusterer?

    public static let defaultMicEnergyThreshold: Float = 0.01

    private let micEnergyThreshold: Float

    public var recognizers: [SpeechRecognizer] { [speechRecognizer] }
    public var diarizer: SpeakerDiarizer? { speakerDiarizer }
    public var forcedAligner: ForcedAligner? { wordAligner }
    public var voiceActivityDetector: VoiceActivityDetector? { vad }

    public init(
        speechRecognizer: SpeechRecognizer,
        speakerDiarizer: SpeakerDiarizer? = nil,
        forcedAligner: ForcedAligner? = nil,
        micEnergyThreshold: Float = Self.defaultMicEnergyThreshold,
        vad: VoiceActivityDetector? = nil,
        echoFilter: EchoFilter? = nil,
        speakerClusterer: SpeakerClusterer? = nil
    ) {
        self.speechRecognizer = speechRecognizer
        self.speakerDiarizer = speakerDiarizer
        self.wordAligner = forcedAligner
        self.micEnergyThreshold = micEnergyThreshold
        self.vad = vad
        self.echoFilter = echoFilter
        self.speakerClusterer = speakerClusterer
    }

    public struct Attribution: Codable, Sendable {
        public let labeledWords: [LabeledWord]
        public let speakers: [String]
        public let wordAttributions: [WordAttribution]
        public let isSingleTrack: Bool
        public let originalAudioDuration: Double
        public let timestampsAligned: Bool
    }

    public struct DiarizationInput: Sendable {
        public let mixSamples: [Float]
        public let systemSamples: [Float]

        public init(mixSamples: [Float], systemSamples: [Float]) {
            self.mixSamples = mixSamples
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
        let (attribution, input) = try await transcribeAndAttribute(
            m4aPath: m4aPath, trackExtractor: trackExtractor, sttSampleRate: sttSampleRate, onProgress: onProgress
        )
        return try await diarizeAndLabel(
            attribution, input: input, sttSampleRate: sttSampleRate,
            callTimeline: CallTimelineContext.load(forRecording: m4aPath), onProgress: onProgress
        )
    }

    @preconcurrency
    public func transcribeAndAttribute(
        m4aPath: String,
        trackExtractor: TrackExtracting,
        sttSampleRate: Int,
        onProgress: (@Sendable (PipelineProgress) -> Void)? = nil
    ) async throws -> (Attribution, DiarizationInput) {
        onProgress?(.extractingAudio)
        let trackCount = try await trackExtractor.audioTrackCount(from: m4aPath)
        let isSingleTrack = trackCount < 2

        if isSingleTrack {
            Log.info("Single-track file detected (\(trackCount) tracks) — skipping speaker attribution", tag: "MergedPipeline")
        }

        let mixSamples = try await trackExtractor.extractTrack(
            at: 0, from: m4aPath, targetSampleRate: Float64(sttSampleRate)
        )
        let micSamples: [Float] = isSingleTrack ? [] : try await trackExtractor.extractTrack(
            at: 1, from: m4aPath, targetSampleRate: Float64(sttSampleRate)
        )
        let systemSamples: [Float] = trackCount >= 3 ? try await trackExtractor.extractTrack(
            at: 2, from: m4aPath, targetSampleRate: Float64(sttSampleRate)
        ) : []

        let mixStats = AudioAnalysis.audioStats(mixSamples)
        let micStats = AudioAnalysis.audioStats(micSamples)
        Log.info("Mix track: \(mixSamples.count) samples, " +
            "RMS=\(String(format: "%.6f", mixStats.rms)), peak=\(String(format: "%.6f", mixStats.peak))", tag: "MergedPipeline")
        Log.info("Mic track (VAD): \(micSamples.count) samples, " +
            "RMS=\(String(format: "%.6f", micStats.rms)), peak=\(String(format: "%.6f", micStats.peak))", tag: "MergedPipeline")

        let input = DiarizationInput(mixSamples: mixSamples, systemSamples: systemSamples)
        let originalAudioDuration = Double(mixSamples.count) / Double(sttSampleRate)
        guard TranscriptionUtils.isTranscribable(mixSamples) else {
            Log.info("Mix track silent/too short — no transcription", tag: "MergedPipeline")
            let empty = Attribution(labeledWords: [], speakers: [], wordAttributions: [], isSingleTrack: isSingleTrack,
                                    originalAudioDuration: originalAudioDuration, timestampsAligned: false)
            return (empty, input)
        }

        if let whisperKit = speechRecognizer as? WhisperKitSpeechRecognizer {
            whisperKit.onChunkProgress = { window, total in
                let percent = Int(Double(window) / Double(total) * 100)
                onProgress?(.transcribingPercent(percent))
            }
        }
        if let gigaamMLX = speechRecognizer as? GigaAMMLXSpeechRecognizer {
            gigaamMLX.onPercentProgress = { percent in
                onProgress?(.transcribingPercent(percent))
            }
        }

        let mix = try await applyVAD(samples: mixSamples, sampleRate: sttSampleRate, label: "mix")

        onProgress?(.transcribing(track: 1, of: 1))
        let audioDuration = Double(mix.samples.count) / Double(sttSampleRate)
        Log.info("Transcribing mix track (\(String(format: "%.1f", audioDuration))s)...", tag: "MergedPipeline")
        let rawWords = try await TranscriptionUtils.transcribeWithTimeout(
            recognizer: speechRecognizer, samples: mix.samples, sampleRate: sttSampleRate,
            speechRanges: mix.speechRanges, audioDuration: audioDuration, label: "mix"
        )
        let remappedWords = vad?.remapTimestamps(rawWords, map: mix.segmentMap, sampleRate: sttSampleRate) ?? rawWords
        var words = TranscriptCleaner.cleanAndLog(remappedWords, tag: "MergedPipeline")
        Log.info("STT complete: \(words.count) words", tag: "MergedPipeline")

        let detectedLanguage = (speechRecognizer as? WhisperKitSpeechRecognizer)?.detectedLanguage

        speechRecognizer.unloadModels()
        Log.info("Unloaded speech recognizer to free GPU memory before alignment", tag: "MergedPipeline")

        var timestampsAligned = false
        if let aligner = wordAligner, aligner.isLoaded, !words.isEmpty {
            if MemoryPressureGuard.isSufficient(for: "forced alignment") {
                onProgress?(.aligningWords)
                Log.info("Running forced alignment on \(words.count) words...", tag: "MergedPipeline")
                do {
                    words = try aligner.align(
                        words: words,
                        audioSamples: mixSamples,
                        sttSampleRate: sttSampleRate,
                        detectedLanguage: detectedLanguage
                    )
                    timestampsAligned = true
                    Log.info("Forced alignment complete: \(words.count) words", tag: "MergedPipeline")
                } catch {
                    Log.info("Forced alignment failed, keeping original timestamps: \(error)", tag: "MergedPipeline")
                }
            } else {
                Log.info("Skipping forced alignment — low memory, keeping Whisper timestamps", tag: "MergedPipeline")
            }
            aligner.unloadModels()
            Log.info("Unloaded forced aligner to free memory", tag: "MergedPipeline")
        }

        let micHasAudio = AudioAnalysis.hasAudio(micSamples)
        var labeledWords: [LabeledWord]
        var speakers: [String]
        var wordAttributions: [WordAttribution] = []

        if micHasAudio, !micSamples.isEmpty {
            let attribution = attributeSpeakers(
                words: words, micSamples: micSamples, systemSamples: systemSamples,
                sampleRate: sttSampleRate
            )
            labeledWords = attribution.0
            wordAttributions = attribution.1
            let hasYou = labeledWords.contains { $0.speaker == "You" }
            let themLabels = labeledWords.filter { $0.speaker != "You" }.map { $0.speaker }
            speakers = []
            if hasYou { speakers.append("You") }
            for label in themLabels where !speakers.contains(label) {
                speakers.append(label)
            }
        } else {
            labeledWords = words.map { LabeledWord(word: $0, speaker: "Unknown") }
            speakers = labeledWords.isEmpty ? [] : ["Unknown"]
        }

        let silent = wordAttributions.map { $0.reason == "both_silent" }
        if silent.contains(true) {
            let beforeFilter = labeledWords.count
            labeledWords = Self.withoutSilentWords(labeledWords, silent: silent)
            wordAttributions = zip(wordAttributions, silent).filter { !$0.1 }.map(\.0)
            Log.info(
                "Silence filter: \(beforeFilter - labeledWords.count) words in silent regions removed or joined to the next one",
                tag: "MergedPipeline"
            )
        }

        let attributed = Attribution(
            labeledWords: labeledWords, speakers: speakers, wordAttributions: wordAttributions,
            isSingleTrack: isSingleTrack, originalAudioDuration: originalAudioDuration,
            timestampsAligned: timestampsAligned
        )
        return (attributed, input)
    }

    @preconcurrency
    public func diarizeAndLabel(
        _ attribution: Attribution,
        input: DiarizationInput,
        sttSampleRate: Int,
        callTimeline: CallTimelineContext? = nil,
        onProgress: (@Sendable (PipelineProgress) -> Void)? = nil
    ) async throws -> PipelineResult {
        var labeledWords = attribution.labeledWords
        var speakers = attribution.speakers
        let wordAttributions = attribution.wordAttributions
        let originalAudioDuration = attribution.originalAudioDuration

        if let callTimeline, !attribution.isSingleTrack, let result = try await labelFromCall(
            callTimeline, attribution: attribution, systemSamples: input.systemSamples,
            sttSampleRate: sttSampleRate, onProgress: onProgress
        ) {
            return result
        }

        if let diarizer = speakerDiarizer {
            if let result = try await runDiarization(
                diarizer: diarizer,
                labeledWords: labeledWords,
                wordAttributions: wordAttributions,
                mixSamples: input.mixSamples,
                systemSamples: input.systemSamples,
                isSingleTrack: attribution.isSingleTrack,
                originalAudioDuration: originalAudioDuration,
                sttSampleRate: sttSampleRate,
                onProgress: onProgress
            ) {
                return result
            }
        }

        labeledWords = labeledWords.map { lw in
            lw.speaker == "Them" ? LabeledWord(word: lw.word, speaker: "Unknown") : lw
        }
        speakers = speakers.map { $0 == "Them" ? "Unknown" : $0 }

        let duration = (originalAudioDuration * 1000).rounded() / 1000
        let debugReport = wordAttributions.isEmpty ? nil : AttributionDebugReport(
            noiseFloor: 0.002, micEnergyThreshold: micEnergyThreshold,
            wordAttributions: wordAttributions, diarizeRemappings: [], echoFilterDecisions: []
        )
        return PipelineResult(labeledWords: labeledWords, speakers: speakers, duration: duration,
                              attributionDebug: debugReport)
    }

    private func labelFromCall(
        _ context: CallTimelineContext,
        attribution: Attribution,
        systemSamples: [Float],
        sttSampleRate: Int,
        onProgress: (@Sendable (PipelineProgress) -> Void)?
    ) async throws -> PipelineResult? {
        let themWords = attribution.labeledWords.filter { $0.speaker == "Them" }.map(\.word)
        guard TranscriptionUtils.isTranscribable(systemSamples), !themWords.isEmpty,
              let plan = CallTimelineAttribution.plan(
                  context: context, systemWords: themWords,
                  audioDuration: Double(systemSamples.count) / Double(sttSampleRate)
              ) else { return nil }
        let coverage = Int((plan.coverage * 100).rounded())
        guard plan.isUsable else {
            Log.info("Call timeline covers \(coverage)% of remote words — running diarization instead", tag: "MergedPipeline")
            return nil
        }
        onProgress?(.diarizing)
        Log.info("Call timeline: \(plan.speakerCount) speakers, clock shift \(Int(plan.shiftMs)) ms, " +
            "\(coverage)% of remote words covered, \(plan.uncoveredRegions.count) uncovered stretches to diarize",
            tag: "MergedPipeline")
        var diarize: CallTimelineAttribution.Diarize?
        if let diarizer = speakerDiarizer {
            diarize = { masked in
                let found = try await diarizedSegments(
                    diarizer: diarizer, samples: masked, isSingleTrack: false, sttSampleRate: sttSampleRate
                )
                return CallTimelineAttribution.Diarized(
                    segments: found.segments, embeddings: found.embeddings, summary: found.summary
                )
            }
        }
        let outcome = try await CallTimelineAttribution.label(
            words: themWords, plan: plan, samples: systemSamples, sampleRate: sttSampleRate,
            clusterer: speakerClusterer, diarize: diarize
        )
        let result = buildDiarizedResult(
            labeledWords: attribution.labeledWords, diarizedLabels: outcome.labels, isSingleTrack: false,
            originalAudioDuration: attribution.originalAudioDuration, rawEmbeddings: outcome.embeddings,
            wordAttributions: attribution.wordAttributions, diarization: outcome.summary
        )
        return PipelineResult(
            labeledWords: result.labeledWords, speakers: result.speakers, duration: result.duration,
            speakerEmbeddings: result.speakerEmbeddings, attributionDebug: result.attributionDebug,
            diarization: result.diarization, callNames: outcome.callNames.filter { result.speakers.contains($0.key) },
            callVoiceSeconds: outcome.voiceSeconds.filter { result.speakers.contains($0.key) }
        )
    }

    // Threading debug data through diarization adds a parameter beyond the default limit
    // swiftlint:disable:next function_parameter_count
    private func runDiarization(
        diarizer: SpeakerDiarizer,
        labeledWords: [LabeledWord],
        wordAttributions: [WordAttribution],
        mixSamples: [Float],
        systemSamples: [Float],
        isSingleTrack: Bool,
        originalAudioDuration: Double,
        sttSampleRate: Int,
        onProgress: (@Sendable (PipelineProgress) -> Void)?
    ) async throws -> PipelineResult? {
        let diarizeSamples = isSingleTrack ? mixSamples : systemSamples
        let diarizeWords = isSingleTrack
            ? labeledWords.map { $0.word }
            : labeledWords.filter { $0.speaker == "Them" }.map { $0.word }

        guard TranscriptionUtils.isTranscribable(diarizeSamples), !diarizeWords.isEmpty else { return nil }

        onProgress?(.diarizing)
        let found = try await diarizedSegments(
            diarizer: diarizer, samples: diarizeSamples, isSingleTrack: isSingleTrack, sttSampleRate: sttSampleRate
        )
        let diarizedLabels = assignDiarizedLabels(
            segments: found.segments, diarizeWords: diarizeWords,
            allowSingleSpeakerShortcut: !isSingleTrack && found.summary.windowCount == nil
        )
        return buildDiarizedResult(
            labeledWords: labeledWords,
            diarizedLabels: diarizedLabels,
            isSingleTrack: isSingleTrack,
            originalAudioDuration: originalAudioDuration,
            rawEmbeddings: found.embeddings,
            wordAttributions: wordAttributions,
            echoFilterDecisions: found.echoDebug,
            diarization: found.summary
        )
    }

    private func diarizedSegments(
        diarizer: SpeakerDiarizer,
        samples diarizeSamples: [Float],
        isSingleTrack: Bool,
        sttSampleRate: Int
    ) async throws -> (segments: [DiarizationSegment], embeddings: [String: [Float]]?,
                       echoDebug: [EchoFilterDecision], summary: DiarizationSummary) {
        let trackLabel = isSingleTrack ? "single" : "system"
        Log.info("Running diarization on \(trackLabel) track for speaker IDs...", tag: "MergedPipeline")
        let step = try await DiarizationStep.run(
            diarizer, samples: diarizeSamples, sampleRate: sttSampleRate, tag: "MergedPipeline"
        )
        var segments = step.segments

        var rawEmbeddings: [String: [Float]]?
        if let clusterer = speakerClusterer, !segments.isEmpty {
            let clusterResult = await clusterer.clusterSpeakers(
                segments: segments, audioSamples: diarizeSamples, sampleRate: sttSampleRate,
                windowed: step.summary.windowCount != nil
            )
            segments = clusterResult.segments
            rawEmbeddings = clusterResult.speakerEmbeddings
        }

        var echoDebug: [EchoFilterDecision] = []
        if !isSingleTrack, let echoFilter, !segments.isEmpty {
            let preEchoSegments = segments
            segments = await echoFilter.filterEcho(
                segments: segments, systemSamples: diarizeSamples, sampleRate: sttSampleRate
            )
            let keptIds = Set(segments.map { "\($0.speakerId)-\($0.startTime)-\($0.endTime)" })
            for seg in preEchoSegments {
                let kept = keptIds.contains("\(seg.speakerId)-\(seg.startTime)-\(seg.endTime)")
                echoDebug.append(EchoFilterDecision(
                    speaker: SpeakerAttribution.readableSpeakerId(seg.speakerId),
                    startTime: seg.startTime, endTime: seg.endTime,
                    similarity: nil, removed: !kept
                ))
            }
        }

        if !isSingleTrack {
            segments = SpeakerAttribution.fillDiarizationGaps(segments)
        }
        return (segments, rawEmbeddings, echoDebug, step.summary)
    }

    private func assignDiarizedLabels(
        segments: [DiarizationSegment],
        diarizeWords: [TranscriptionWord],
        allowSingleSpeakerShortcut: Bool
    ) -> [String] {
        let uniqueSpeakers = Set(segments.map { $0.speakerId })
        if uniqueSpeakers.count == 1, allowSingleSpeakerShortcut, let speakerId = uniqueSpeakers.first {
            let label = SpeakerAttribution.readableSpeakerId(speakerId)
            Log.info("Single-speaker shortcut: 1 unique speaker (\(speakerId)) in " +
                "\(segments.count) segments — labeling all \(diarizeWords.count) words as \(label)",
                tag: "MergedPipeline")
            return [String](repeating: label, count: diarizeWords.count)
        }
        if !segments.isEmpty {
            return SpeakerAttribution.assignSpeakerLabels(words: diarizeWords, diarizationSegments: segments)
        }
        Log.info("Diarizer returned 0 segments — labeling words as Unknown", tag: "MergedPipeline")
        return [String](repeating: "Unknown", count: diarizeWords.count)
    }

    private func buildDiarizedResult(
        labeledWords: [LabeledWord],
        diarizedLabels: [String],
        isSingleTrack: Bool,
        originalAudioDuration: Double,
        rawEmbeddings: [String: [Float]]?,
        wordAttributions: [WordAttribution] = [],
        echoFilterDecisions: [EchoFilterDecision] = [],
        diarization: DiarizationSummary? = nil
    ) -> PipelineResult {
        let duration = (originalAudioDuration * 1000).rounded() / 1000
        let embs = Self.rekeyEmbeddings(rawEmbeddings)

        if isSingleTrack {
            let relabeled = zip(labeledWords, diarizedLabels).map { lw, label in LabeledWord(word: lw.word, speaker: label) }
            var speakers: [String] = []
            for lw in relabeled where !speakers.contains(lw.speaker) { speakers.append(lw.speaker) }
            return PipelineResult(labeledWords: relabeled, speakers: speakers, duration: duration, speakerEmbeddings: embs,
                                  diarization: diarization)
        }

        var diarizedIdx = 0
        var remappings: [DiarizeRemapping] = []
        let relabeled = labeledWords.map { lw -> LabeledWord in
            if lw.speaker == "Them", diarizedIdx < diarizedLabels.count {
                let newLabel = diarizedLabels[diarizedIdx]
                remappings.append(DiarizeRemapping(
                    word: lw.word.text, startTime: lw.word.startTime,
                    fromLabel: "Them", toLabel: newLabel, diarizeIndex: diarizedIdx
                ))
                diarizedIdx += 1
                return LabeledWord(word: lw.word, speaker: newLabel)
            }
            return lw
        }
        var speakers: [String] = []
        let hasYou = relabeled.contains { $0.speaker == "You" }
        if hasYou { speakers.append("You") }
        for lw in relabeled where lw.speaker != "You" && !speakers.contains(lw.speaker) {
            speakers.append(lw.speaker)
        }

        let debugReport = wordAttributions.isEmpty ? nil : AttributionDebugReport(
            noiseFloor: 0.002, micEnergyThreshold: micEnergyThreshold,
            wordAttributions: wordAttributions,
            diarizeRemappings: remappings,
            echoFilterDecisions: echoFilterDecisions
        )
        return PipelineResult(labeledWords: relabeled, speakers: speakers, duration: duration,
                              speakerEmbeddings: embs, attributionDebug: debugReport, diarization: diarization)
    }

    private static func rekeyEmbeddings(_ raw: [String: [Float]]?) -> [String: [Float]]? {
        guard let raw, !raw.isEmpty else { return nil }
        var result: [String: [Float]] = [:]
        for (rawId, emb) in raw {
            result[SpeakerAttribution.readableSpeakerId(rawId)] = emb
        }
        return result
    }

    private static func withoutSilentWords(_ labeledWords: [LabeledWord], silent: [Bool]) -> [LabeledWord] {
        let longestShiftIntoPause = 0.5
        var kept: [LabeledWord] = []
        var phraseLostItsStart = false
        for (index, labeled) in labeledWords.enumerated() {
            let word = labeled.word
            if silent[index] {
                phraseLostItsStart = phraseLostItsStart || word.attachment == .afterMark
                continue
            }
            var beginning = ""
            if index > 0, silent[index - 1], word.attachment != .afterMark {
                let previous = labeledWords[index - 1].word
                if (0..<longestShiftIntoPause).contains(word.startTime - previous.startTime),
                   isStartOfUnfinishedSentence(previous, after: index > 1 ? labeledWords[index - 2].word : nil) {
                    beginning = previous.text + WordSpacing.separator(after: previous.text, before: word)
                }
            }
            kept.append(LabeledWord(
                word: TranscriptionWord(
                    text: beginning + word.text, startTime: word.startTime, endTime: word.endTime, confidence: word.confidence,
                    attachment: phraseLostItsStart ? .afterMark : word.attachment
                ),
                speaker: labeled.speaker
            ))
            phraseLostItsStart = false
        }
        return kept
    }

    private static func isStartOfUnfinishedSentence(_ word: TranscriptionWord, after previous: TranscriptionWord?) -> Bool {
        func endsSentence(_ word: TranscriptionWord) -> Bool {
            word.text.last.map { ".!?…。！？".contains($0) } ?? false
        }
        if endsSentence(word) { return false }
        if word.attachment == .afterMark { return true }
        let startsWithSmallLetter = word.attachment == nil && word.text.first?.isLowercase == true
        return (previous.map(endsSentence) ?? true) && !startsWithSmallLetter
    }

    func attributeSpeakers(
        words: [TranscriptionWord],
        micSamples: [Float],
        systemSamples: [Float],
        sampleRate: Int
    ) -> ([LabeledWord], [WordAttribution]) {
        let hasSystemTrack = !systemSamples.isEmpty && AudioAnalysis.hasAudio(systemSamples)

        let micNoiseFloor = Self.computeNoiseFloor(micSamples, sampleRate: sampleRate)
        let sysNoiseFloor = hasSystemTrack
            ? Self.computeNoiseFloor(systemSamples, sampleRate: sampleRate)
            : Float(0.002)
        Log.info(
            "Attribution noise floors: mic=\(String(format: "%.4f", micNoiseFloor)) " +
            "sys=\(String(format: "%.4f", sysNoiseFloor))",
            tag: "MergedPipeline"
        )

        var labeledWords: [LabeledWord] = []
        var debugEntries: [WordAttribution] = []
        labeledWords.reserveCapacity(words.count)
        debugEntries.reserveCapacity(words.count)

        let effectiveTimes = Self.computeEffectiveTimes(words)

        for (wordIdx, word) in words.enumerated() {
            let (effectiveStart, effectiveEnd) = effectiveTimes[wordIdx]

            let micRMS = AudioAnalysis.rmsEnergy(
                micSamples, sampleRate: sampleRate,
                startTime: effectiveStart, endTime: effectiveEnd
            )

            guard hasSystemTrack else {
                let speaker = micRMS > micEnergyThreshold ? "You" : "Them"
                let reason = micRMS > micEnergyThreshold ? "mic_only" : "mic_below_threshold"
                labeledWords.append(LabeledWord(word: word, speaker: speaker))
                debugEntries.append(WordAttribution(
                    word: word.text, startTime: effectiveStart, endTime: effectiveEnd,
                    micRMS: micRMS, sysRMS: 0, micActive: micRMS > micNoiseFloor, sysActive: false,
                    decision: speaker, reason: reason
                ))
                continue
            }

            let sysRMS = AudioAnalysis.rmsEnergy(
                systemSamples, sampleRate: sampleRate,
                startTime: effectiveStart, endTime: effectiveEnd
            )

            let micActive = micRMS > micNoiseFloor
            let sysActive = sysRMS > sysNoiseFloor

            let speaker: String
            let reason: String
            if micActive, !sysActive {
                speaker = "You"
                reason = "mic_only"
            } else if !micActive, sysActive {
                speaker = "Them"
                reason = "sys_only"
            } else if micActive, sysActive {
                let ratio = micRMS / max(sysRMS, 1e-10)
                if ratio >= 1.5 {
                    speaker = "You"
                    reason = "both_mic_wins"
                } else if ratio <= 1.0 / 1.5 {
                    speaker = "Them"
                    reason = "both_sys_wins"
                } else {
                    speaker = labeledWords.last?.speaker ?? "You"
                    reason = "both_momentum"
                }
            } else {
                speaker = labeledWords.last?.speaker ?? "Them"
                reason = "both_silent"
            }

            labeledWords.append(LabeledWord(word: word, speaker: speaker))
            debugEntries.append(WordAttribution(
                word: word.text, startTime: effectiveStart, endTime: effectiveEnd,
                micRMS: micRMS, sysRMS: sysRMS, micActive: micActive, sysActive: sysActive,
                decision: speaker, reason: reason
            ))
        }

        return (labeledWords, debugEntries)
    }

    private static func computeEffectiveTimes(
        _ words: [TranscriptionWord]
    ) -> [(start: Double, end: Double)] {
        let n = words.count
        guard n > 0 else { return [] }

        var result = words.map { word -> (start: Double, end: Double) in
            if word.startTime == word.endTime {
                return (max(0, word.startTime - 0.04), word.startTime + 0.04)
            }
            return (word.startTime, word.endTime)
        }

        var clusterCount = 0
        var interpolatedWords = 0
        var largestCluster = 0
        var i = 0
        while i < n {
            guard words[i].startTime == words[i].endTime else {
                i += 1
                continue
            }

            let clusterStart = i
            let refTime = words[i].startTime
            var j = i + 1
            while j < n,
                  words[j].startTime == words[j].endTime,
                  abs(words[j].startTime - refTime) < 0.5 {
                j += 1
            }
            let clusterEnd = j
            let clusterSize = clusterEnd - clusterStart

            guard clusterSize >= 3 else {
                i = j
                continue
            }

            let anchorStart: Double
            if clusterStart > 0 {
                anchorStart = words[clusterStart - 1].endTime
            } else {
                anchorStart = max(0, refTime - 1.0)
            }

            let anchorEnd: Double
            if clusterEnd < n {
                anchorEnd = words[clusterEnd].startTime
            } else {
                anchorEnd = refTime + 1.0
            }

            let span = anchorEnd - anchorStart
            guard span > 0.1 else {
                i = j
                continue
            }

            let charLengths = (clusterStart..<clusterEnd).map { max(1, words[$0].text.count) }
            let totalChars = charLengths.reduce(0, +)

            var cursor = anchorStart
            for k in clusterStart..<clusterEnd {
                let fraction = Double(charLengths[k - clusterStart]) / Double(totalChars)
                let wordDuration = span * fraction
                result[k] = (cursor, cursor + wordDuration)
                cursor += wordDuration
            }

            clusterCount += 1
            interpolatedWords += clusterSize
            largestCluster = max(largestCluster, clusterSize)

            i = j
        }

        if clusterCount > 0 {
            Log.info(
                "Effective timestamps: \(clusterCount) clusters, \(interpolatedWords) words interpolated, largest=\(largestCluster)",
                tag: "MergedPipeline"
            )
        }

        return result
    }

    private static func computeNoiseFloor(
        _ samples: [Float], sampleRate: Int, frameDuration: Double = 0.1
    ) -> Float {
        guard !samples.isEmpty else { return 0.002 }
        let frameSize = Int(Double(sampleRate) * frameDuration)
        guard frameSize > 0 else { return 0.002 }

        var frameRMSValues: [Float] = []
        frameRMSValues.reserveCapacity(samples.count / frameSize + 1)

        var offset = 0
        while offset + frameSize <= samples.count {
            var sumSq: Float = 0
            for i in offset..<(offset + frameSize) {
                sumSq += samples[i] * samples[i]
            }
            frameRMSValues.append(sqrt(sumSq / Float(frameSize)))
            offset += frameSize
        }

        guard !frameRMSValues.isEmpty else { return 0.002 }
        frameRMSValues.sort()

        let idx = max(0, min(frameRMSValues.count - 1, frameRMSValues.count / 10))
        return max(0.001, frameRMSValues[idx])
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
