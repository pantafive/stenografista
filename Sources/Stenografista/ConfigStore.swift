import Foundation

public enum ConfigStore {
    private static let defaults = UserDefaults.standard

    private enum Key {
        static let outputDirectory = "outputDirectory"
        static let sttModel = "sttModel"
        static let sttModelMigrationNotice = "sttModelMigrationNotice"
        static let sttModelMigrationNotified = "sttModelMigrationNotified"
        static let sttLanguage = "sttLanguage"
        static let preciseWordTiming = "preciseWordTiming"
        static let summaryEnabled = "summaryEnabled"
        static let summaryPrompt = "summaryPrompt"
        static let summaryCustomPrompt = "summaryCustomPrompt"
        static let summaryModel = "summaryModel"
        static let summaryLanguage = "summaryLanguage"
        static let autoCleanAudioDays = "autoCleanAudioDays"
        static let keepWAVFiles = "keepWAVFiles"
        static let saveSummaryDebug = "saveSummaryDebug"
        static let gracePeriodSeconds = "gracePeriodSeconds"
        static let consentTimeoutSeconds = "consentTimeoutSeconds"
        static let debounceSeconds = "debounceSeconds"
        static let hostName = "hostName"
        static let mcpServerEnabled = "mcpServerEnabled"
        static let claudeDesktopBlocked = "claudeDesktopBlocked"
        static let preventSleepWhileProcessing = "preventSleepWhileProcessing"
    }

    public static func save(_ config: Config) {
        let d = defaults
        d.set(config.outputDirectory, forKey: Key.outputDirectory)
        d.set(config.sttModel.rawValue, forKey: Key.sttModel)
        d.set(config.sttLanguage, forKey: Key.sttLanguage)
        d.set(config.preciseWordTiming, forKey: Key.preciseWordTiming)
        d.set(config.summaryEnabled, forKey: Key.summaryEnabled)
        d.set(config.summaryPrompt.rawValue, forKey: Key.summaryPrompt)
        d.set(config.summaryCustomPrompt, forKey: Key.summaryCustomPrompt)
        d.set(config.summaryModel, forKey: Key.summaryModel)
        d.set(config.summaryLanguage, forKey: Key.summaryLanguage)
        d.set(config.autoCleanAudioDays, forKey: Key.autoCleanAudioDays)
        d.set(config.keepWAVFiles, forKey: Key.keepWAVFiles)
        d.set(config.saveDebugFiles, forKey: Key.saveSummaryDebug)
        d.set(config.hostName, forKey: Key.hostName)
        d.set(config.mcpServerEnabled, forKey: Key.mcpServerEnabled)
        d.set(config.claudeDesktopBlocked, forKey: Key.claudeDesktopBlocked)
        d.set(config.preventSleepWhileProcessing, forKey: Key.preventSleepWhileProcessing)
    }

