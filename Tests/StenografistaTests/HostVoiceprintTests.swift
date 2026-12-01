import Foundation
@testable import Stenografista
// swiftlint:disable force_unwrapping
import Testing

// MARK: - HostVoiceprintManager Tests

@Test func firstUpdateStoresDirectly() {
    let tempPath = NSTemporaryDirectory() + "test_voiceprint_\(UUID().uuidString).json"
    defer { try? FileManager.default.removeItem(atPath: tempPath) }

    let manager = HostVoiceprintManager(storagePath: tempPath)
    #expect(manager.currentVoiceprint == nil)
    #expect(manager.recordingCount == 0)

    let embedding = makeTestEmbedding(seed: 1)
    manager.updateVoiceprint(with: embedding)

    #expect(manager.currentVoiceprint != nil)
    #expect(manager.recordingCount == 1)

    let stored = manager.currentVoiceprint!
    let normalized = HostVoiceprintManager.l2Normalize(embedding)
    for i in 0..<normalized.count {
        #expect(abs(stored[i] - normalized[i]) < 1e-6, "Mismatch at index \(i)")
    }
}

@Test func emaBlendingProducesWeightedAverage() {
    let tempPath = NSTemporaryDirectory() + "test_voiceprint_\(UUID().uuidString).json"
    defer { try? FileManager.default.removeItem(atPath: tempPath) }

    let manager = HostVoiceprintManager(storagePath: tempPath)

    let emb1 = HostVoiceprintManager.l2Normalize(makeTestEmbedding(seed: 1))
    manager.updateVoiceprint(with: emb1)

    let emb2 = HostVoiceprintManager.l2Normalize(makeTestEmbedding(seed: 2))
    manager.updateVoiceprint(with: emb2)

    #expect(manager.recordingCount == 2)

    let stored = manager.currentVoiceprint!

    var expected = [Float](repeating: 0, count: 256)
    for i in 0..<256 {
        expected[i] = 0.7 * emb1[i] + 0.3 * emb2[i]
    }
    expected = HostVoiceprintManager.l2Normalize(expected)

    for i in 0..<256 {
        #expect(abs(stored[i] - expected[i]) < 1e-5, "EMA mismatch at index \(i): \(stored[i]) vs \(expected[i])")
    }
}

@Test func l2NormalizationProducesUnitVector() {
    let vector: [Float] = [3.0, 4.0, 0.0]
    let normalized = HostVoiceprintManager.l2Normalize(vector)
    let norm = HostVoiceprintManager.l2Norm(normalized)
    #expect(abs(norm - 1.0) < 1e-6)
    #expect(abs(normalized[0] - 0.6) < 1e-6)
    #expect(abs(normalized[1] - 0.8) < 1e-6)
    #expect(abs(normalized[2] - 0.0) < 1e-6)
}

@Test func l2NormalizationHandlesZeroVector() {
    let zero = [Float](repeating: 0, count: 256)
    let result = HostVoiceprintManager.l2Normalize(zero)
    #expect(result == zero)
}

@Test func l2NormComputation() {
    let vector: [Float] = [3.0, 4.0]
    let norm = HostVoiceprintManager.l2Norm(vector)
    #expect(abs(norm - 5.0) < 1e-6)
}

@Test func jsonSaveLoadRoundtrip() {
    let tempPath = NSTemporaryDirectory() + "test_voiceprint_\(UUID().uuidString).json"
    defer { try? FileManager.default.removeItem(atPath: tempPath) }

    let manager1 = HostVoiceprintManager(storagePath: tempPath)
    let embedding = makeTestEmbedding(seed: 42)
    manager1.updateVoiceprint(with: embedding)
    manager1.updateVoiceprint(with: makeTestEmbedding(seed: 43))
    #expect(manager1.recordingCount == 2)

    let manager2 = HostVoiceprintManager(storagePath: tempPath)
    #expect(manager2.recordingCount == 2)
    #expect(manager2.currentVoiceprint != nil)

    let stored1 = manager1.currentVoiceprint!
    let stored2 = manager2.currentVoiceprint!
    for i in 0..<stored1.count {
        #expect(abs(stored1[i] - stored2[i]) < 1e-6, "Roundtrip mismatch at index \(i)")
    }

    let data = try? Data(contentsOf: URL(fileURLWithPath: tempPath))
    let json = (try? data.flatMap { try JSONSerialization.jsonObject(with: $0) }) as? [String: Any]
    let savedModelId = json?["modelId"] as? String
    #expect(savedModelId == HostVoiceprintManager.currentModelId, "modelId not persisted in JSON")
}

