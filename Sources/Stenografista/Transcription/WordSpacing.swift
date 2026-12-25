import Foundation

public enum Attachment: String, Codable, Sendable {
    case always, afterMark
}

enum WordSpacing {
    private static let marks: Set<Character> = [
        ".", ",", "!", "?", ";", ":", "…", ")", "]", "\"", "”", "»",
        "。", "！", "？", "、", "，", "；", "：", "」", "』", "）", "】"
    ]

    static func separator(after text: String, before word: TranscriptionWord?) -> String {
        guard let word, let attachment = word.attachment else { return " " }
        return attachment == .always ? "" : separator(betweenPhrases: text, word.text)
    }

    static func separator(betweenPhrases previous: String, _ next: String) -> String {
        guard let last = previous.last, let first = next.first, marks.contains(last) else { return " " }
        return isChineseOrJapanese(last) || isChineseOrJapanese(first) ? "" : " "
    }

    private static func isChineseOrJapanese(_ character: Character) -> Bool {
        character.unicodeScalars.contains {
            $0.properties.isIdeographic || (0x3001...0x30FF).contains($0.value) || (0xFF01...0xFF60).contains($0.value)
        }
    }
}
