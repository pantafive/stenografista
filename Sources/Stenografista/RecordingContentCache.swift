import AppKit

// MARK: - RecordingContentCache

public enum RecordingContentCache {
    // MARK: - Storage

    private static var contentCache: [String: DetailContent] = [:]
    private static var cacheOrder: [String] = []
    private static let cacheMaxEntries = 30

    // MARK: - Cache Key

    static func key(for path: String, tab: Int) -> String {
        "\(path):\(tab)"
    }

    // MARK: - Get / Set

    static func set(_ value: DetailContent, forKey key: String) {
        assert(Thread.isMainThread)
        if contentCache[key] != nil {
            cacheOrder.removeAll { $0 == key }
        } else if contentCache.count >= cacheMaxEntries, let oldest = cacheOrder.first {
            contentCache.removeValue(forKey: oldest)
            cacheOrder.removeFirst()
        }
        contentCache[key] = value
        cacheOrder.append(key)
    }

    static func get(forKey key: String) -> DetailContent? {
        assert(Thread.isMainThread)
        guard let value = contentCache[key] else { return nil }
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        return value
    }

    // MARK: - Invalidation

    static func invalidate(for path: String? = nil) {
        assert(Thread.isMainThread)
        if let path {
            for tab in 0...1 {
                let k = key(for: path, tab: tab)
                contentCache.removeValue(forKey: k)
                cacheOrder.removeAll { $0 == k }
            }
        } else {
            contentCache.removeAll()
            cacheOrder.removeAll()
        }
    }

    // MARK: - Preload

    public static func preload(for mergedPath: String, registry: SpeakerRegistering? = nil, hostName: String? = nil) {
        DispatchQueue.global(qos: .utility).async {
            let summaryPath = PathUtils.summaryPath(for: mergedPath)
            let transcriptPath = PathUtils.transcriptPath(for: mergedPath)
            let metaPath = PathUtils.metaPath(for: mergedPath)
            let fm = FileManager.default

            let metadata = RecordingMetadataStore.load(from: metaPath)
            let speakerInfo = SpeakerNameResolver.resolveWithColors(metadata: metadata, registry: registry, hostName: hostName)
            let speakerNames = speakerInfo?.mapValues(\.displayName)
            let speakerColors = speakerInfo?.compactMapValues(\.color)

            let tab0 = RecordingTabRenderer.renderSummaryTab(
                hasSummary: fm.fileExists(atPath: summaryPath),
                summaryPath: summaryPath,
                terminal: metadata?.processing?.terminal,
                terminalReason: metadata?.processing?.lastReason
            )
            let tab1 = RecordingTabRenderer.renderTranscriptTab(
                hasTranscript: fm.fileExists(atPath: transcriptPath),
                transcriptPath: transcriptPath,
                speakerNames: speakerNames,
                speakerColors: speakerColors
            )

            DispatchQueue.main.async {
                set(tab0, forKey: key(for: mergedPath, tab: 0))
                set(tab1, forKey: key(for: mergedPath, tab: 1))
            }
        }
    }
}

// MARK: - SpeakerNameResolver

enum SpeakerNameResolver {
    struct SpeakerInfo {
        let displayName: String
        let color: String?
        let confidence: Float?
    }

    static func resolve(
        metadata: RecordingMetadata?,
        registry: SpeakerRegistering?,
        hostName: String? = nil
    ) -> [String: String]? {
        let info = resolveWithColors(metadata: metadata, registry: registry, hostName: hostName)
        return info?.mapValues(\.displayName)
    }

    static func resolveWithColors(
        metadata: RecordingMetadata?,
        registry: SpeakerRegistering?,
        hostName: String? = nil
    ) -> [String: SpeakerInfo]? {
        guard let speakers = metadata?.speakers, !speakers.isEmpty else { return nil }

        var result: [String: SpeakerInfo] = [:]

        for (label, meta) in speakers {
            var personName: String?
            var personColor: String?
            var confidence: Float?

            if label == "You" {
                if let name = hostName {
                    personName = name
                }
                personColor = registry?.allSpeakers().first(where: \.isHost)?.color ?? BrandColors.speakerPalette[0]
            }

            if let registry,
               let uuid = meta.registryId,
               let entry = registry.speaker(byId: uuid) {
                if personName == nil, let name = entry.label {
                    personName = name
                }
                if personColor == nil {
                    personColor = entry.color
                }
            }

            if personName == nil, label != "You", let callName = meta.callName {
                personName = callName
            }

            if personName == nil, !meta.noAuto, metadata?.allowsAutomaticNames ?? true, let registry,
               let embedding = meta.embedding,
               let match = registry.matchSpeaker(embedding: embedding) {
                if let name = match.entry.label {
                    personName = name
                    confidence = match.similarity
                }
                if personColor == nil {
                    personColor = match.entry.color
                }
            }

            if let personName {
                let humanized = Summarizer.humanReadableLabel(label)
                result[humanized] = SpeakerInfo(
                    displayName: personName, color: personColor, confidence: confidence
                )
            }
        }

        if result["Host"] == nil, let hostName {
            result["Host"] = SpeakerInfo(
                displayName: hostName,
                color: registry?.allSpeakers().first(where: \.isHost)?.color ?? BrandColors.speakerPalette[0], confidence: nil
            )
        }

        return result.isEmpty ? nil : result
    }
}

