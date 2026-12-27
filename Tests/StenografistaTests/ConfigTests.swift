import AppKit
import Foundation
@testable import Stenografista
import Testing

private func clearConfigDefaults() {
    let d = UserDefaults.standard
    for key in [
        "outputDirectory", "transcriptionEnabled",
        "sttModel", "sttEngine", "sttLanguage",
        "summaryPrompt", "summaryCustomPrompt", "summaryModel", "summaryLanguage",
        "summaryQuality", "preventSleepWhileProcessing", "preciseWordTiming", "summaryEnabled",
        "sttModelMigrationNotice", "sttModelMigrationNotified", "autoCleanAudioDays", "hostName"
    ] {
        d.removeObject(forKey: key)
    }
}

// MARK: - STTModel Tests

@Test func sttModelDefaultIsWhisperSmall() {
    let config = Config()
    #expect(config.sttModel == .whisperSmall)
}

@Test func sttModelRawValues() {
    #expect(STTModel(rawValue: "whisper-small") == .whisperSmall)
    #expect(STTModel(rawValue: "whisper-large-turbo") == .whisperLargeTurbo)
    #expect(STTModel(rawValue: "whisper-large-v3") == .whisperLargeV3)
    #expect(STTModel(rawValue: "parakeet") == .parakeet)
    #expect(STTModel(rawValue: "gigaam-multilingual-v2") == .gigaam)
    #expect(STTModel(rawValue: "invalid") == nil)
}

@Test func storedGigaAMv3ChoiceMovesByMemory() {
    #expect(STTModel(rawValue: "gigaam-v3") == nil)
    #expect(STTModel(storedValue: "gigaam-v3", physicalMemory: 16 << 30) == .gigaam)
    #expect(STTModel(storedValue: "gigaam-v3", physicalMemory: 8 << 30) == .parakeet)
    #expect(STTModel(storedValue: "gigaam-multilingual-v2") == .gigaam)
    #expect(STTModel(storedValue: "parakeet") == .parakeet)
    #expect(STTModel(storedValue: "invalid") == nil)
}

@Test func gigaAMNeedsSixteenGigabytes() {
    #expect(STTModel.gigaam.runs(onPhysicalMemory: 16 << 30))
    #expect(!STTModel.gigaam.runs(onPhysicalMemory: 8 << 30))
    #expect(STTModel.gigaam.unsupportedReason(physicalMemory: 8 << 30)?.contains("16 GB") == true)
    #expect(STTModel.gigaam.unsupportedReason(physicalMemory: 16 << 30) == nil)
    #expect(STTModel.allCases.filter { $0 != .gigaam }.allSatisfy { $0.runs(onPhysicalMemory: 8 << 30) })
}

@MainActor @Test func modelPopupDisablesGigaAMOnSmallMacs() throws {
    for (memory, enabled) in [(UInt64(8) << 30, false), (UInt64(16) << 30, true)] {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        for model in STTModel.allCases {
            popup.addItem(withTitle: model.displayName)
            popup.lastItem?.representedObject = model.rawValue
        }
        STTModelPopup.disableUnsupported(in: popup, physicalMemory: memory)
        #expect(!popup.autoenablesItems)
        let gigaam = try #require(popup.itemArray.first { $0.representedObject as? String == STTModel.gigaam.rawValue })
        #expect(gigaam.isEnabled == enabled)
        #expect(gigaam.title.contains("16 GB") == !enabled)
        let others = popup.itemArray.filter { $0 !== gigaam }
        #expect(others.allSatisfy { $0.isEnabled })
    }
}

@Test func recordingsKeepTheirGigaAMVersionName() {
    #expect(STTModel.displayName(stored: "gigaam-v3") == "GigaAM v3")
    #expect(STTModel.displayName(stored: "gigaam-multilingual-v2") == STTModel.gigaam.displayName)
    #expect(STTModel.displayName(stored: "unknown-model") == "unknown-model")
}

