import Foundation
@testable import Stenografista

public final class MockSpeakerRegistry: SpeakerRegistering, @unchecked Sendable {
    // MARK: - Stubbed State

    public var entries: [SpeakerEntry] = []
    public var matchResult: (SpeakerEntry, Float)?

    // MARK: - Call Tracking

    public var addSpeakerCalls: [(embedding: [Float], label: String?, isHost: Bool)] = []
    public var addFingerprintCalls: [(id: UUID, embedding: [Float])] = []
    public var setLabelCalls: [(id: UUID, label: String?)] = []
    public var setColorCalls: [(id: UUID, color: String?)] = []
    public var removeSpeakerCalls: [UUID] = []
    public var mergeSpeakersCalls: [(sourceId: UUID, targetId: UUID)] = []

    public init() { /* no-op */ }

    // MARK: - SpeakerRegistering

    public func matchSpeaker(embedding _: [Float]) -> (entry: SpeakerEntry, similarity: Float)? {
        matchResult
    }

    @discardableResult
    public func addSpeaker(embedding: [Float], label: String?, isHost: Bool) -> UUID {
        addSpeakerCalls.append((embedding: embedding, label: label, isHost: isHost))
        let id = UUID()
        let entry = SpeakerEntry(
            id: id,
            label: label,
            fingerprints: embedding.isEmpty ? [] : [embedding],
            updateCount: 1,
            lastUpdated: Date(),
            recordingCount: 1,
            isHost: isHost,
            modelId: nil,
            color: nil
        )
        entries.append(entry)
        return id
    }

    public func addFingerprint(id: UUID, embedding: [Float]) {
        addFingerprintCalls.append((id: id, embedding: embedding))
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            entries[idx].fingerprints.append(embedding)
        }
    }

    public func addCallName(id: UUID, callName: String) {
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            entries[idx].callNames.append(callName)
        }
    }

    public func removeCallName(id: UUID, callName: String) {
        let key = SpeakerRegistry.callNameKey(callName)
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            entries[idx].callNames.removeAll { SpeakerRegistry.callNameKey($0) == key }
        }
    }

    public func clearFingerprints(id: UUID) {
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            entries[idx].fingerprints = []
        }
    }

    public func setLabel(id: UUID, label: String?) {
        setLabelCalls.append((id: id, label: label))
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            entries[idx].label = label
        }
    }

    public func setColor(id: UUID, color: String?) {
        setColorCalls.append((id: id, color: color))
        if let idx = entries.firstIndex(where: { $0.id == id }) {
            entries[idx].color = color
        }
    }

    public func removeSpeaker(id: UUID) {
        removeSpeakerCalls.append(id)
        entries.removeAll { $0.id == id }
    }

    public func restoreSpeakers(_ restored: [SpeakerEntry]) {
        for entry in restored {
            entries.removeAll { $0.id == entry.id }
            entries.append(entry)
        }
    }

    public func mergeSpeakers(from sourceId: UUID, into targetId: UUID) {
        mergeSpeakersCalls.append((sourceId: sourceId, targetId: targetId))
        entries.removeAll { $0.id == sourceId }
    }

    public func allSpeakers() -> [SpeakerEntry] {
        entries
    }

    public func speaker(byId id: UUID) -> SpeakerEntry? {
        entries.first { $0.id == id }
    }

    public func flushPendingSaves() { /* no-op */ }
}
