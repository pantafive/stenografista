import Foundation
@testable import Stenografista
import Testing

@Suite struct UnreadableFileTests {
    // MARK: - People

    @Test(arguments: [Data(), Data(repeating: 0, count: 4096), Data(#"[{"label" : "Ali"#.utf8)])
    func bug_damagedRegistryStaysOnTheDiskWhenTheOwnVoiceIsIntact(damaged: Data) throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        folder.saveOwnVoice()
        try damaged.write(to: folder.registry)

        folder.startApp()

        #expect(try Data(contentsOf: folder.file("speaker_registry.unreadable.json")) == damaged)
    }

    @Test func bug_registryThatMayNotBeReadStaysOnTheDisk() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        folder.saveOwnVoice()
        try folder.savePeople([person("Alice")])
        let saved = try Data(contentsOf: folder.registry)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.registry.path)

        folder.startApp()

        let kept = folder.file("speaker_registry.unreadable.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: kept.path)
        #expect(try Data(contentsOf: kept) == saved)
    }

    @Test func peopleAddedAfterARegistryThatMayNotBeReadAreThereAtTheNextStart() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        try folder.savePeople([person("Alice")])
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.registry.path)

        folder.addPerson("Bob")

        #expect(folder.startApp().allSpeakers().map(\.label) == ["Bob"])
    }

    @Test func bug_peopleWhoseEntriesAreWholeOutliveADamagedRegistry() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        let alice = person("Alice \"{QA}\""), charlie = person("Charlie")
        try folder.savePeople([alice, person("Bob"), charlie, person("Dave")])
        try folder.damageRegistry {
            $0.replacingOccurrences(of: "\"Bob\"", with: "\"Bob").replacingOccurrences(of: "\"Dave\"", with: "\"Dave")
        }

        let people = folder.startApp()

        #expect(Set(people.allSpeakers().map(\.id)) == [alice.id, charlie.id])
        #expect(people.speaker(byId: alice.id) == alice)
    }

    @Test func bug_damagedVoiceSampleDoesNotCostTheName() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        let alice = folder.addPerson("Alice")
        try folder.damageRegistry { $0.replacingOccurrences(of: "0.0625", with: "0\u{0}0625") }

        let people = folder.startApp()

        #expect(people.speaker(byId: alice)?.label == "Alice")
        #expect(people.speaker(byId: alice)?.fingerprints == [])
    }

    @Test func registryIsWholeAgainAfterTheNextChange() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        let alice = person("Alice"), bob = person("Bob")
        try folder.savePeople([alice, bob])
        try folder.damageRegistry { String($0.dropLast(3)) }

        let people = folder.startApp()
        people.setColor(id: alice.id, color: "#112233")
        people.flushPendingSaves()

        #expect(folder.startApp().speaker(byId: alice.id)?.color == "#112233")
    }

    @Test func damagedRegistryStaysInItsPlaceUntilSomethingIsSaved() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        try folder.savePeople([person("Alice")])
        try folder.damageRegistry { String($0.dropLast()) }

        folder.startApp()

        #expect(folder.startApp().allSpeakers().map(\.label) == ["Alice"])
        #expect(try folder.names() == ["speaker_registry.json", "speaker_registry.unreadable.json"])
    }

    @Test func secondDamagedRegistryDoesNotReplaceTheFirst() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        folder.saveOwnVoice()
        try Data("first".utf8).write(to: folder.registry)
        folder.startApp()
        try Data("second".utf8).write(to: folder.registry)

        folder.startApp()

        #expect(try folder.text("speaker_registry.unreadable.json") == "first")
        #expect(try folder.text("speaker_registry.unreadable-2.json") == "second")
    }

    @Test func damagedRegistryIsNotWrittenOverWhenItCannotBeSetAside() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        try Data("damaged".utf8).write(to: folder.registry)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: folder.registry.path)

        folder.addPerson("Alice")

        #expect(try folder.text("speaker_registry.json") == "damaged")
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: folder.registry.path)
    }

    @Test func bug_damagedEndOfOnePersonDoesNotCostTheNext() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        let bob = person("Bob")
        try folder.savePeople([person("Alice"), bob])
        try folder.damageRegistry { $0.replacing("1\n  }", with: "\0", maxReplacements: 1) }

        let people = folder.startApp()

        #expect(people.allSpeakers() == [bob])
    }

    @Test func bug_damageFromTheEndOfOnePersonIntoTheSamplesOfTheNextDoesNotCostTheName() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        try folder.savePeople([person("Alice"), person("Bob")])
        try folder.damageRegistry { $0.replacing(#/(?s)"updateCount".*?0\.5/#, with: "\0", maxReplacements: 1) }

        let people = folder.startApp()

        #expect(people.allSpeakers().map(\.label) == ["Bob"])
    }

    @Test func damageAcrossTwoPeopleDoesNotGiveOneTheCallNameOfTheOther() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        var alice = person("Alice")
        alice.callNames = ["Alice K"]
        let bob = person("Bob")
        try folder.savePeople([alice, bob])
        try folder.damageRegistry { text in
            let samples = text.ranges(of: "\"fingerprints\"")
            let start = text.index(samples[0].upperBound, offsetBy: 100), end = text.index(samples[1].upperBound, offsetBy: 100)
            return text.replacingCharacters(in: start..<end, with: String(repeating: "\0", count: text.distance(from: start, to: end)))
        }

        let people = folder.startApp()

        #expect(people.speaker(byId: bob.id)?.label == "Bob")
        #expect(people.speaker(byId: bob.id)?.callNames == [])
        #expect(CallVoiceEnrollment.person(forCallName: "Alice K", in: people) == nil)
    }

    @Test func ownEntryIsThereWhenOnlyTheOthersCouldBeRead() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        folder.saveOwnVoice()
        var own = person("You")
        own.label = nil
        own.isHost = true
        let alice = person("Alice")
        try folder.savePeople([alice, own])
        try folder.damageRegistry { String($0.dropLast(40)) }

        let people = folder.startApp()

        #expect(people.allSpeakers().filter(\.isHost).count == 1)
        #expect(people.speaker(byId: alice.id) != nil)
    }

    @Test func ownEntryThatCouldBeReadStaysTheOnlyOne() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        folder.saveOwnVoice()
        var own = person("You")
        own.isHost = true
        try folder.savePeople([own, person("Alice")])
        try folder.damageRegistry { String($0.dropLast(40)) }

        let people = folder.startApp()

        #expect(people.allSpeakers() == [own])
    }

    @Test func ownVoiceComesFromItsOwnFileWhenItsSamplesInTheRegistryAreDamaged() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        folder.saveOwnVoice()
        var own = person("You")
        own.isHost = true
        try folder.savePeople([own, person("Alice")])
        try folder.damageRegistry { $0.replacing("0.5,", with: "0\u{0}5,", maxReplacements: 1) }

        let people = folder.startApp()

        #expect(people.allSpeakers().filter(\.isHost).map(\.fingerprints.count) == [1])
    }

    // MARK: - Recordings

    @Test func bug_damagedMetadataStaysOnTheDiskWhenTheRecordingIsRenamed() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        let meta = folder.file("2026-12-01_10-00-00_meta.yaml")
        try Data("damaged".utf8).write(to: meta)

        RecordingMetadataStore.saveUserTitle("Planning", to: meta.path)

        #expect(try folder.text("2026-12-01_10-00-00_meta.unreadable.yaml") == "damaged")
        #expect(RecordingMetadataStore.load(from: meta.path)?.title == "Planning")
    }

    @Test func bug_lineThatDamageJoinedFromTwoSpeakersIsLeftOut() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        let meta = folder.file("2026-12-01_10-00-00_meta.yaml")
        let speakers = Data("speakers:\n  Speaker 1.embedding: 0.1,".utf8) + [0xFF] + Data(",0.3\n  Speaker 3.callName: Charlie\n".utf8)
        try speakers.write(to: meta)

        let read = RecordingMetadataStore.load(from: meta.path)

        #expect(read?.speakers?.keys.sorted() == ["Speaker 3"])
    }

    @Test func linesBelowADamagedHeadingDoNotCountAsTheSectionAbove() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        let meta = folder.file("2026-12-01_10-00-00_meta.yaml")
        let damaged = Data("stt:\n  model: whisper\nsum".utf8) + [0xFF] + Data("ary:\n  model: gemma\n".utf8)
        try damaged.write(to: meta)

        let read = RecordingMetadataStore.load(from: meta.path)

        #expect(read?.stt?.model == "whisper")
    }

    @Test func zeroByteAtTheEndOfAnImportedTitleIsNotDamage() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        let meta = folder.file("2026-12-01_10-00-00_meta.yaml")
        try Data("title: Planning\0\n".utf8).write(to: meta)

        RecordingMetadataStore.saveSummaryLanguage("de", to: meta.path)

        #expect(RecordingMetadataStore.load(from: meta.path)?.title == "Planning\0")
        #expect(try folder.names() == ["2026-12-01_10-00-00_meta.yaml"])
    }

    @Test func bug_brokenByteInTheMetadataDoesNotCostTheSpeakers() throws {
        let folder = try DataFolder()
        defer { folder.remove() }
        let meta = folder.file("2026-12-01_10-00-00_meta.yaml")
        let alice = UUID()
        let damaged = Data("title: Pl".utf8) + [0xFF] + Data("nning\nspeakers:\n  Speaker 1.registry: \(alice)\n".utf8)
        try damaged.write(to: meta)

        RecordingMetadataStore.saveUserTitle("Planning", to: meta.path)

        #expect(RecordingMetadataStore.load(from: meta.path)?.speakers?["Speaker 1"]?.registryId == alice)
        #expect(try Data(contentsOf: folder.file("2026-12-01_10-00-00_meta.unreadable.yaml")) == damaged)
    }
}

