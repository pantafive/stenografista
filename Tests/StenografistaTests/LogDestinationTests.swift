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
        let words = String(repeating: "The group agreed on the release date. ", count: 5)
        let transcript = TranscriptionResult(
            segments: [TranscriptSegment(speaker: "You", startTime: 0, endTime: 1, text: words, words: [])], speakers: ["You"], duration: 1
        )
        let text = try await logText(until: "Wrote summary") { dir in
            let mergedPath = dir + "/2026-12-21_10-00-00_merged.m4a"
            _ = try await summarizer.summarize(transcript, for: mergedPath)
            #expect(RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))?.title == engine.stubbedSummary)
        }
        #expect(text.contains("Wrote summary"))
        #expect(!text.contains(engine.stubbedSummary))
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
