import Foundation

struct CaptureWatch {
    static let patience: TimeInterval = 4
    static let proof: TimeInterval = 0.25
    static let openInterval: TimeInterval = 30
    static let renewInterval: TimeInterval = 60

    enum Verdict {
        case undecided
        case spareHearsMore
        case mainIsDead
    }

    private var quietSince: TimeInterval
    private var spareTriedAt: TimeInterval?
    private var spareHeardSince: TimeInterval?
    private var spareAloneSince: TimeInterval?

    init(startedAt: TimeInterval) {
        quietSince = startedAt
    }

    var spareHearsMore: Bool { spareHeardSince != nil }

    func needsSpare(at now: TimeInterval, hasSpare: Bool) -> Bool {
        guard now - quietSince >= Self.patience else { return false }
        guard let spareTriedAt else { return true }
        return now - spareTriedAt >= (hasSpare ? Self.renewInterval : Self.openInterval)
    }

    mutating func expectedNoAudio(at now: TimeInterval) {
        quietSince = now
    }

    mutating func triedSpare(at now: TimeInterval) {
        spareTriedAt = now
        spareHeardSince = nil
        spareAloneSince = nil
    }

    mutating func mainDelivered(sound: Bool, at now: TimeInterval) {
        spareAloneSince = nil
        guard sound else { return }
        quietSince = now
        spareHeardSince = nil
    }

    mutating func spareDelivered(sound: Bool, at now: TimeInterval) -> Verdict {
        let aloneSince = spareAloneSince ?? now
        spareAloneSince = aloneSince
        if sound, spareHeardSince == nil { spareHeardSince = now }
        if now - min(aloneSince, spareHeardSince ?? now) >= Self.proof { return .mainIsDead }
        return spareHearsMore ? .spareHearsMore : .undecided
    }
}
