import Foundation

// MARK: - Factory Methods

extension PostRecordingPipeline {
    public static func makeTranscriber(
        config: Config,
        hostVoiceprint: HostVoiceprintManager? = nil
    ) -> Transcriber {
        let pipeline = makePipeline(config: config, hostVoiceprint: hostVoiceprint, diarizer: NemotronSpeakerDiarizer())
        let transcriber = Transcriber(pipeline: pipeline)
        if let vad = pipeline.voiceActivityDetector {
            Task.detached(priority: .userInitiated) {
                do {
                    try await vad.loadModel()
                    Log.info("VAD model loaded", tag: "Pipeline")
                } catch {
                    Log.info("VAD model failed to load: \(error) — VAD will pass audio through unfiltered", tag: "Pipeline")
                }
            }
        }
        return transcriber
    }

    public static func makePipeline(
        config: Config,
        hostVoiceprint: HostVoiceprintManager?,
        diarizer: SpeakerDiarizer?
    ) -> TranscriptionPipeline {
        let recognizer: SpeechRecognizer
        switch config.sttModel {
        case .whisperSmall, .whisperLargeTurbo, .whisperLargeV3:
            guard let modelName = config.sttModel.whisperModelName else {
                fatalError("Whisper model \(config.sttModel) must have a whisperModelName")
            }
            recognizer = WhisperKitSpeechRecognizer(
                model: modelName,
                language: config.sttLanguage
            )
        case .parakeet:
            recognizer = FluidSpeechRecognizer(languageHint: config.sttLanguage)
        case .gigaamV3:
            recognizer = GigaAMMLXSpeechRecognizer()
        }
        let vad: VoiceActivityDetector? = VoiceActivityDetector()

        let echoFilter: EchoFilter? = hostVoiceprint.map { EchoFilter(hostVoiceprint: $0) }

        let speakerClusterer: SpeakerClusterer? = diarizer != nil ? SpeakerClusterer() : nil

        let forcedAligner: ForcedAligner? = config.sttModel.prefersMergedAudio
            ? ForcedAligner(language: config.sttLanguage)
            : nil

        if config.sttModel.prefersMergedAudio {
            return MergedTrackPipeline(
                speechRecognizer: recognizer,
                speakerDiarizer: diarizer,
                forcedAligner: forcedAligner,
                vad: vad,
                echoFilter: echoFilter,
                speakerClusterer: speakerClusterer
            )
        }
        return SeparateTracksPipeline(
            speechRecognizer: recognizer,
            speakerDiarizer: diarizer,
            vad: vad,
            echoFilter: echoFilter,
            speakerClusterer: speakerClusterer
        )
    }

    public static func makeSummarizer(config: Config) -> (Summarizer, MLXSummarizer?) {
        let mlxEngine = MLXSummarizer(modelID: config.summaryModel)
        let engine: SummaryEngine = mlxEngine
        let template = config.summaryPrompt
        let summarizer = Summarizer(
            engine: engine,
            promptTemplate: template,
            customPrompt: config.summaryCustomPrompt,
            summaryLanguage: config.summaryLanguage,
            summaryModel: config.summaryModel,
            saveSummaryDebug: config.saveSummaryDebug
        )
        summarizer.setHostName(config.hostName)
        return (summarizer, mlxEngine)
    }

    public static func make(config: Config, errorReporter: ErrorReporting) -> PostRecordingPipeline {
        let hostVoiceprint: HostVoiceprintManager
        let speakerRegistry: SpeakerRegistry
        if config.workdirOverride != nil {
            let resolved = config.resolvedOutputDirectory
            try? FileManager.default.createDirectory(atPath: resolved, withIntermediateDirectories: true)
            hostVoiceprint = HostVoiceprintManager(storagePath: resolved + "/host_voiceprint.json")
            speakerRegistry = SpeakerRegistry(
                storagePath: resolved + "/speaker_registry.json",
                hostVoiceprintPath: resolved + "/host_voiceprint.json"
            )
        } else {
            hostVoiceprint = HostVoiceprintManager()
            speakerRegistry = SpeakerRegistry()
        }
        let transcriber: Transcriber?
        if config.transcriptionEnabled {
            transcriber = makeTranscriber(config: config, hostVoiceprint: hostVoiceprint)
        } else {
            transcriber = nil
        }
        let summarizer: Summarizer?
        let mlxEngine: MLXSummarizer?
        if config.summaryEnabled {
            let result = makeSummarizer(config: config)
            summarizer = result.0
            mlxEngine = result.1
        } else {
            summarizer = nil
            mlxEngine = nil
        }
        return PostRecordingPipeline(
            transcriber: transcriber,
            summarizer: summarizer,
            mlxEngine: mlxEngine,
            errorReporter: errorReporter,
            hostVoiceprint: hostVoiceprint,
            speakerRegistry: speakerRegistry
        )
    }
}
