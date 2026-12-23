import Foundation

public struct EndedCall: Equatable, Sendable {
    public let appName: String
    public let endedAt: Date

    public func menuTitle(now: Date) -> String {
        let elapsed = now.timeIntervalSince(endedAt)
        let when = elapsed < 60 ? "just now" : "\(RecordingCellView.minutesText(elapsed)) ago"
        return "\(appName) call ended \(when) \u{2014} still\u{00A0}recording"
    }
}

struct CallWatch {
    private struct Call {
        let app: TriggeringApp
        var micReleasedAt: Date?
    }

    private let excludedApps: Set<String>
    private var calls: [Call] = []
    private(set) var endedCall: EndedCall?

    init(excludedApps: Set<String> = []) {
        self.excludedApps = excludedApps
    }

    mutating func observe(micApps: [TriggeringApp], playingApps: Set<String>, callAudioHeardAt: Date?, now: Date) {
        let onMic = micApps.filter { !TapScope.families(of: [$0.bundleID], excluding: excludedApps).isEmpty }
        let known = calls.map(\.app)
        calls += onMic.filter { !known.contains($0) }.map { Call(app: $0) }
        let silentFor = callAudioHeardAt.map { now.timeIntervalSince($0) } ?? .infinity

        var ongoing: [Call] = []
        var ended: [EndedCall] = []
        for var call in calls {
            call.micReleasedAt = onMic.contains(call.app) ? nil : call.micReleasedAt ?? now
            if let releasedAt = call.micReleasedAt, !MicReleasePolicy.shouldHold(
                callApps: [call.app.bundleID], playingApps: playingApps,
                releasedFor: now.timeIntervalSince(releasedAt), silentFor: silentFor
            ) {
                ended.append(EndedCall(appName: call.app.name, endedAt: releasedAt))
            } else {
                ongoing.append(call)
            }
        }
        calls = ongoing
        endedCall = ongoing.isEmpty ? ended.max { $0.endedAt < $1.endedAt } ?? endedCall : nil
    }
}
