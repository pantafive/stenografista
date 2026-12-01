import Foundation

public struct SummaryLengthPolicy: Sendable {
    public let targetWords: Int
    public let targetParagraphs: Int
    public let maxTokens: Int
    public let skipSummary: Bool

    public init(
        targetWords: Int,
        targetParagraphs: Int,
        maxTokens: Int,
        skipSummary: Bool
    ) {
        self.targetWords = targetWords
        self.targetParagraphs = targetParagraphs
        self.maxTokens = maxTokens
        self.skipSummary = skipSummary
    }

    public static func forTranscript(wordCount: Int) -> Self {
        switch wordCount {
        case ..<10:
            return .init(targetWords: 0, targetParagraphs: 0,
                         maxTokens: 0, skipSummary: true)
        case 10..<100:
            return .init(targetWords: 30, targetParagraphs: 1,
                         maxTokens: 256, skipSummary: false)
        case 100..<500:
            return .init(targetWords: 80, targetParagraphs: 1,
                         maxTokens: 512, skipSummary: false)
        case 500..<1000:
            return .init(targetWords: 120, targetParagraphs: 2,
                         maxTokens: 512, skipSummary: false)
        case 1000..<3000:
            return .init(targetWords: 200, targetParagraphs: 3,
                         maxTokens: 1024, skipSummary: false)
        case 3000..<8000:
            return .init(targetWords: 350, targetParagraphs: 4,
                         maxTokens: 1536, skipSummary: false)
        case 8000..<15000:
            return .init(targetWords: 500, targetParagraphs: 5,
                         maxTokens: 2048, skipSummary: false)
        default:
            return .init(targetWords: 700, targetParagraphs: 6,
                         maxTokens: 3072, skipSummary: false)
        }
    }

    public var promptGuidance: String {
        if skipSummary { return "" }
        if targetParagraphs <= 1 {
            return "Write approximately \(targetWords) words in one short paragraph."
        }
        return "Write approximately \(targetWords) words in \(targetParagraphs) paragraphs."
    }
}
