import Foundation
@testable import Stenografista
import Testing

@Test func transcriptPagesPreserveMultibyteTextAcrossBoundary() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let first = String(repeating: "а", count: 4095)
    let second = "🎙 Подкаст"
    try (first + second).write(to: file, atomically: true, encoding: .utf8)

    func page(at offset: Int) throws -> [String: Any] {
        let (text, failed) = MCPServer.transcriptPage(path: file.path, offset: offset)
        try #require(!failed)
        return try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }
    let initial = try page(at: 0)
    #expect(initial["text"] as? String == first)
    let next = try #require(initial["next_offset_bytes"] as? Int)
    let final = try page(at: next)
    #expect(final["text"] as? String == second)
    #expect(final["next_offset_bytes"] == nil)
    #expect(MCPServer.transcriptPage(path: file.path, offset: next + 1).1)
}
