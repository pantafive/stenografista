import Foundation

public struct AutoRecordDecision: Equatable, Sendable {
    public let text: String
    public let date: Date

    public init(text: String, date: Date = Date()) {
        self.text = text
        self.date = date
    }

    public func menuTitle(timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        return "Last: \(formatter.string(from: date)) — \(text)"
    }

    static func excludedApp(_ name: String) -> String { "mic held by \(name), excluded app" }
    static func consentTimedOut(after seconds: TimeInterval) -> String {
        "call not recorded, no answer within \(Int(seconds)) s"
    }
    static let consentDeclined = "call not recorded, Ignore chosen"
    static func excludedAndDiscarded(_ name: String) -> String { "\(name) excluded, recording discarded" }
    static let graceCancelled = "mic came back at call end, recording continues"
    static let graceActivityIgnored = "mic activity at call end ignored, no call app on the mic"
    static func held(_ apps: [String]) -> String {
        "recording held, \(apps.joined(separator: ", ")) still playing audio"
    }
}