private let voice = [Float](repeating: 0.5, count: SpeakerRegistry.embeddingDimension)

private func person(_ name: String) -> SpeakerEntry {
    SpeakerEntry(
        id: UUID(), label: name, fingerprints: [voice], updateCount: 1, lastUpdated: Date(timeIntervalSince1970: 0),
        recordingCount: 1, isHost: false, modelId: SpeakerRegistry.currentModelId, color: "#FF4F8B"
    )
}

private struct DataFolder {
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent("unreadable-\(UUID().uuidString)")
    var registry: URL { file("speaker_registry.json") }

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func remove() { try? FileManager.default.removeItem(at: url) }

    func file(_ name: String) -> URL { url.appendingPathComponent(name) }

    func text(_ name: String) throws -> String { try String(contentsOf: file(name), encoding: .utf8) }

    func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() }

    @discardableResult
    func startApp() -> SpeakerRegistry {
        let people = SpeakerRegistry(storagePath: registry.path, hostVoiceprintPath: file("host_voiceprint.json").path)
        people.flushPendingSaves()
        return people
    }

    @discardableResult
    func addPerson(_ name: String) -> UUID {
        let people = startApp()
        let id = people.addSpeaker(embedding: voice, label: name, isHost: false)
        people.flushPendingSaves()
        return id
    }

    func saveOwnVoice() {
        HostVoiceprintManager(storagePath: file("host_voiceprint.json").path).updateVoiceprint(with: voice)
    }

    func savePeople(_ people: [SpeakerEntry]) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(people).write(to: registry)
    }

    func damageRegistry(_ damage: (String) -> String) throws {
        let whole = try text("speaker_registry.json")
        try damage(whole).write(to: registry, atomically: true, encoding: .utf8)
    }
}