@Test func sttModelDisplayNames() {
    #expect(STTModel.whisperSmall.displayName.contains("Small"))
    #expect(STTModel.whisperLargeTurbo.displayName.contains("Large"))
    #expect(STTModel.whisperLargeV3.displayName.contains("Large"))
    #expect(STTModel.parakeet.displayName.contains("Parakeet"))
}

@Test func sttModelWhisperModelNames() {
    #expect(STTModel.whisperSmall.whisperModelName == "openai_whisper-small")
    #expect(STTModel.whisperLargeTurbo.whisperModelName == "openai_whisper-large-v3_turbo")
    #expect(STTModel.whisperLargeV3.whisperModelName == "openai_whisper-large-v3")
    #expect(STTModel.parakeet.whisperModelName == nil)
}

@Test func sttModelEngineProperty() {
    #expect(STTModel.whisperSmall.engine == "WhisperKit")
    #expect(STTModel.whisperLargeTurbo.engine == "WhisperKit")
    #expect(STTModel.whisperLargeV3.engine == "WhisperKit")
    #expect(STTModel.parakeet.engine == "Parakeet")
}

// MARK: - Persistence Tests (serialized — shared UserDefaults)

private extension RecordingManagerWindow {
    @MainActor func shows(_ words: String) async throws -> Bool {
        let deadline = Date().addingTimeInterval(10)
        while !contentTextView.string.contains(words), Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        return contentTextView.string.contains(words)
    }
}

@Suite(.serialized)
struct ConfigPersistenceTests {
    init() { clearConfigDefaults() }

