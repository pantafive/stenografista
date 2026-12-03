import AppKit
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
    let segments = try SRTParser.parse(contentsOf: path.path).segments
    let content = DetailText.transcript(segments, names: ["Speaker 1": "Alex & Sam", "Speaker 2": "Alex & Sam"], colors: nil)
    var links: [String: [String]] = [:]
    content.text.enumerateAttribute(.link, in: NSRange(location: 0, length: content.text.length)) { value, range, _ in
        guard let url = value as? URL else { return }
        links[url.absoluteString.removingPercentEncoding ?? "", default: []].append(content.text.attributedSubstring(from: range).string)
    }
    #expect(links["speaker:S1"] == ["Alex & Sam"])
    #expect(links["speaker:S2"] == ["Alex & Sam"])
    #expect(links["speaker:You"]?.count == 1)
    #expect(links["time:10.0"] == ["0:10"])
    #expect(links["time:15.0"] == ["0:15"])
    #expect(Set(content.anchors.keys) == ["S1", "S2", "You"])
    #expect(DetailText.voiceLabel("S1") == "Voice 1")
    #expect(DetailText.voiceLabel("S2") == "Voice 2")
}
