import Foundation

// MARK: - TranscriptRenderer

public enum TranscriptRenderer {
    // MARK: - Public API

    public static func render(
        from path: String,
        speakerNames: [String: String]? = nil,
        speakerColors: [String: String]? = nil
    ) -> String {
        guard let result = try? SRTParser.parse(contentsOf: path) else {
            return emptyStateString("Failed to parse transcript.")
        }
        if result.segments.isEmpty {
            return emptyStateString("Transcript is empty.")
        }

        var parts = [String]()
        parts.reserveCapacity(result.segments.count)
        for seg in result.segments {
            let timeStr = formatTime(seg.startTime)
            let defaultLabel = Summarizer.humanReadableLabel(seg.speaker)
            let speaker = speakerNames?[defaultLabel] ?? defaultLabel
            let escapedSpeaker = HTMLRenderer.escapeHTML(speaker)
            let escapedTime = HTMLRenderer.escapeHTML(timeStr)
            let escapedText = HTMLRenderer.escapeHTML(seg.text)
            let rawLabel = SRTParser.normalizeSpeakerLabel(seg.speaker)
            let encodedLabel = rawLabel.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
            let escapedLabel = HTMLRenderer.escapeHTML(rawLabel)
            let voice = rawLabel == "You" ? "" : " <a class=\"speaker-link voice-label\" href=\"speaker:\(encodedLabel)\">"
                + "\(HTMLRenderer.escapeHTML(voiceLabel(rawLabel)))</a>"

            let colorStyle: String
            if let hex = speakerColors?[defaultLabel] {
                colorStyle = " style=\"color: \(HTMLRenderer.escapeHTML(hex))\""
            } else {
                colorStyle = ""
            }

            parts.append("""
            <div class="segment" data-speaker="\(escapedLabel)" data-start="\(seg.startTime)">\
            <div class="segment-meta"><span\(colorStyle)>\
            <a class="speaker-link" href="speaker:\(encodedLabel)" \
            title="Manage speaker">[\(escapedSpeaker)]</a></span>\(voice)  \(escapedTime)</div>\
            <div class="segment-text">\(escapedText)</div>\
            </div>
            """)
        }
        return parts.joined()
    }

    // MARK: - Helpers

    static func voiceLabel(_ label: String) -> String {
        let normalized = SRTParser.normalizeSpeakerLabel(label)
        let human = Summarizer.humanReadableLabel(normalized)
        if human.hasPrefix("Speaker ") {
            return "Voice " + human.dropFirst("Speaker ".count)
        }
        return human
    }

    private static func formatTime(_ seconds: Double) -> String {
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    private static func emptyStateString(_ text: String) -> String {
        "<div class=\"empty-state\">\(HTMLRenderer.escapeHTML(text))</div>"
    }
}