// MARK: - RecordingTabRenderer

enum RecordingTabRenderer {
    static func renderSummaryTab(
        hasSummary: Bool, summaryPath: String,
        pipelineProcessingThis: Bool = false,
        pipelineQueuedThis: Bool = false,
        terminal: RecordingMetadata.ProcessingStatus.Terminal? = nil,
        terminalReason: String? = nil,
        waitingForMemory: Bool = false,
        pendingMessage: String? = nil,
        summaryOffMessage: String? = nil
    ) -> DetailContent {
        guard hasSummary else {
            if terminal == nil, let pendingMessage {
                return emptyState(pendingMessage)
            }
            if let summaryOffMessage, terminal != .noSpeech {
                return emptyState(summaryOffMessage)
            }
            switch terminal {
            case .noSpeech:
                return emptyState(terminalReason ?? "No speech detected in this recording.")
            case .failed:
                return emptyState((terminalReason ?? "Summarization failed.")
                    + "\nChoose Summarize Again\u{2026} in Info to retry, or pick a smaller model in Settings.")
            case .none:
                break
            }
            if pipelineProcessingThis {
                return emptyState("Processing in progress\u{2026}\nSummary will appear when ready.")
            }
            if pipelineQueuedThis || waitingForMemory {
                return emptyState("Waiting for memory.\nWill summarize automatically when memory frees.")
            }
            return emptyState("No summary available.\nChoose Summarize Again\u{2026} in Info to generate one.")
        }
        guard let raw = try? String(contentsOfFile: summaryPath, encoding: .utf8) else {
            return emptyState("Failed to load summary.")
        }
        return DetailText.summary(raw)
    }

    static func renderTranscriptTab(
        hasTranscript: Bool, transcriptPath: String,
        speakerNames: [String: String]? = nil,
        speakerColors: [String: String]? = nil,
        pipelineProcessingThis: Bool = false,
        pendingMessage: String? = nil
    ) -> DetailContent {
        guard hasTranscript else {
            if let pendingMessage { return emptyState(pendingMessage) }
            return emptyState(pipelineProcessingThis ? "Processing in progress\u{2026}" : "No transcript yet.")
        }
        guard let result = try? SRTParser.parse(contentsOf: transcriptPath) else {
            return emptyState("Failed to parse transcript.")
        }
        return DetailText.transcript(result.segments, names: speakerNames, colors: speakerColors)
    }

    enum QueueReason { case otherWork, call, none }

    static func pendingMessage(
        for state: RecordingCellView.PipelineState, progress: PipelineProgress?,
        queueReason: QueueReason, hasTranscript: Bool = false
    ) -> String? {
        switch state {
        case .recording, .merging:
            return RecordingCellView.statusText(for: state)
        case .queuedTranscription:
            switch queueReason {
            case .otherWork: return "Waiting to transcribe.\nStarts when the current task finishes."
            case .call: return "Waiting to transcribe.\nStarts after the call ends."
            case .none: return "Waiting to transcribe.\nStarts in a moment."
            }
        case .transcribing:
            return ["Transcribing\u{2026}", progressLine(progress)].compactMap { $0 }.joined(separator: "\n")
        case .summarizing:
            return ["Summarizing\u{2026}", progressLine(progress)].compactMap { $0 }.joined(separator: "\n")
        case .waitingForMemory:
            return "Waiting: other apps are using memory.\nStarts automatically when they use less."
        case .cancelled:
            return hasTranscript
                ? "Skipped.\nClick Process to summarize this recording."
                : "Skipped.\nClick Process to transcribe and summarize this recording."
        case .queuedSummary, .done, .failed, .noSpeech, .none:
            return nil
        }
    }

    static func progressLine(_ progress: PipelineProgress?) -> String? {
        switch progress {
        case .none, .transcribing, .summarizing:
            return nil
        case let .transcribingChunk(chunk, total):
            return total > 0 ? "\(max(0, chunk - 1) * 100 / total)% done" : nil
        case let .transcribingPercent(percent):
            return "\(percent)% done"
        case let .summarizingChunk(chunk, total):
            return "Part \(chunk) of \(total)"
        case let .some(progress):
            return progress.compactText
        }
    }

    static func summaryOffMessage(summariesOff: Bool, autoSummary: Bool) -> String? {
        if summariesOff { return "Summaries are turned off.\nTurn them on in Settings \u{2192} Recognition." }
        if !autoSummary {
            return "Summaries were off when this was recorded.\nChoose Summarize Again\u{2026} in Info to write one."
        }
        return nil
    }

    static func emptyState(_ text: String) -> DetailContent {
        DetailText.message(text)
    }
}
