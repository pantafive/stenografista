import FluidAudio
import Foundation
@testable import Stenografista
// swiftlint:disable force_unwrapping
import Testing

// MARK: - Helpers

private func makeEmbedding(seed: UInt64) -> [Float] {
    var rng = seed
    var v = (0..<256).map { _ -> Float in
        rng = rng &* 6364136223846793005 &+ 1442695040888963407
        return Float(Int64(bitPattern: rng >> 33)) / Float(Int32.max)
    }
    let norm = sqrt(v.reduce(Float(0)) { $0 + $1 * $1 })
    guard norm > 1e-10 else { return v }
    v = v.map { $0 / norm }
    return v
}

private func perturbedEmbedding(base: [Float], scale: Float = 0.05, seed: UInt64 = 0xDEADBEEF) -> [Float] {
    var rng: UInt64 = seed
    let v = base.map { x -> Float in
        rng = rng &* 6364136223846793005 &+ 1442695040888963407
        let noise = Float(Int64(bitPattern: rng >> 33)) / Float(Int32.max) * scale
        return x + noise
    }
    let norm = sqrt(v.reduce(Float(0)) { $0 + $1 * $1 })
    guard norm > 1e-10 else { return v }
    return v.map { $0 / norm }
}

private func tempPath() -> String {
    NSTemporaryDirectory() + "speaker_registry_\(UUID().uuidString).json"
}

private func cosine(_ a: [Float], _ b: [Float]) -> Float {
    1.0 - SpeakerUtilities.cosineDistance(a, b)
}

private func vectorSimilar(to base: [Float], targetSim: Float, seed: UInt64) -> [Float] {
    let other = makeEmbedding(seed: seed)
    let dot = zip(base, other).reduce(Float(0)) { $0 + $1.0 * $1.1 }
    var orth = zip(base, other).map { $1 - dot * $0 }
    let norm = sqrt(orth.reduce(Float(0)) { $0 + $1 * $1 })
    orth = orth.map { $0 / norm }
    let w = sqrt(max(0, 1 - targetSim * targetSim))
    return zip(base, orth).map { targetSim * $0 + w * $1 }
}

// MARK: - Basic CRUD

@Test func testAddSpeaker() {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let emb = makeEmbedding(seed: 1)
    let id = registry.addSpeaker(embedding: emb, label: "Alice", isHost: false)

    let all = registry.allSpeakers()
    #expect(all.count == 1)
    #expect(all[0].id == id)
    #expect(all[0].label == "Alice")
    #expect(all[0].fingerprints.count == 1)
    #expect(!all[0].isHost)
}

@Test func testAddSpeakerWithoutEmbedding() {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let id = registry.addSpeaker(embedding: [], label: "NoVoice", isHost: false)

    let entry = registry.speaker(byId: id)
    #expect(entry != nil)
    #expect(entry!.fingerprints.isEmpty)
    #expect(registry.matchSpeaker(embedding: makeEmbedding(seed: 2)) == nil)
}

@Test func testMatchSpeaker() {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let base = makeEmbedding(seed: 2)
    _ = registry.addSpeaker(embedding: base, label: "Alice", isHost: false)

    let similar = perturbedEmbedding(base: base, scale: 0.05)
    let result = registry.matchSpeaker(embedding: similar)
    #expect(result != nil)
    #expect(result!.similarity >= 0.72)
}

@Test func testMatchSpeakerNoMatch() {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let emb1 = makeEmbedding(seed: 3)
    _ = registry.addSpeaker(embedding: emb1, label: "Alice", isHost: false)

    let dissimilar = makeEmbedding(seed: 951)
    let result = registry.matchSpeaker(embedding: dissimilar)
    if let r = result {
        #expect(r.similarity < 0.72, "Expected no match above threshold but got \(r.similarity)")
    }
}

@Test func testMatchSpeakerSkipsHost() {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let base = makeEmbedding(seed: 4)
    _ = registry.addSpeaker(embedding: base, label: nil, isHost: true)

    #expect(registry.matchSpeaker(embedding: base) == nil)
}

@Test func testMatchUsesBestFingerprint() {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let voiceA = makeEmbedding(seed: 5)
    let voiceB = makeEmbedding(seed: 600)
    let id = registry.addSpeaker(embedding: voiceB, label: "Alice", isHost: false)
    registry.addFingerprint(id: id, embedding: voiceA)

    let probe = perturbedEmbedding(base: voiceA, scale: 0.05)
    let result = registry.matchSpeaker(embedding: probe)
    #expect(result != nil)
    #expect(result!.entry.id == id)
    #expect(result!.similarity >= 0.72)
}

// MARK: - Fingerprints

@Test func testAddFingerprint() {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let id = registry.addSpeaker(embedding: makeEmbedding(seed: 6), label: "Alice", isHost: false)

    registry.addFingerprint(id: id, embedding: makeEmbedding(seed: 700))

    let entry = registry.speaker(byId: id)!
    #expect(entry.fingerprints.count == 2)
    #expect(entry.recordingCount == 2)
}

