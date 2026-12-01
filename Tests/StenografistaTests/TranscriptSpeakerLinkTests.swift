import Foundation
@testable import Stenografista
import Testing

@Test func speakerLinksKeepDistinctLabelsWhenNamesMatch() throws {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("speaker-links-\(UUID().uuidString).srt")
    defer { try? FileManager.default.removeItem(at: path) }
    try """
    1
    00:00:02,000 --> 00:00:04,000
    [S1] First.

    2
    00:00:10,000 --> 00:00:12,000
    [S2] Second.

    3
    00:00:15,000 --> 00:00:16,000
    [Host] Legacy owner.
    """.write(to: path, atomically: true, encoding: .utf8)
    let html = TranscriptRenderer.render(
        from: path.path, speakerNames: ["Speaker 1": "Alex & Sam", "Speaker 2": "Alex & Sam"]
    )
    #expect(html.contains("href=\"speaker:S1\""))
    #expect(html.contains("href=\"speaker:S2\""))
    #expect(html.contains("[Alex &amp; Sam]"))
    #expect(html.contains("data-speaker=\"S2\" data-start=\"10.0\""))
    #expect(html.contains("data-speaker=\"You\" data-start=\"15.0\""))
    #expect(html.contains("href=\"speaker:You\""))
    #expect(html.contains("class=\"speaker-link voice-label\" href=\"speaker:S1\">Voice 1</a>"))
    #expect(html.contains("class=\"speaker-link voice-label\" href=\"speaker:S2\">Voice 2</a>"))
    #expect(!html.contains("class=\"speaker-link voice-label\" href=\"speaker:You\""))
}
