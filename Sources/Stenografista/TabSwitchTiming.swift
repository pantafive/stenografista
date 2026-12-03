#if DEBUG
import AppKit

@preconcurrency @MainActor
public enum TabSwitchTiming {
    public static func run(library directory: String, rounds: Int = 10) async throws -> String {
        var config = Config(outputDirectory: directory, transcriptionEnabled: false, summaryEnabled: false, hostName: "Alice")
        config.workdirOverride = directory
        let reporter = ErrorReporter()
        let pipeline = PostRecordingPipeline.make(config: config, errorReporter: reporter)
        let app = App(config: config, micMonitor: MicMonitor(config: config), factory: DefaultRecordingFactory(),
                      pipeline: pipeline, errorReporter: reporter)
        let library = RecordingManagerWindow(app: app)
        library.buildWindow(tab: .recordings, present: false)
        guard let window = library.window else { throw CocoaError(.fileReadUnknown) }
        let start = Date()
        while library.allItems.count < 2 || library.filteredItems.isEmpty {
            guard Date().timeIntervalSince(start) < 60 else { throw CocoaError(.fileReadUnknown) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        var blocking: [String: [Double]] = [:]
        for _ in 0..<rounds {
            for tab in [RecordingManagerWindow.Tab.imported, .recordings, .people, .recordings] {
                let began = CFAbsoluteTimeGetCurrent()
                library.select(tab)
                let selected = CFAbsoluteTimeGetCurrent()
                window.contentView?.superview?.layoutSubtreeIfNeeded()
                let laidOut = CFAbsoluteTimeGetCurrent()
                window.displayIfNeeded()
                let drawn = CFAbsoluteTimeGetCurrent()
                blocking[tab.title, default: []].append((drawn - began) * 1000)
                blocking[tab.title + " · select", default: []].append((selected - began) * 1000)
                blocking[tab.title + " · layout", default: []].append((laidOut - selected) * 1000)
                blocking[tab.title + " · draw", default: []].append((drawn - laidOut) * 1000)
                try await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        let lines = blocking.keys.sorted().map { key -> String in
            let values = blocking[key, default: []].sorted()
            let median = values[values.count / 2]
            return String(format: "%@: median %.1f ms, max %.1f ms (n=%d)", key, median, values.last ?? 0, values.count)
        }
        return "items \(library.allItems.count)\n" + lines.joined(separator: "\n")
    }
}
#endif
