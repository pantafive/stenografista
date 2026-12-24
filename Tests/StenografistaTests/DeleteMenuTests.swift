import AppKit
@testable import Stenografista
import Testing

@MainActor @Suite("Delete Recording in the right-click menu")
struct DeleteMenuTests {
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func bug_recordingCannotBeDeletedWhileItsSidesAreMergedAgain(isMerging: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("delete-menu-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for side in ["mic", "system"] {
            try Data().write(to: folder.appendingPathComponent("2026-12-23_10-00-00_\(side).wav"))
        }
        let pipeline = MockPostRecordingPipeline()
        pipeline.status = MockPostRecordingPipeline.statusOf(
            folder.path + "/2026-12-23_10-00-00_merged.m4a", isMerging: isMerging)
        let app = App(
            config: Config(outputDirectory: folder.path), micMonitor: MockMicMonitor(), factory: MockRecordingFactory(),
            pipeline: pipeline, errorReporter: MockErrorReporter()
        )
        let library = RecordingManagerWindow(app: app)
        library.buildWindow(tab: .recordings, present: false)
        defer { library.window?.close() }
        let deadline = Date().addingTimeInterval(20)
        while library.filteredItems.isEmpty, Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }

        #expect(try isDeleteOffered(for: library.filteredItems, in: library) == !isMerging)
    }

    private func isDeleteOffered(for items: [RecordingItem], in library: RecordingManagerWindow) throws -> Bool {
        let table = try #require(library.tableView)
        let window = try #require(library.window)
        let recording = try #require(items.first)
        window.contentView?.layoutSubtreeIfNeeded()
        let row = try #require((0..<table.numberOfRows).first { library.item(atRow: $0)?.mergedPath == recording.mergedPath })
        let bounds = table.rect(ofRow: row)
        let click = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: table.convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let menu = try #require(table.menu(for: click))
        library.menuNeedsUpdate(menu)
        return try #require(menu.items.first { $0.title.hasPrefix("Delete Recording") }).isEnabled
    }
}