@Test func testAddFingerprintDeduplicates() {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let emb = makeEmbedding(seed: 7)
    let id = registry.addSpeaker(embedding: emb, label: "Alice", isHost: false)

    registry.addFingerprint(id: id, embedding: emb)

    let entry = registry.speaker(byId: id)!
    #expect(entry.fingerprints.count == 1)
    #expect(entry.recordingCount == 2)
}

@Test func testAddFingerprintCap() {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let id = registry.addSpeaker(embedding: makeEmbedding(seed: 8), label: "Alice", isHost: false)

    for i in 0..<(SpeakerRegistry.maxFingerprints + 10) {
        registry.addFingerprint(id: id, embedding: makeEmbedding(seed: 1000 + UInt64(i)))
    }

    let entry = registry.speaker(byId: id)!
    #expect(entry.fingerprints.count == SpeakerRegistry.maxFingerprints)
}

@Test func testAddFingerprintWrongDimensionSkipped() {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let id = registry.addSpeaker(embedding: makeEmbedding(seed: 9), label: "Alice", isHost: false)

    registry.addFingerprint(id: id, embedding: [1.0, 2.0, 3.0])

    let entry = registry.speaker(byId: id)!
    #expect(entry.fingerprints.count == 1)
    #expect(entry.recordingCount == 1)
}

// MARK: - Label / Color / Remove / Lookup

@Test func testSetLabel() {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let id = registry.addSpeaker(embedding: makeEmbedding(seed: 10), label: "Alicia", isHost: false)

    registry.setLabel(id: id, label: "Bob")

    let entry = registry.speaker(byId: id)!
    #expect(entry.label == "Bob")
}

@Test func testRemoveSpeaker() {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let id = registry.addSpeaker(embedding: makeEmbedding(seed: 11), label: "Alice", isHost: false)
    #expect(registry.allSpeakers().count == 1)

    registry.removeSpeaker(id: id)
    #expect(registry.allSpeakers().isEmpty)
}

@Test func testSpeakerById() {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let emb = makeEmbedding(seed: 12)
    let id = registry.addSpeaker(embedding: emb, label: "Carol", isHost: false)

    let found = registry.speaker(byId: id)
    #expect(found != nil)
    #expect(found!.label == "Carol")

    let notFound = registry.speaker(byId: UUID())
    #expect(notFound == nil)
}

// MARK: - Persistence & Migration

@Test func testPersistence() {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let emb = makeEmbedding(seed: 13)
    let id: UUID
    do {
        let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
        id = registry.addSpeaker(embedding: emb, label: "Dave", isHost: false)
        registry.flushPendingSaves()
    }

    let registry2 = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let reloaded = registry2.speaker(byId: id)
    #expect(reloaded != nil)
    #expect(reloaded!.label == "Dave")
    #expect(reloaded!.fingerprints.count == 1)
    #expect(reloaded!.recordingCount == 1)
}

@Test func testModelIdInvalidation() throws {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let emb = makeEmbedding(seed: 14)
    let embJSON = emb.map { "\($0)" }.joined(separator: ",")
    let id = UUID().uuidString
    let staleEntry = """
    [{"embedding":[\(embJSON)],"id":"\(id)","isHost":false,"label":"Old",\
    "lastUpdated":"2026-01-01T00:00:00Z","modelId":"wespeaker_v0_stale",\
    "recordingCount":1,"updateCount":1}]
    """
    try Data(staleEntry.utf8).write(to: URL(fileURLWithPath: path))

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    #expect(registry.allSpeakers().isEmpty)
}

@Test func testLegacyEmbeddingDecodesAsFingerprint() throws {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let emb = makeEmbedding(seed: 15)
    let embJSON = emb.map { "\($0)" }.joined(separator: ",")
    let modelId = SpeakerRegistry.currentModelId
    let legacy = """
    [{"embedding":[\(embJSON)],"id":"\(UUID().uuidString)","isHost":false,"label":"Alice",\
    "lastUpdated":"2026-01-01T00:00:00Z","modelId":"\(modelId)",\
    "recordingCount":3,"updateCount":3}]
    """
    try Data(legacy.utf8).write(to: URL(fileURLWithPath: path))

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let all = registry.allSpeakers()
    #expect(all.count == 1)
    #expect(all[0].fingerprints.count == 1)
    #expect(cosine(all[0].fingerprints[0], emb) > 0.999)
}