    @Test func saveAndLoadRoundTrip() {
        defer { clearConfigDefaults() }

        var config = Config()
        config.outputDirectory = "/tmp/saved-test"
        config.transcriptionEnabled = true
        config.sttModel = .whisperLargeTurbo
        config.sttLanguage = "de"
        config.preventSleepWhileProcessing = false
        config.autoCleanAudioDays = 90
        ConfigStore.save(config)

        let loaded = ConfigStore.loadSaved()
        #expect(loaded.outputDirectory == "/tmp/saved-test")
        #expect(loaded.transcriptionEnabled == true)
        #expect(loaded.sttModel == .whisperLargeTurbo)
        #expect(loaded.sttLanguage == "de")
        #expect(loaded.preventSleepWhileProcessing == false)
        #expect(loaded.autoCleanAudioDays == 90)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func bug_libraryShowsTheNewOwnNameEvenIfTheAppIsBusy() async throws {
        defer { clearConfigDefaults() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let recording = folder.appendingPathComponent("2026-12-23_10-00-00_merged.m4a").path
        try Data().write(to: URL(fileURLWithPath: recording))
        try "1\n00:00:00,000 --> 00:00:02,000\n[You] Good morning\n"
            .write(toFile: PathUtils.transcriptPath(for: recording), atomically: true, encoding: .utf8)
        var metadata = RecordingMetadata()
        metadata.speakers = ["You": RecordingMetadata.SpeakerMeta()]
        try RecordingMetadataStore.save(metadata, to: PathUtils.metaPath(for: recording))
        let app = App(config: Config(outputDirectory: folder.path), micMonitor: MockMicMonitor(), factory: MockRecordingFactory())
        let library = RecordingManagerWindow(app: app)
        library.buildWindow(tab: .recordings, present: false)
        defer { library.window?.close() }
        library.segmentedControl.selectedSegment = 1
        library.loadContentForSelectedTab()
        #expect(try await library.shows("Good morning"))

        app.queue.suspend()
        library.renameHost(to: "Alice")
        app.queue.resume()

        #expect(try await library.shows("Alice"))
    }

    @Test func savedGigaAMv3ChoiceMovesToMultilingualOnLargeMacs() throws {
        defer { clearConfigDefaults() }

        UserDefaults.standard.set("gigaam-v3", forKey: "sttModel")
        #expect(ConfigStore.loadSaved(physicalMemory: 32 << 30).sttModel == .gigaam)
        #expect(UserDefaults.standard.string(forKey: "sttModel") == "gigaam-multilingual-v2")
        let notice = try #require(ConfigStore.sttModelMigrationNotice())
        #expect(notice.body.contains(STTModel.gigaam.displayName))
        #expect(ConfigStore.sttModelMigrationNotice() == notice)
        ConfigStore.dismissSTTModelMigrationNotice()
        #expect(ConfigStore.sttModelMigrationNotice() == nil)
    }

    @Test func savedGigaAMv3ChoiceMovesToParakeetOnSmallMacs() throws {
        defer { clearConfigDefaults() }

        UserDefaults.standard.set("gigaam-v3", forKey: "sttModel")
        #expect(ConfigStore.loadSaved(physicalMemory: 8 << 30).sttModel == .parakeet)
        #expect(UserDefaults.standard.string(forKey: "sttModel") == "parakeet")
        let notice = try #require(ConfigStore.sttModelMigrationNotice())
        #expect(notice.body.contains(STTModel.parakeet.displayName) && notice.body.contains("16 GB"))
    }

    @Test func currentChoiceLeavesNoMigrationNotice() {
        defer { clearConfigDefaults() }

        UserDefaults.standard.set("gigaam-multilingual-v2", forKey: "sttModel")
        #expect(ConfigStore.loadSaved(physicalMemory: 16 << 30).sttModel == .gigaam)
        #expect(ConfigStore.sttModelMigrationNotice() == nil)
    }

    @Test(arguments: STTModel.allCases) func savedChoiceIsReplacedOnlyWhileTheMacCannotRunIt(model: STTModel) {
        defer { clearConfigDefaults() }

        UserDefaults.standard.set(model.rawValue, forKey: "sttModel")
        #expect(ConfigStore.loadSaved(physicalMemory: 8 << 30).sttModel == (model == .gigaam ? .parakeet : model))
        #expect(UserDefaults.standard.string(forKey: "sttModel") == model.rawValue)
        #expect(ConfigStore.loadSaved(physicalMemory: 16 << 30).sttModel == model)
    }

    @Test func migrationNoticeSendsOneSystemNotificationUntilDismissed() {
        defer { clearConfigDefaults() }

        UserDefaults.standard.set("gigaam-v3", forKey: "sttModel")
        _ = ConfigStore.loadSaved(physicalMemory: 32 << 30)
        #expect(ConfigStore.markSTTModelMigrationNotified())
        #expect(!ConfigStore.markSTTModelMigrationNotified())
        #expect(ConfigStore.sttModelMigrationNotice() != nil)
        ConfigStore.dismissSTTModelMigrationNotice()
        #expect(ConfigStore.markSTTModelMigrationNotified())
    }

    @Test func loadSavedReturnsDefaultsWhenEmpty() {
        defer { clearConfigDefaults() }

        let loaded = ConfigStore.loadSaved()
        let defaults = Config()
        #expect(loaded.outputDirectory == defaults.outputDirectory)
        #expect(loaded.transcriptionEnabled == defaults.transcriptionEnabled)
        #expect(loaded.sttModel == defaults.sttModel)
        #expect(loaded.sttLanguage == defaults.sttLanguage)
        #expect(loaded.preventSleepWhileProcessing == true)
    }

    @Test func summaryAndWordTimingSwitchesRoundTrip() {
        defer { clearConfigDefaults() }

        var config = Config()
        config.summaryEnabled = false
        config.preciseWordTiming = false
        ConfigStore.save(config)

        let loaded = ConfigStore.loadSaved()
        #expect(loaded.summaryEnabled == false)
        #expect(loaded.preciseWordTiming == false)
    }

    @Test func summariesDefaultOnWhenAbsent() {
        defer { clearConfigDefaults() }

        #expect(ConfigStore.loadSaved().summaryEnabled == true)
    }

    @Test func configDefaultsHaveTranscriptionAndSummaryEnabled() {
        let config = Config()
        #expect(config.transcriptionEnabled == true)
        #expect(config.summaryEnabled == true)
    }

    @Test func loadSavedMigratesOldSttEngineKey() {
        defer { clearConfigDefaults() }

        UserDefaults.standard.set("whisper-large-turbo", forKey: "sttEngine")

        let loaded = ConfigStore.loadSaved()
        #expect(loaded.sttModel == .whisperLargeTurbo)
    }

    @Test func loadSavedMigratesRetiredQwen25Model() {
        defer { clearConfigDefaults() }

        UserDefaults.standard.set("mlx-community/Qwen2.5-3B-Instruct-4bit", forKey: "summaryModel")

        let loaded = ConfigStore.loadSaved()
        #expect(loaded.summaryModel == Config.defaultSummaryModel)
        #expect(UserDefaults.standard.string(forKey: "summaryModel") == Config.defaultSummaryModel)
    }

    @Test func loadSavedMigratesUnknownSummaryModel() {
        defer { clearConfigDefaults() }

        UserDefaults.standard.set("mlx-community/SomeOther-Model-4bit", forKey: "summaryModel")

        let loaded = ConfigStore.loadSaved()
        #expect(loaded.summaryModel == Config.defaultSummaryModel)
    }

    @Test(arguments: [
        ("mlx-community/Qwen3-4B-Instruct-2507-4bit", "mlx-community/gemma-4-e4b-it-4bit"),
        ("mlx-community/Qwen3-14B-4bit", "mlx-community/gemma-4-12B-it-4bit")
    ])
    func loadSavedMovesRetiredQwenOntoItsGemmaReplacement(saved: String, expected: String) {
        defer { clearConfigDefaults() }

        UserDefaults.standard.set(saved, forKey: "summaryModel")

        let loaded = ConfigStore.loadSaved()
        #expect(loaded.summaryModel == expected)
        #expect(UserDefaults.standard.string(forKey: "summaryModel") == expected)
    }

    @Test(arguments: Config.summaryModelChoices.map(\.id))
    func loadSavedKeepsOfferedSummaryModel(model: String) {
        defer { clearConfigDefaults() }

        UserDefaults.standard.set(model, forKey: "summaryModel")

        let loaded = ConfigStore.loadSaved()
        #expect(loaded.summaryModel == model)
        #expect(UserDefaults.standard.string(forKey: "summaryModel") == model)
    }

    @Test func saveNilLanguage() {
        defer { clearConfigDefaults() }

        var config = Config()
        config.sttLanguage = "ru"
        ConfigStore.save(config)

        config.sttLanguage = nil
        ConfigStore.save(config)

        let loaded = ConfigStore.loadSaved()
        #expect(loaded.sttLanguage == nil)
    }
}

// MARK: - Precise word timing default

private func withIsolatedDefaults(_ body: (UserDefaults) -> Void) {
    let suite = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    // A unique suite name always yields a store.
    // swiftlint:disable:next force_unwrapping
    let store = UserDefaults(suiteName: suite)!
    defer { try? FileManager.default.removeItem(atPath: suite + ".plist") }
    body(store)
}

@Test func preciseWordTiming_freshInstall_offAndPersisted() {
    withIsolatedDefaults { store in
        #expect(ConfigStore.resolvePreciseWordTiming(in: store) == false)
        store.set(true, forKey: "SUHasLaunchedBefore")
        #expect(ConfigStore.resolvePreciseWordTiming(in: store) == false)
    }
}

@Test(arguments: ConfigStore.earlierLaunchMarkers)
func preciseWordTiming_existingInstallWithoutKey_onAndPersisted(marker: String) {
    withIsolatedDefaults { store in
        store.set(true, forKey: marker)
        #expect(ConfigStore.resolvePreciseWordTiming(in: store) == true)
        store.removeObject(forKey: marker)
        #expect(ConfigStore.resolvePreciseWordTiming(in: store) == true)
    }
}

@Test(arguments: [true, false])
func preciseWordTiming_savedValueWins(saved: Bool) {
    withIsolatedDefaults { fresh in
        fresh.set(saved, forKey: "preciseWordTiming")
        #expect(ConfigStore.resolvePreciseWordTiming(in: fresh) == saved)
    }
    withIsolatedDefaults { existing in
        existing.set(true, forKey: "SUHasLaunchedBefore")
        existing.set(saved, forKey: "preciseWordTiming")
        #expect(ConfigStore.resolvePreciseWordTiming(in: existing) == saved)
    }
}
