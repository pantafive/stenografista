import Foundation
@testable import Stenografista
import Testing

@Suite("ReversibleChange")
struct ReversibleChangeTests {
    private func voice(_ axis: Int) -> [Float] {
        var v = [Float](repeating: 0, count: 256)
        v[axis] = 1
        return v
    }

    private func tempDir() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }

    private func registry(in dir: String) -> SpeakerRegistry {
        SpeakerRegistry(storagePath: dir + "/registry.json", hostVoiceprintPath: dir + "/no-host.json")
    }

    private func recording(
        in dir: String, _ stamp: String, speakers: [String: RecordingMetadata.SpeakerMeta], fromCall: Bool = false
    ) throws -> String {
        let mergedPath = dir + "/\(stamp)_merged.m4a"
        var meta = RecordingMetadata(createdAt: Date(timeIntervalSince1970: 0))
        meta.speakers = speakers
        meta.speakersFromCall = fromCall
        try RecordingMetadataStore.save(meta, to: PathUtils.metaPath(for: mergedPath))
        return mergedPath
    }

    private func speakers(_ mergedPath: String) -> [String: RecordingMetadata.SpeakerMeta] {
        RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))?.speakers ?? [:]
    }

    private func people(_ registry: SpeakerRegistry) -> [SpeakerEntry] {
        registry.allSpeakers().sorted { $0.id.uuidString < $1.id.uuidString }
    }

    @Test func undoingANewPersonRemovesThePersonAndUnlinksTheVoice() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let registry = registry(in: dir)
        let path = try recording(in: dir, "2026-12-01_10-00-00", speakers: ["Speaker_1": .init(embedding: voice(1))])
        let speakersBefore = speakers(path)

        let change = ReversibleChange.record(registry: registry) { _ in
            let id = registry.addSpeaker(embedding: voice(1), label: "Anna", isHost: false)
            RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: path)) { $0["Speaker_1"]?.registryId = id }
        }
        let unrestored = change.revert(registry: registry)

        #expect(unrestored.isEmpty)
        #expect(registry.allSpeakers().isEmpty)
        #expect(speakers(path) == speakersBefore)
    }

    @Test func undoingAMergeRestoresBothPeopleAndEveryRecording() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let registry = registry(in: dir)
        let anna = registry.addSpeaker(embedding: voice(1), label: "Anna", isHost: false)
        let ann = registry.addSpeaker(embedding: voice(2), label: "Ann", isHost: false)
        let first = try recording(in: dir, "2026-12-01_10-00-00", speakers: ["Speaker_1": .init(registryId: ann)])
        let second = try recording(in: dir, "2026-12-02_10-00-00", speakers: ["Speaker_2": .init(registryId: ann)])
        let peopleBefore = people(registry)

        let change = ReversibleChange.record(registry: registry) { _ in
            registry.mergeSpeakers(from: ann, into: anna)
            SpeakerRegistry.rewriteMetaFiles(replacing: ann, with: anna, in: dir)
        }
        _ = change.revert(registry: registry)

        #expect(people(registry) == peopleBefore)
        #expect([speakers(first)["Speaker_1"]?.registryId, speakers(second)["Speaker_2"]?.registryId] == [ann, ann])
    }

    @Test func undoKeepsALabelThatWasReassignedAfterTheChange() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let registry = registry(in: dir)
        let anna = registry.addSpeaker(embedding: [], label: "Anna", isHost: false)
        let boris = registry.addSpeaker(embedding: [], label: "Boris", isHost: false)
        let path = try recording(in: dir, "2026-12-01_10-00-00", speakers: ["Speaker_1": .init()])
        let change = ReversibleChange.record(registry: registry) { _ in
            RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: path)) { $0["Speaker_1"]?.registryId = anna }
        }
        RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: path)) { $0["Speaker_1"]?.registryId = boris }

        _ = change.revert(registry: registry)

        #expect(speakers(path)["Speaker_1"]?.registryId == boris)
    }

    @Test func undoingADeletedPersonBringsBackTheSamePerson() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let registry = registry(in: dir)
        _ = registry.addSpeaker(embedding: voice(3), label: "Anna", isHost: false)
        let peopleBefore = people(registry)

        let change = ReversibleChange.record(registry: registry) { _ in
            registry.removeSpeaker(id: peopleBefore[0].id)
        }
        _ = change.revert(registry: registry)

        #expect(people(registry) == peopleBefore)
    }

    @Test func undoingATrashedFileMovesItBack() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/2026-12-01_10-00-00_transcript.srt"
        try "hello".write(toFile: path, atomically: true, encoding: .utf8)

        let change = ReversibleChange.record(registry: nil) { $0.moveToTrash([path]) }
        let unrestored = change.revert(registry: nil)

        #expect(unrestored.isEmpty)
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "hello")
    }

    @Test func undoingRewrittenFilesRestoresTheirContentAndRemovesNewOnes() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let existing = dir + "/a.srt"
        let created = dir + "/b.md"
        try "before".write(toFile: existing, atomically: true, encoding: .utf8)

        let change = ReversibleChange.record(registry: nil) { change in
            change.keepFiles([existing, created])
            try? "after".write(toFile: existing, atomically: true, encoding: .utf8)
            try? "new".write(toFile: created, atomically: true, encoding: .utf8)
        }
        _ = change.revert(registry: nil)

        #expect(try String(contentsOfFile: existing, encoding: .utf8) == "before")
        #expect(!FileManager.default.fileExists(atPath: created))
    }

    @Test func journalKeepsTheBeforeStateOfEachChange() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let registry = registry(in: dir)
        let anna = registry.addSpeaker(embedding: [], label: "Anna", isHost: false)
        let change = ReversibleChange.record(registry: registry) { $0.title = "Deleted Anna."; registry.removeSpeaker(id: anna) }
        let journal = ChangeJournal(directory: dir)

        journal.append(.done, change, source: "app", at: Date(timeIntervalSince1970: 0))

        let line = try String(contentsOfFile: journal.path, encoding: .utf8)
        let decoded = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        let persons = (decoded?["change"] as? [String: Any])?["persons"] as? [[String: Any]]
        #expect(persons?.compactMap { ($0["before"] as? [String: Any])?["label"] as? String } == ["Anna"])
    }

    @Test func undoingALinkByCallNameRestoresThePersonAndEveryRecordingWithThatName() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let registry = registry(in: dir)
        let frank = registry.addSpeaker(embedding: [], label: "Frank", isHost: false)
        let first = try recording(in: dir, "2027-01-15_09-00-00", speakers: [
            "S1": .init(embedding: voice(1), callName: "Francis K.", voiceSeconds: 30)
        ], fromCall: true)
        let second = try recording(in: dir, "2027-01-16_09-00-00", speakers: [
            "S2": .init(embedding: voice(1), callName: "Francis K.", voiceSeconds: 30)
        ], fromCall: true)
        let peopleBefore = people(registry)
        let metasBefore = [speakers(first), speakers(second)]

        let change = ReversibleChange.record(registry: registry) { _ in
            RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: first)) { $0["S1"]?.registryId = frank }
            CallVoiceEnrollment.linkAssignedLabels(["S1"], mergedPath: first, personId: frank, registry: registry, recordingsDirectory: dir)
        }
        let unrestored = change.revert(registry: registry)

        #expect(unrestored.isEmpty)
        #expect(people(registry) == peopleBefore)
        #expect([speakers(first), speakers(second)] == metasBefore)
    }

    @Test func lateUndoLeavesAPersonChangedAfterTheChangeAndReportsIt() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let registry = registry(in: dir)
        let anna = registry.addSpeaker(embedding: [], label: "Anna", isHost: false)
        let change = ReversibleChange.record(registry: registry) { _ in registry.setLabel(id: anna, label: "Ann") }
        registry.setLabel(id: anna, label: "Anna K.")

        let unrestored = change.revert(registry: registry)

        #expect(registry.speaker(byId: anna)?.label == "Anna K.")
        #expect(unrestored == ["person Anna"])
    }
}
