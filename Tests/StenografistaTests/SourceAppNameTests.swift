import Foundation
@testable import Stenografista
import Testing

@Suite("A recording names the app of its call, not the id of the app")
struct SourceAppNameTests {
    static let stored: [(bundleID: String, name: String, shown: String?)] = [
        ("com.apple.finder.helper", "com.apple.finder.helper", "Finder"),
        ("com.apple.finder.helper.renderer", "com.apple.finder", "Finder"),
        ("com.apple.finder", "", "Finder"),
        ("com.example.removed-app.helper", "com.example.removed-app.helper", "Removed-app"),
        ("com.apple.finder", "Files", "Files"),
        ("us.zoom.xos", "zoom.us", "zoom.us"),
        ("", "", nil)
    ]

    @Test(arguments: stored)
    func savedRecordingShowsTheAppEverywhere(bundleID: String, name: String, shown: String?) async throws {
        let folder = NSTemporaryDirectory() + "source-app-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let mergedPath = folder + "/2026-12-11_15-33-00_merged.m4a"
        let metaPath = PathUtils.metaPath(for: mergedPath)
        try Data().write(to: URL(fileURLWithPath: mergedPath))
        try RecordingMetadataStore.save(
            RecordingMetadata(sourceApp: .init(bundleID: bundleID, name: name), createdAt: Date()), to: metaPath
        )
        let file = try Data(contentsOf: URL(fileURLWithPath: metaPath))

        let item = try #require(RecordingItem.scanLibrary(folder, capturing: [:]).first)
        #expect(item.sourceAppName == shown)

        let rows = await RecordingManagerWindow.infoRows(
            item: item, metadata: RecordingMetadataStore.load(from: metaPath), speakers: nil, retentionDays: 0
        )
        #expect(rows.first { $0.label == "App" }?.value == shown)

        var config = Config(transcriptionEnabled: false, summaryEnabled: false)
        config.workdirOverride = folder
        let app = App(config: config, micMonitor: MockMicMonitor(), factory: MockRecordingFactory())
        let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_recordings","arguments":{}}}"#
        let answer = await withCheckedContinuation { continuation in
            MCPServer(app: app).handleMessage(Data(request.utf8)) { continuation.resume(returning: $0) }
        }
        let text = try #require(answer.flatMap { String(data: $0, encoding: .utf8) })
        #expect(text.contains("2026-12-11_15-33-00"))
        #expect(text.contains("source_app") == (shown != nil))
        if let shown { #expect(text.contains(#"\"\#(shown)\""#)) }

        #expect(try Data(contentsOf: URL(fileURLWithPath: metaPath)) == file)
    }

    @Test func newRecordingNeverGetsTheIdAsAName() {
        #expect(AudioProcessQuery.appName(bundleID: "com.apple.finder.helper") == "Finder")
        #expect(AudioProcessQuery.appName(bundleID: "com.example.removed.helper") == "Removed")
    }

    @Test(arguments: ["com.apple.finder.modulehost", "com.apple.finder.audio.service", "com.apple.finder.audio.helper.gpu"])
    func partOfAnAppIsNamedAfterTheApp(bundleID: String) {
        #expect(AudioProcessQuery.appName(bundleID: bundleID) == "Finder")
    }

    @Test(arguments: [("com.apple.removed", "Removed"), ("com.example.meetings.modulehost", "Modulehost"), ("example.notes", "Notes")])
    func appThatIsNotInstalledIsNamedAfterItsId(bundleID: String, name: String) {
        #expect(AudioProcessQuery.appName(bundleID: bundleID) == name)
    }

    @Test func nameIsTheOneFinderShowsWithoutTheExtension() {
        #expect(AudioProcessQuery.appName(bundleID: "com.apple.VoiceMemos") == "Voice Memos")
    }
}
