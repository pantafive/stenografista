import Foundation
@testable import Stenografista
import Testing

@Suite(.serialized) struct LogDestinationTests {
    @Test func configuredFileReceivesLaterLines() async throws {
        let marker = "marker-\(UUID().uuidString)"
        let text = try await logText(until: marker) { _ in Log.info(marker, tag: "Test") }
        #expect(text.contains("[Test] \(marker)"))
    }

    @Test func bug_titleOfARecordingStaysOutOfTheLog() async throws {
        let engine = MockSummaryEngine()
        engine.stubbedSummary = "Title \(UUID().uuidString)"
        let summarizer = Summarizer(engine: engine)
        let pipeline = PostRecordingPipeline(
            transcriber: nil, summarizer: summarizer, mlxEngine: nil, errorReporter: MockErrorReporter(),
            hostVoiceprint: HostVoiceprintManager(storagePath: NSTemporaryDirectory() + UUID().uuidString)
        )
        let text = try await logText(until: "Title generated") { dir in
            summarizer.generateTitleAsync("The group agreed on the release date.", for: dir + "/2026-12-21_10-00-00_merged.m4a")
        }
        #expect(text.contains("Title generated"))
        #expect(!text.contains(engine.stubbedSummary))
        withExtendedLifetime(pipeline) { /* wires the log to the summarizer */ }
    }

    @Test func bug_nameOfAnImportedFileStaysOutOfTheLog() async throws {
        let name = UUID().uuidString
        let text = try await logText(until: "[Import]") { dir in
            let file = URL(fileURLWithPath: dir).appendingPathComponent("\(name).txt")
            try Data("notes".utf8).write(to: file)
            await withCheckedContinuation { imported in
                MediaImportCoordinator().importFiles([file], into: dir) { _ in imported.resume() }
            }
        }
        #expect(text.contains("[Import]"))
        #expect(!text.contains(name))
    }

    private func logText(until marker: String, _ work: (_ dir: String) async throws -> Void) async throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("nested/tool.log").path
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Log.configure(file: path)
        defer { Log.configure(file: nil) }
        try await work(dir.path)
        var text = ""
        for _ in 0..<100 {
            text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            if text.contains(marker) { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        return text
    }
}
