import Foundation

public enum STTModel: String, CaseIterable {
    case whisperSmall = "whisper-small"
    case whisperLargeTurbo = "whisper-large-turbo"
    case whisperLargeV3 = "whisper-large-v3"
    case parakeet
    case gigaam = "gigaam-multilingual-v2"

    /// Reads a model from settings or recording metadata, where earlier versions stored the GigaAM v3 choice.
    public init?(storedValue: String, physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) {
        guard storedValue == Self.retiredGigaAM else {
            self.init(rawValue: storedValue)
            return
        }
        self = Self.gigaAMReplacement(physicalMemory: physicalMemory)
    }

    static let retiredGigaAM = "gigaam-v3"

    /// GigaAM Multilingual v2 peaks at 5.4–7.2 GB while transcribing; smaller Macs move to Parakeet.
    static let gigaAMMinimumPhysicalMemory: UInt64 = 16 << 30

    static func gigaAMReplacement(physicalMemory: UInt64) -> Self {
        physicalMemory >= gigaAMMinimumPhysicalMemory ? .gigaam : .parakeet
    }

    public func runs(onPhysicalMemory physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Bool {
        self != .gigaam || physicalMemory >= Self.gigaAMMinimumPhysicalMemory
    }

    /// Why this Mac cannot run the model, nil when it can.
    public func unsupportedReason(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> String? {
        runs(onPhysicalMemory: physicalMemory) ? nil : "\(displayName) needs a Mac with at least 16 GB of memory."
    }

    /// The display name of a model a recording was transcribed with, including models no longer offered.
    public static func displayName(stored: String) -> String {
        if stored == retiredGigaAM { return "GigaAM v3" }
        return Self(rawValue: stored)?.displayName ?? stored
    }

    public var displayName: String {
        switch self {
        case .whisperSmall: return "Whisper Small (fast)"
        case .whisperLargeTurbo: return "Whisper Large Turbo (best)"
        case .whisperLargeV3: return "Whisper Large v3 (best, slow)"
        case .parakeet: return "Parakeet Ultra (fast, multilingual)"
        case .gigaam: return "GigaAM Multilingual v2 (best for calls)"
        }
    }

    public var engine: String {
        switch self {
        case .whisperSmall, .whisperLargeTurbo, .whisperLargeV3: return "WhisperKit"
        case .parakeet: return "Parakeet"
        case .gigaam: return "GigaAM-MLX"
        }
    }

    public var whisperModelName: String? {
        switch self {
        case .whisperSmall: return "openai_whisper-small"
        case .whisperLargeTurbo: return "openai_whisper-large-v3_turbo"
        case .whisperLargeV3: return "openai_whisper-large-v3"
        case .parakeet: return nil
        case .gigaam: return nil
        }
    }

    public var prefersMergedAudio: Bool {
        switch self {
        case .whisperSmall, .whisperLargeTurbo, .whisperLargeV3: return true
        case .parakeet: return false
        case .gigaam: return false
        }
    }
}

public enum SummaryQuality: String, CaseIterable, Sendable {
    case quick
}

public struct Config {
    public var outputDirectory: String
    public var sampleRate: Int
    public var channels: Int
    public var bitsPerSample: Int
    public var gracePeriodSeconds: Double
    public var debounceSeconds: Double
    public var keepWAVFiles: Bool
    public var transcriptionEnabled: Bool
    public var sttModel: STTModel
    public var sttLanguage: String?
    public var preciseWordTiming: Bool
    public var summaryEnabled: Bool
    public var summaryPrompt: SummaryPrompt
    public var summaryCustomPrompt: String?
    public var summaryModel: String
    public var summaryLanguage: String?
    public let summaryQuality: SummaryQuality = .quick
    public var saveSummaryDebug: Bool
    public var autoCleanAudioDays: Int
    public var consentTimeoutSeconds: Double
    public var hostName: String?
    public var mcpServerEnabled: Bool
    public var claudeDesktopBlocked: Bool
    public var preventSleepWhileProcessing: Bool
    public var workdirOverride: String?

    public static let defaultSummaryModel = "mlx-community/gemma-4-e4b-it-4bit"

    public static let summaryModelChoices: [(name: String, id: String)] = [
        ("Gemma 4 E4B (Google, default)", "mlx-community/gemma-4-e4b-it-4bit"),
        ("Qwen3 8B (Alibaba, needs ~7GB free)", "mlx-community/Qwen3-8B-4bit-AWQ"),
        ("Gemma 4 12B (Google, needs ~9GB free)", "mlx-community/gemma-4-12B-it-4bit")
    ]

    static let retiredSummaryModelReplacements: [String: String] = [
        "mlx-community/Qwen3-4B-Instruct-2507-4bit": "mlx-community/gemma-4-e4b-it-4bit",
        "mlx-community/Qwen3-14B-4bit": "mlx-community/gemma-4-12B-it-4bit"
    ]

    public static func offeredSummaryModel(for modelID: String, fallback: String = defaultSummaryModel) -> String {
        if summaryModelChoices.contains(where: { $0.id == modelID }) { return modelID }
        return retiredSummaryModelReplacements[modelID] ?? fallback
    }

    public init(
        outputDirectory: String = DataMigrator.defaultOutputDirectory,
        sampleRate: Int = 48000,
        channels: Int = 1,
        bitsPerSample: Int = 16,
        gracePeriodSeconds: Double = 3.0,
        debounceSeconds: Double = 0.5,
        keepWAVFiles: Bool = false,
        transcriptionEnabled: Bool = true,
        sttModel: STTModel = .whisperSmall,
        sttLanguage: String? = nil,
        preciseWordTiming: Bool = false,
        summaryEnabled: Bool = true,
        summaryPrompt: SummaryPrompt = .meetingSummary,
        summaryCustomPrompt: String? = nil,
        summaryModel: String = Self.defaultSummaryModel,
        summaryLanguage: String? = nil,
        saveSummaryDebug: Bool = false,
        autoCleanAudioDays: Int = 30,
        consentTimeoutSeconds: Double = 30.0,
        hostName: String? = nil,
        mcpServerEnabled: Bool = false,
        claudeDesktopBlocked: Bool = false,
        preventSleepWhileProcessing: Bool = true
    ) {
        self.outputDirectory = outputDirectory
        self.sampleRate = sampleRate
        self.channels = channels
        self.bitsPerSample = bitsPerSample
        self.gracePeriodSeconds = gracePeriodSeconds
        self.debounceSeconds = debounceSeconds
        self.keepWAVFiles = keepWAVFiles
        self.transcriptionEnabled = transcriptionEnabled
        self.sttModel = sttModel
        self.sttLanguage = sttLanguage
        self.preciseWordTiming = preciseWordTiming
        self.summaryEnabled = summaryEnabled
        self.summaryPrompt = summaryPrompt
        self.summaryCustomPrompt = summaryCustomPrompt
        self.summaryModel = summaryModel
        self.summaryLanguage = summaryLanguage
        self.saveSummaryDebug = saveSummaryDebug
        self.autoCleanAudioDays = autoCleanAudioDays
        self.consentTimeoutSeconds = consentTimeoutSeconds
        self.hostName = hostName
        self.mcpServerEnabled = mcpServerEnabled
        self.claudeDesktopBlocked = claudeDesktopBlocked
        self.preventSleepWhileProcessing = preventSleepWhileProcessing
    }

    public var resolvedOutputDirectory: String {
        let dir = workdirOverride ?? outputDirectory
        if dir.hasPrefix("~/") {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            return home + dir.dropFirst(1)
        }
        if !dir.hasPrefix("/"), let cwd = ProcessInfo.processInfo.environment["PWD"] {
            return cwd + "/" + dir
        }
        return dir
    }
}
