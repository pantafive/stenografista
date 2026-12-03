import Foundation
@testable import Stenografista
import Testing

@Suite("Day title formatter cache")
struct DayTitleCacheTests {
    @Test("Each calendar keeps its own time zone after the formatter is cached")
    func timeZonesStaySeparate() throws {
        let day = Date(timeIntervalSince1970: 1_780_000_000)
        let now = day.addingTimeInterval(400 * 86_400)
        for zone in ["UTC", "Pacific/Kiritimati", "UTC"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try #require(TimeZone(identifier: zone))
            let fresh = DateFormatter()
            fresh.calendar = calendar
            fresh.timeZone = calendar.timeZone
            fresh.setLocalizedDateFormatFromTemplate("dMMMMyyyy")
            #expect(RecordingGroup.dayTitle(day, now: now, calendar: calendar) == fresh.string(from: day))
        }
    }
}
