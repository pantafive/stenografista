import Foundation
@testable import Stenografista
import Testing

@Suite("CallVoiceEnrollment")
struct CallVoiceEnrollmentTests {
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
        in dir: String, _ stamp: String, speakers: [String: RecordingMetadata.SpeakerMeta], fromCall: Bool = true
    ) throws -> String {
        let mergedPath = dir + "/\(stamp)_merged.m4a"
        var meta = RecordingMetadata(createdAt: Date())
        meta.speakers = speakers
        meta.speakersFromCall = fromCall
        try RecordingMetadataStore.save(meta, to: PathUtils.metaPath(for: mergedPath))
        try "".write(toFile: PathUtils.transcriptPath(for: mergedPath), atomically: true, encoding: .utf8)
        return mergedPath
    }

    @Test func personIsFoundByLinkedCallNameFirstThenByExactName() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let people = registry(in: dir)
        let carol = people.addSpeaker(embedding: [], label: "Carol Example", isHost: false)
        let frank = people.addSpeaker(embedding: [], label: "Frank", isHost: false)
        people.addCallName(id: frank, callName: "Francis K.")
        _ = people.addSpeaker(embedding: [], label: "Twin", isHost: false)
        _ = people.addSpeaker(embedding: [], label: "Twin", isHost: false)

        #expect(CallVoiceEnrollment.person(forCallName: " carol example ", in: people)?.id == carol)
        #expect(CallVoiceEnrollment.person(forCallName: "francis k.", in: people)?.id == frank)
        #expect(CallVoiceEnrollment.person(forCallName: "Twin", in: people) == nil)
        #expect(CallVoiceEnrollment.person(forCallName: "Nobody", in: people) == nil)
    }

    @Test func callNamesSurviveReloadAndMerge() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let people = registry(in: dir)
        let a = people.addSpeaker(embedding: [], label: "A", isHost: false)
        let b = people.addSpeaker(embedding: [], label: "B", isHost: false)
        people.addCallName(id: a, callName: "Alias A")
        people.addCallName(id: a, callName: "alias a")
        people.addCallName(id: b, callName: "Alias B")
        people.mergeSpeakers(from: b, into: a)
        people.flushPendingSaves()

        #expect(registry(in: dir).speaker(byId: a)?.callNames == ["Alias A", "Alias B"])
    }

    @Test func enrollAssignsKnownPeopleButNotDifferentVoicesAndLearnsOnlyLongOnes() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let people = registry(in: dir)
        let carol = people.addSpeaker(embedding: [], label: "Carol Example", isHost: false)
        let dan = people.addSpeaker(embedding: [], label: "Dan Example", isHost: false)
        let erin = people.addSpeaker(embedding: voice(5), label: "Erin Example", isHost: false)
        let mergedPath = try recording(in: dir, "2027-01-15_09-00-00", speakers: [
            "S1": .init(embedding: voice(1), callName: "Carol Example", voiceSeconds: 30),
            "S2": .init(embedding: voice(2), callName: "Dan Example", voiceSeconds: 5),
            "S3": .init(embedding: voice(3), callName: "Erin Example", voiceSeconds: 40),
            "S4": .init(embedding: voice(4), callName: "Stranger", voiceSeconds: 40),
            "S5": .init(embedding: voice(6), noAuto: true, callName: "Carol Example", voiceSeconds: 40)
        ])

        #expect(CallVoiceEnrollment.enroll(mergedPath: mergedPath, registry: people) == 2)
        let speakers = try #require(RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))?.speakers)
        #expect(speakers["S1"]?.registryId == carol)
        #expect(speakers["S2"]?.registryId == dan)
        #expect(speakers["S3"]?.registryId == nil)
        #expect(speakers["S4"]?.registryId == nil)
        #expect(speakers["S5"]?.registryId == nil)
        #expect(people.speaker(byId: carol)?.fingerprints.count == 1)
        #expect(people.speaker(byId: dan)?.fingerprints.isEmpty == true)
        #expect(people.speaker(byId: erin)?.fingerprints.count == 1)
    }

    @Test func enrollIgnoresRecordingsWithoutCallTimelineLabels() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let people = registry(in: dir)
        _ = people.addSpeaker(embedding: [], label: "Carol Example", isHost: false)
        let mergedPath = try recording(in: dir, "2027-01-15_09-00-00", speakers: [
            "S1": .init(embedding: voice(1), callName: "Carol Example", voiceSeconds: 30)
        ], fromCall: false)

        #expect(CallVoiceEnrollment.enroll(mergedPath: mergedPath, registry: people) == 0)
    }

    @Test func linkingACallNameBackfillsEveryRecordingWithIt() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let people = registry(in: dir)
        let frank = people.addSpeaker(embedding: [], label: "Frank", isHost: false)
        let first = try recording(in: dir, "2027-01-15_09-00-00", speakers: [
            "S1": .init(embedding: voice(1), callName: "Francis K.", voiceSeconds: 30)
        ])
        let second = try recording(in: dir, "2027-01-16_09-00-00", speakers: [
            "S2": .init(embedding: voice(1), callName: "Francis K.", voiceSeconds: 30),
            "S3": .init(embedding: voice(2), callName: "Someone Else", voiceSeconds: 30)
        ])
        RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: first)) { $0["S1"]?.registryId = frank }

        CallVoiceEnrollment.linkAssignedLabels(
            ["S1"], mergedPath: first, personId: frank, registry: people, recordingsDirectory: dir
        )

        let later = try #require(RecordingMetadataStore.load(from: PathUtils.metaPath(for: second))?.speakers)
        #expect(later["S2"]?.registryId == frank)
        #expect(later["S3"]?.registryId == nil)
        #expect(people.speaker(byId: frank)?.callNames == ["Francis K."])
        #expect(people.speaker(byId: frank)?.fingerprints.count == 1)
    }

    @Test func genericCallNamesNeverLinkBeyondOneRecording() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let people = registry(in: dir)
        _ = people.addSpeaker(embedding: [], label: "Alex Example", isHost: true)
        let guest = people.addSpeaker(embedding: [], label: "Guest 3", isHost: false)
        let first = try recording(in: dir, "2027-01-15_09-00-00", speakers: [
            "S1": .init(embedding: voice(1), callName: "Guest 3", voiceSeconds: 30),
            "S2": .init(embedding: voice(2), callName: "Alex Example", voiceSeconds: 30)
        ])
        let second = try recording(in: dir, "2027-01-16_09-00-00", speakers: [
            "S1": .init(embedding: voice(1), callName: "Guest 3", voiceSeconds: 30)
        ])

        #expect(CallVoiceEnrollment.isGeneric("guest", in: people))
        #expect(CallVoiceEnrollment.isGeneric(" ", in: people))
        #expect(CallVoiceEnrollment.isGeneric("alex example", in: people))
        #expect(!CallVoiceEnrollment.isGeneric("Guest Lecturer", in: people))
        #expect(CallVoiceEnrollment.enroll(mergedPath: first, registry: people) == 0)
        RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: first)) { $0["S1"]?.registryId = guest }
        let result = CallVoiceEnrollment.linkAssignedLabels(
            ["S1"], mergedPath: first, personId: guest, registry: people, recordingsDirectory: dir
        )

        #expect(result.isEmpty)
        #expect(people.speaker(byId: guest)?.callNames.isEmpty == true)
        #expect(RecordingMetadataStore.load(from: PathUtils.metaPath(for: second))?.speakers?["S1"]?.registryId == nil)
    }

    @Test func forgettingACallNameRevertsEveryRecordingItLinked() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let people = registry(in: dir)
        let frank = people.addSpeaker(embedding: [], label: "Frank", isHost: false)
        let first = try recording(in: dir, "2027-01-15_09-00-00", speakers: [
            "S1": .init(embedding: voice(1), callName: "Francis K.", voiceSeconds: 30),
            "S2": .init(embedding: voice(2), callName: "Other Name", voiceSeconds: 30)
        ])
        let second = try recording(in: dir, "2027-01-16_09-00-00", speakers: [
            "S4": .init(embedding: voice(1), callName: "Francis K.", voiceSeconds: 30)
        ])
        RecordingMetadataStore.mutateSpeakers(at: PathUtils.metaPath(for: first)) {
            $0["S1"]?.registryId = frank
            $0["S2"]?.registryId = frank
        }
        let result = CallVoiceEnrollment.linkAssignedLabels(
            ["S1"], mergedPath: first, personId: frank, registry: people, recordingsDirectory: dir
        )
        #expect(result == .init(addedNames: ["Francis K."], otherRecordings: 1))
        #expect(CallVoiceEnrollment.recordingCount(withCallName: "francis k.", linkedTo: frank, in: dir) == 2)

        #expect(CallVoiceEnrollment.forget(callName: "Francis K.", of: frank, registry: people, recordingsDirectory: dir) == 2)

        let firstSpeakers = try #require(RecordingMetadataStore.load(from: PathUtils.metaPath(for: first))?.speakers)
        #expect(firstSpeakers["S1"]?.registryId == nil)
        #expect(firstSpeakers["S2"]?.registryId == frank)
        #expect(RecordingMetadataStore.load(from: PathUtils.metaPath(for: second))?.speakers?["S4"]?.registryId == nil)
        #expect(people.speaker(byId: frank)?.callNames.isEmpty == true)
        #expect(CallVoiceEnrollment.enroll(mergedPath: second, registry: people) == 0)
    }

    @Test func suggestionPrefersTheLinkedPersonThenAFreeVoiceMatch() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let people = registry(in: dir)
        let frank = people.addSpeaker(embedding: voice(1), label: "Frank", isHost: false)
        let dana = people.addSpeaker(embedding: voice(2), label: "Dana Example", isHost: false)
        people.addCallName(id: frank, callName: "Francis K.")

        let byName = CallVoiceEnrollment.suggestion(forCallName: "Francis K.", embedding: voice(2), taken: [], registry: people)
        let byVoice = CallVoiceEnrollment.suggestion(forCallName: "D. E.", embedding: voice(2), taken: [], registry: people)
        let takenVoice = CallVoiceEnrollment.suggestion(forCallName: "D. E.", embedding: voice(2), taken: [dana], registry: people)

        #expect(byName?.id == frank)
        #expect(byVoice?.id == dana)
        #expect(takenVoice == nil)
    }
}
