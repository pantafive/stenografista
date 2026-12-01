@testable import Stenografista
import Testing

@Test func excludingMicMonitorsDropsFaderKeepsCallApp() {
    let apps = [
        TriggeringApp(bundleID: "dev.pantafive.fader", name: "Fader"),
        TriggeringApp(bundleID: "org.mozilla.firefox", name: "Firefox")
    ]
    let kept = AudioProcessQuery.excludingMicMonitors(apps)
    #expect(kept.map(\.bundleID) == ["org.mozilla.firefox"])
}

@Test func excludingMicMonitorsReturnsEmptyWhenOnlyMonitorPresent() {
    let kept = AudioProcessQuery.excludingMicMonitors([
        TriggeringApp(bundleID: "dev.pantafive.fader", name: "Fader")
    ])
    #expect(kept.isEmpty)
}

@Test func excludingMicMonitorsLeavesRealAppsUntouched() {
    let apps = [
        TriggeringApp(bundleID: "us.zoom.xos", name: "zoom.us"),
        TriggeringApp(bundleID: "com.google.Chrome", name: "Google Chrome")
    ]
    #expect(AudioProcessQuery.excludingMicMonitors(apps).count == 2)
}
