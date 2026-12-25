import Foundation

public enum SRTParser {
    public enum ParseError: Error, CustomStringConvertible {
        case fileNotFound(String)
        case invalidFormat(String)

        public var description: String {
            switch self {
            case .fileNotFound(let path):
                return "SRT file not found: \(path)"
            case .invalidFormat(let detail):
                return "Invalid SRT format: \(detail)"
            }
        }
    }

    public static func parse(contentsOf path: String) throws -> TranscriptionResult {
        guard FileManager.default.fileExists(atPath: path) else {
            throw ParseError.fileNotFound(path)
        }

        let content = try String(contentsOfFile: path, encoding: .utf8)
        let parsed = parse(string: content)
        guard parsed.speakers == ["Unknown"], path.hasSuffix("_transcript.srt"),
              let labels = RecordingMetadataStore.load(from: String(path.dropLast("transcript.srt".count)) + "meta.yaml")?
                  .speakers?.keys,
              labels.count == 1, let only = labels.first, only != "Unknown" else { return parsed }
        return TranscriptionResult(
            segments: parsed.segments.map {
                TranscriptSegment(speaker: only, startTime: $0.startTime, endTime: $0.endTime, text: $0.text, words: $0.words)
            },
            speakers: [only],
            duration: parsed.duration
        )
    }

    public static func parse(string content: String) -> TranscriptionResult {
        let blocks = content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n\n(?=\\p{M})", with: "\n", options: .regularExpression)
            .components(separatedBy: "\n\n")
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        var segments = [TranscriptSegment]()
        var speakerSet = [String]()

        for block in blocks {
            let lines = block.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }

            guard lines.count >= 3 else { continue }

            guard let (startTime, endTime) = parseTimingLine(lines[1]) else { continue }

            let textContent = lines[3...].reduce(lines[2]) { $0 + WordSpacing.separator(betweenPhrases: $0, $1) + $1 }
            let (speaker, text) = extractSpeaker(from: textContent)

            guard !text.isEmpty else { continue }

            if !speakerSet.contains(speaker) {
                speakerSet.append(speaker)
            }

            segments.append(TranscriptSegment(
                speaker: speaker,
                startTime: startTime,
                endTime: endTime,
                text: text,
                words: []
            ))
        }

        let duration = segments.last?.endTime ?? 0

        return TranscriptionResult(
            segments: segments,
            speakers: speakerSet,
            duration: duration
        )
    }

    // MARK: - Private

    static func parseTimingLine(_ line: String) -> (Double, Double)? {
        let parts = line.components(separatedBy: " --> ")
        guard parts.count == 2 else { return nil }
        guard let start = parseSRTTimestamp(parts[0].trimmingCharacters(in: .whitespaces)),
              let end = parseSRTTimestamp(parts[1].trimmingCharacters(in: .whitespaces)) else {
            return nil
        }
        return (start, end)
    }

    static func parseSRTTimestamp(_ stamp: String) -> Double? {
        let commaParts = stamp.components(separatedBy: ",")
        guard commaParts.count == 2,
              let ms = Int(commaParts[1]) else { return nil }

        let timeParts = commaParts[0].components(separatedBy: ":")
        guard timeParts.count == 3,
              let h = Int(timeParts[0]),
              let m = Int(timeParts[1]),
              let s = Int(timeParts[2]) else { return nil }

        return Double(h * 3600 + m * 60 + s) + Double(ms) / 1000.0
    }

    public static func normalizeSpeakerLabel(_ raw: String) -> String {
        if raw == "Host" { return "You" }
        if raw.hasPrefix("Speaker "), let n = Int(raw.dropFirst(8)) { return "S\(n)" }
        return raw
    }

    static func extractSpeaker(from text: String) -> (String, String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["),
              let closeBracket = trimmed.firstIndex(of: "]") else {
            return ("Unknown", trimmed)
        }

        let speaker = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeBracket])
        let remaining = String(trimmed[trimmed.index(after: closeBracket)...])
            .trimmingCharacters(in: .whitespaces)
        return (speaker, remaining)
    }
}