    public static func loadSaved(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Config {
        let d = defaults
        var config = Config()
        if let dir = d.string(forKey: Key.outputDirectory) {
            config.outputDirectory = dir
        }
        if let model = savedSTTModel(physicalMemory: physicalMemory) {
            config.sttModel = model
        }
        if d.object(forKey: Key.sttLanguage) != nil {
            config.sttLanguage = d.string(forKey: Key.sttLanguage)
        }
        if let prompt = d.string(forKey: Key.summaryPrompt),
           let summaryPrompt = SummaryPrompt(rawValue: prompt) {
            config.summaryPrompt = summaryPrompt
        }
        if d.object(forKey: Key.summaryCustomPrompt) != nil {
            config.summaryCustomPrompt = d.string(forKey: Key.summaryCustomPrompt)
        }
        if let model = d.string(forKey: Key.summaryModel) {
            let offered = Config.offeredSummaryModel(for: model)
            config.summaryModel = offered
            if offered != model {
                Log.info("Migrating retired summaryModel '\(model)' → \(offered)", tag: "Config")
                d.set(offered, forKey: Key.summaryModel)
            }
        }
        if d.object(forKey: Key.summaryLanguage) != nil {
            config.summaryLanguage = d.string(forKey: Key.summaryLanguage)
        }
        if d.object(forKey: Key.autoCleanAudioDays) != nil {
            let raw = d.integer(forKey: Key.autoCleanAudioDays)
            config.autoCleanAudioDays = raw < -1 ? 0 : min(raw, 3650)
        }
        if d.object(forKey: Key.keepWAVFiles) != nil {
            config.keepWAVFiles = d.bool(forKey: Key.keepWAVFiles)
        }
        if d.object(forKey: Key.saveSummaryDebug) != nil {
            config.saveDebugFiles = d.bool(forKey: Key.saveSummaryDebug)
        }
        if d.object(forKey: Key.gracePeriodSeconds) != nil {
            config.gracePeriodSeconds = d.double(forKey: Key.gracePeriodSeconds)
        }
        if d.object(forKey: Key.consentTimeoutSeconds) != nil {
            config.consentTimeoutSeconds = d.double(forKey: Key.consentTimeoutSeconds)
        }
        if d.object(forKey: Key.debounceSeconds) != nil {
            config.debounceSeconds = d.double(forKey: Key.debounceSeconds)
        }
        if d.object(forKey: Key.hostName) != nil {
            config.hostName = d.string(forKey: Key.hostName)
        }
        config.mcpServerEnabled = d.bool(forKey: Key.mcpServerEnabled)
        config.claudeDesktopBlocked = d.bool(forKey: Key.claudeDesktopBlocked)
        config.preventSleepWhileProcessing = d.object(forKey: Key.preventSleepWhileProcessing) as? Bool
            ?? config.preventSleepWhileProcessing
        config.preciseWordTiming = resolvePreciseWordTiming(in: d)
        config.summaryEnabled = d.object(forKey: Key.summaryEnabled) as? Bool ?? config.summaryEnabled

        config.gracePeriodSeconds = max(0, min(120, config.gracePeriodSeconds))
        config.consentTimeoutSeconds = max(1, min(300, config.consentTimeoutSeconds))
        config.debounceSeconds = max(0, min(10, config.debounceSeconds))

        return config
    }

    static let earlierLaunchMarkers = ["SUHasLaunchedBefore", "didCleanOrphanedModelCachesV2"]

    static func resolvePreciseWordTiming(in store: UserDefaults) -> Bool {
        if let saved = store.object(forKey: Key.preciseWordTiming) as? Bool { return saved }
        let launchedBefore = earlierLaunchMarkers.contains { store.object(forKey: $0) != nil }
        store.set(launchedBefore, forKey: Key.preciseWordTiming)
        return launchedBefore
    }

    // MARK: - System audio tone test

    private static let systemAudioTestKey = "systemAudioTest"

    public static func loadSystemAudioTest(from store: UserDefaults = .standard) -> SystemAudioTestRecord? {
        guard let dict = store.dictionary(forKey: systemAudioTestKey),
              let verdict = (dict["verdict"] as? String).flatMap(SystemAudioVerdict.init(rawValue:)),
              let testedAt = dict["testedAt"] as? Double else { return nil }
        return SystemAudioTestRecord(verdict: verdict, testedAt: Date(timeIntervalSince1970: testedAt))
    }

    private static let systemAudioAutoTestKey = "systemAudioTest.autoTestAttempted"

    public static func systemAudioAutoTestAttempted(in store: UserDefaults = .standard) -> Bool {
        store.bool(forKey: systemAudioAutoTestKey)
    }

    public static func markSystemAudioAutoTestAttempted(in store: UserDefaults = .standard) {
        store.set(true, forKey: systemAudioAutoTestKey)
    }

    public static func saveSystemAudioTest(_ record: SystemAudioTestRecord, to store: UserDefaults = .standard) {
        store.set(
            ["verdict": record.verdict.rawValue, "testedAt": record.testedAt.timeIntervalSince1970],
            forKey: systemAudioTestKey
        )
    }

    private static func savedSTTModel(physicalMemory: UInt64) -> STTModel? {
        let d = defaults
        guard let raw = d.string(forKey: Key.sttModel) ?? d.string(forKey: "sttEngine"),
              let model = STTModel(storedValue: raw, physicalMemory: physicalMemory) else { return nil }
        if raw == STTModel.retiredGigaAM {
            Log.info("Migrating retired sttModel '\(raw)' → \(model.rawValue)", tag: "Config")
            d.set(model.rawValue, forKey: Key.sttModel)
            d.set(model.rawValue, forKey: Key.sttModelMigrationNotice)
        }
        return model.runs(onPhysicalMemory: physicalMemory) ? model : .parakeet
    }

    /// The note about the model that replaced the retired GigaAM v3, kept until the user dismisses it.
    public static func sttModelMigrationNotice() -> AppNotice? {
        guard let raw = defaults.string(forKey: Key.sttModelMigrationNotice),
              let model = STTModel(rawValue: raw) else { return nil }
        let reason = model == .gigaam ? "" : " GigaAM Multilingual v2 needs a Mac with at least 16 GB of memory."
        return AppNotice(title: "Speech model changed",
                         body: "GigaAM v3 is retired. Recordings are now transcribed with \(model.displayName).\(reason)")
    }

    /// True the first time it is called for a notice, so the system notification is sent once.
    public static func markSTTModelMigrationNotified() -> Bool {
        guard !defaults.bool(forKey: Key.sttModelMigrationNotified) else { return false }
        defaults.set(true, forKey: Key.sttModelMigrationNotified)
        return true
    }

    public static func dismissSTTModelMigrationNotice() {
        defaults.removeObject(forKey: Key.sttModelMigrationNotice)
        defaults.removeObject(forKey: Key.sttModelMigrationNotified)
    }
}
