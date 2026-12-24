import Foundation
@testable import Stenografista
import Testing

@MainActor @Suite("Summary and transcript of an opened recording")
struct DetailTabsTests {
    @Test(.timeLimit(.minutes(1))) func bug_summaryStaysWhenTheTranscriptIsLoadedLate() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("detail-tabs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, text) in [
            "merged.m4a": "", "summary.md": "The group ships the beta on Monday.",
            "transcript.srt": "1\n00:00:00,000 --> 00:00:02,000\n[You] When do we ship?\n"
        ] {
            try Data(text.utf8).write(to: folder.appendingPathComponent("2026-12-23_10-00-00_\(name)"))
        }
        let app = App(
            config: Config(outputDirectory: folder.path), micMonitor: MockMicMonitor(), factory: MockRecordingFactory(),
            pipeline: nil, errorReporter: MockErrorReporter()
        )
        let library = RecordingManagerWindow(app: app)
        library.buildWindow(tab: .recordings, present: false)
        defer { library.window?.close() }
        try await wait { !library.filteredItems.isEmpty }
        library.updateSelection(itemIndex: 0)
        let recording = try #require(library.selectedItem).mergedPath
        try await wait { content(of: recording, tab: 0) != nil }
        let summary = try #require(content(of: recording, tab: 0))
        RecordingContentCache.invalidate(for: recording)
        RecordingContentCache.set(summary, forKey: RecordingContentCache.key(for: recording, tab: 0))

        for tab in [1, 0] {
            library.segmentedControl.selectedSegment = tab
            library.loadContentForSelectedTab()
        }
        try await wait { content(of: recording, tab: 1) != nil }

        #expect(content(of: recording, tab: 1)?.text.string.contains("When do we ship?") == true)
        #expect(library.contentTextView.string == summary.text.string)
        #expect(summary.text.string.contains("The group ships the beta on Monday."))
    }

    private func content(of recording: String, tab: Int) -> DetailContent? {
        RecordingContentCache.get(forKey: RecordingContentCache.key(for: recording, tab: tab))
    }

    private func wait(until isReady: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(20)
        while !isReady(), Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
    }
}