@Test func similarityComputationIsCorrect() {
    let tempPath = NSTemporaryDirectory() + "test_voiceprint_\(UUID().uuidString).json"
    defer { try? FileManager.default.removeItem(atPath: tempPath) }

    let manager = HostVoiceprintManager(storagePath: tempPath)

    #expect(manager.similarity(to: makeTestEmbedding(seed: 1)) == nil)

    let embedding = HostVoiceprintManager.l2Normalize(makeTestEmbedding(seed: 1))
    manager.updateVoiceprint(with: embedding)

    let selfSim = manager.similarity(to: embedding)
    #expect(selfSim != nil)
    #expect(abs(selfSim! - 1.0) < 1e-4)

    let otherEmbedding = HostVoiceprintManager.l2Normalize(makeTestEmbedding(seed: 99))
    let otherSim = manager.similarity(to: otherEmbedding)
    #expect(otherSim != nil)
    #expect(otherSim! < 1.0)
}

@Test func noVoiceprintFileDoesNotCrash() {
    let tempPath = NSTemporaryDirectory() + "nonexistent_\(UUID().uuidString).json"
    let manager = HostVoiceprintManager(storagePath: tempPath)
    #expect(manager.currentVoiceprint == nil)
    #expect(manager.recordingCount == 0)
}

@Test func corruptFileHandledGracefully() {
    let tempPath = NSTemporaryDirectory() + "test_voiceprint_\(UUID().uuidString).json"
    defer { try? FileManager.default.removeItem(atPath: tempPath) }

    try? Data("not valid json".utf8).write(to: URL(fileURLWithPath: tempPath))

    let manager = HostVoiceprintManager(storagePath: tempPath)
    #expect(manager.currentVoiceprint == nil)
    #expect(manager.recordingCount == 0)
}

@Test func wrongDimensionEmbeddingIgnoredOnLoad() {
    let tempPath = NSTemporaryDirectory() + "test_voiceprint_\(UUID().uuidString).json"
    defer { try? FileManager.default.removeItem(atPath: tempPath) }

    let modelId = HostVoiceprintManager.currentModelId
    let json = """
    {"embedding":[1.0, 2.0, 3.0],"modelId":"\(modelId)","updateCount":1,"lastUpdated":"2026-01-01T00:00:00Z"}
    """
    try? Data(json.utf8).write(to: URL(fileURLWithPath: tempPath))

    let manager = HostVoiceprintManager(storagePath: tempPath)
    #expect(manager.currentVoiceprint == nil)
    #expect(manager.recordingCount == 0)
}

@Test func modelIdMismatchResetsVoiceprint() {
    let tempPath = NSTemporaryDirectory() + "test_voiceprint_\(UUID().uuidString).json"
    defer { try? FileManager.default.removeItem(atPath: tempPath) }

    let staleEmbedding = [Float](repeating: 0.0625, count: 256)
    let embeddingJSON = staleEmbedding.map { "\($0)" }.joined(separator: ",")
    let json = """
    {"embedding":[\(embeddingJSON)],"modelId":"wespeaker_v1","updateCount":5,"lastUpdated":"2026-01-01T00:00:00Z"}
    """
    try? Data(json.utf8).write(to: URL(fileURLWithPath: tempPath))

    let manager = HostVoiceprintManager(storagePath: tempPath)
    #expect(manager.currentVoiceprint == nil)
    #expect(manager.recordingCount == 0)
}

@Test func legacyVoiceprintWithoutModelIdIsReset() {
    let tempPath = NSTemporaryDirectory() + "test_voiceprint_\(UUID().uuidString).json"
    defer { try? FileManager.default.removeItem(atPath: tempPath) }

    let legacyEmbedding = [Float](repeating: 0.0625, count: 256)
    let embeddingJSON = legacyEmbedding.map { "\($0)" }.joined(separator: ",")
    let json = """
    {"embedding":[\(embeddingJSON)],"updateCount":3,"lastUpdated":"2026-01-01T00:00:00Z"}
    """
    try? Data(json.utf8).write(to: URL(fileURLWithPath: tempPath))

    let manager = HostVoiceprintManager(storagePath: tempPath)
    #expect(manager.currentVoiceprint == nil)
    #expect(manager.recordingCount == 0)
}

@Test func multipleUpdatesConverge() {
    let tempPath = NSTemporaryDirectory() + "test_voiceprint_\(UUID().uuidString).json"
    defer { try? FileManager.default.removeItem(atPath: tempPath) }

    let manager = HostVoiceprintManager(storagePath: tempPath)

    let target = HostVoiceprintManager.l2Normalize(makeTestEmbedding(seed: 7))
    for _ in 0..<10 {
        manager.updateVoiceprint(with: target)
    }

    #expect(manager.recordingCount == 10)
    let stored = manager.currentVoiceprint!
    for i in 0..<256 {
        #expect(abs(stored[i] - target[i]) < 1e-3, "Convergence failed at index \(i)")
    }
}

// MARK: - Test Helpers

private func makeTestEmbedding(seed: UInt64) -> [Float] {
    var rng = seed
    return (0..<256).map { _ in
        rng = rng &* 6364136223846793005 &+ 1442695040888963407
        return Float(Int64(bitPattern: rng >> 33)) / Float(Int32.max)
    }
}
// swiftlint:enable force_unwrapping
