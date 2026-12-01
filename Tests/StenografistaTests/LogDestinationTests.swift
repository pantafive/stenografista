import Foundation
@testable import Stenografista
import Testing

struct LogDestinationTests {
    @Test func configuredFileReceivesLaterLines() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("nested/tool.log").path
        Log.configure(file: path)
        defer { Log.configure(file: nil) }
        let marker = "marker-\(UUID().uuidString)"
        Log.info(marker, tag: "Test")
        var text = ""
        for _ in 0..<100 {
            text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            if text.contains(marker) { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(text.contains("[Test] \(marker)"))
    }
}
