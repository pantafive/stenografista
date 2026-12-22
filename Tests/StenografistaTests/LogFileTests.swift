import Foundation
@testable import Stenografista
import Testing

@Suite("Log file")
final class LogFileTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { folder.appendingPathComponent("app.log") }

    deinit { try? FileManager.default.removeItem(at: folder) }

    @Test func bug_logKeepsOnlyItsRecentLines() throws {
        let log = try #require(LogFile(path: file.path, sizeLimit: 1000))

        for number in 100..<1000 { log.append(Data("line \(number)\n".utf8)) }

        let text = try String(contentsOf: file, encoding: .utf8)
        let kept = text.split(separator: "\n").map(String.init)
        #expect(text.utf8.count <= 1000)
        #expect(kept.count > 50)
        #expect(kept == (1000 - kept.count..<1000).map { "line \($0)" })
    }

    @Test func bug_oversizedLogShrinksWithTheNextLine() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data((1000..<9000).map { "line \($0)\n" }.joined().utf8).write(to: file)

        try #require(LogFile(path: file.path, sizeLimit: 1000)).append(Data("line 9000\n".utf8))

        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.utf8.count <= 1000)
        #expect(text.hasSuffix("line 8999\nline 9000\n"))
    }

    @Test func logContinuesAfterARestart() throws {
        for line in ["first\n", "second\n"] {
            try #require(LogFile(path: file.path)).append(Data(line.utf8))
        }

        #expect(try String(contentsOf: file, encoding: .utf8) == "first\nsecond\n")
    }
}