@Test func testLegacyMigrationAbsorbsTwinsAndDropsRest() throws {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let modelId = SpeakerRegistry.currentModelId
    let aliceVoice = makeEmbedding(seed: 16)
    let twinVoice = vectorSimilar(to: aliceVoice, targetSim: 0.85, seed: 601)
    let strangerVoice = makeEmbedding(seed: 999)

    func entryJSON(_ emb: [Float], label: String?, recs: Int) -> String {
        let embJSON = emb.map { "\($0)" }.joined(separator: ",")
        let labelPart = label.map { "\"label\":\"\($0)\"," } ?? ""
        return """
        {"embedding":[\(embJSON)],"id":"\(UUID().uuidString)","isHost":false,\(labelPart)\
        "lastUpdated":"2026-01-01T00:00:00Z","modelId":"\(modelId)",\
        "recordingCount":\(recs),"updateCount":\(recs)}
        """
    }
    let json = "[" + [
        entryJSON(aliceVoice, label: "Alice", recs: 1),
        entryJSON(twinVoice, label: nil, recs: 11),
        entryJSON(strangerVoice, label: nil, recs: 1)
    ].joined(separator: ",") + "]"
    try Data(json.utf8).write(to: URL(fileURLWithPath: path))

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let all = registry.allSpeakers()

    #expect(all.count == 1)
    #expect(all[0].label == "Alice")
    #expect(all[0].fingerprints.count == 2)
    #expect(all[0].recordingCount == 12)

    let probe = vectorSimilar(to: twinVoice, targetSim: 0.9, seed: 602)
    #expect(cosine(probe, aliceVoice) < 0.85)
    let match = registry.matchSpeaker(embedding: probe)
    #expect(match != nil)
    #expect(match!.entry.label == "Alice")
    #expect(match!.similarity >= 0.85)
}

@Test func testMigrationIsStable() throws {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let modelId = SpeakerRegistry.currentModelId
    let voice = makeEmbedding(seed: 17)
    let embJSON = voice.map { "\($0)" }.joined(separator: ",")
    let json = """
    [{"embedding":[\(embJSON)],"id":"\(UUID().uuidString)","isHost":false,\
    "lastUpdated":"2026-01-01T00:00:00Z","modelId":"\(modelId)",\
    "recordingCount":5,"updateCount":5}]
    """
    try Data(json.utf8).write(to: URL(fileURLWithPath: path))

    do {
        let first = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
        #expect(first.allSpeakers().isEmpty)
        first.flushPendingSaves()
    }
    let second = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    #expect(second.allSpeakers().isEmpty)
}

@Test func testHostMigration() throws {
    let regPath = tempPath()
    let vpPath = tempPath()
    defer {
        try? FileManager.default.removeItem(atPath: regPath)
        try? FileManager.default.removeItem(atPath: vpPath)
    }

    let emb = makeEmbedding(seed: 18)
    let embJSON = emb.map { "\($0)" }.joined(separator: ",")
    let modelId = SpeakerRegistry.currentModelId
    let vpJSON = """
    {"embedding":[\(embJSON)],"lastUpdated":"2026-01-01T00:00:00Z","modelId":"\(modelId)","updateCount":3}
    """
    try Data(vpJSON.utf8).write(to: URL(fileURLWithPath: vpPath))

    let registry = SpeakerRegistry(storagePath: regPath, hostVoiceprintPath: vpPath)
    let all = registry.allSpeakers()
    #expect(all.count == 1)
    #expect(all[0].isHost)
    #expect(all[0].fingerprints.count == 1)
    #expect(all[0].recordingCount == 3)
    #expect(all[0].modelId == modelId)
}

// MARK: - Merge

@Test func testMergeSpeakers() {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let embA = makeEmbedding(seed: 20)
    let embB = makeEmbedding(seed: 21)
    let idA = registry.addSpeaker(embedding: embA, label: "Alice", isHost: false)
    let idB = registry.addSpeaker(embedding: embB, label: "Alise", isHost: false)
    registry.addFingerprint(id: idB, embedding: makeEmbedding(seed: 22))

    let targetBefore = registry.speaker(byId: idA)!
    let sourceBefore = registry.speaker(byId: idB)!
    let expectedRecordingCount = targetBefore.recordingCount + sourceBefore.recordingCount
    let expectedFingerprints = targetBefore.fingerprints.count + sourceBefore.fingerprints.count

    registry.mergeSpeakers(from: idB, into: idA)

    #expect(registry.speaker(byId: idB) == nil)

    let merged = registry.speaker(byId: idA)
    #expect(merged != nil)
    #expect(merged!.fingerprints.count == expectedFingerprints)
    #expect(merged!.recordingCount == expectedRecordingCount)
    #expect(merged!.label == "Alice")
}

@Test func testMergeSpeakersLabelInheritance() {
    let path = tempPath()
    defer { try? FileManager.default.removeItem(atPath: path) }

    let registry = SpeakerRegistry(storagePath: path, hostVoiceprintPath: "/nonexistent")
    let idTarget = registry.addSpeaker(embedding: makeEmbedding(seed: 30), label: nil, isHost: false)
    let idSource = registry.addSpeaker(embedding: makeEmbedding(seed: 31), label: "Bob", isHost: false)

    registry.mergeSpeakers(from: idSource, into: idTarget)

    let merged = registry.speaker(byId: idTarget)
    #expect(merged != nil)
    #expect(merged!.label == "Bob")
    #expect(registry.speaker(byId: idSource) == nil)
}
// swiftlint:enable force_unwrapping
