import Foundation

public enum MicEchoFilter {
    static let overlapPad: Double = 0.4
    static let containmentThreshold = 0.7
    static let exactMatchMaxWords = 2
    static let segmentPause: Double = 0.8
    static let minMicLag: Double = 0.03

    public struct Result: Equatable {
        public let micWords: [TranscriptionWord]
        public let droppedSegments: Int
        public let droppedWords: Int
    }

    public static func filter(
        micWords: [TranscriptionWord], systemWords: [TranscriptionWord], systemLabels: [String]
    ) -> Result {
        let reference = zip(systemWords, systemLabels).filter { $0.1 != "Unknown" }.map(\.0)
        guard !micWords.isEmpty, !reference.isEmpty else {
            return Result(micWords: micWords, droppedSegments: 0, droppedWords: 0)
        }
        var kept: [TranscriptionWord] = []
        var droppedSegments = 0
        for segment in segments(micWords) {
            let words = Array(micWords[segment])
            if isEcho(words, reference: reference) {
                droppedSegments += 1
            } else {
                kept.append(contentsOf: words)
            }
        }
        return Result(micWords: kept, droppedSegments: droppedSegments, droppedWords: micWords.count - kept.count)
    }

    static func segments(_ words: [TranscriptionWord]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = 0
        for index in words.indices {
            let isLast = index == words.count - 1
            let endsSentence = words[index].text.trimmingCharacters(in: .whitespaces).last.map { ".?!…".contains($0) } ?? false
            let pauseAfter = !isLast && words[index + 1].startTime - words[index].endTime > segmentPause
            if isLast || endsSentence || pauseAfter {
                ranges.append(start..<(index + 1))
                start = index + 1
            }
        }
        return ranges
    }

    private static func isEcho(_ mic: [TranscriptionWord], reference: [TranscriptionWord]) -> Bool {
        guard let first = mic.first, let last = mic.last else { return false }
        let window = reference.filter {
            $0.endTime > first.startTime - overlapPad && $0.startTime < last.endTime + overlapPad
        }
        let micTokens = tokens(mic)
        guard !micTokens.isEmpty, !window.isEmpty else { return false }
        let pairs = matchedPairs(micTokens, tokens(window))
        let contained = Double(pairs.count) / Double(micTokens.count)
        let enough = micTokens.count <= exactMatchMaxWords ? contained == 1 : contained >= containmentThreshold
        guard enough else { return false }
        let lags = pairs.map { micPair, sysPair in sysPair.start - micPair.start }.sorted()
        return lags[lags.count / 2] <= -minMicLag
    }

    struct Token: Equatable {
        let text: String
        let start: Double
    }

    static func tokens(_ words: [TranscriptionWord]) -> [Token] {
        words.flatMap { word in
            word.text.lowercased()
                .map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " }
                .split(separator: " ")
                .map { Token(text: String($0), start: word.startTime) }
        }
    }

    static func matchedPairs(_ a: [Token], _ b: [Token]) -> [(Token, Token)] {
        guard !a.isEmpty, !b.isEmpty else { return [] }
        var table = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 1...a.count {
            for j in 1...b.count {
                table[i][j] = a[i - 1].text == b[j - 1].text
                    ? table[i - 1][j - 1] + 1
                    : max(table[i - 1][j], table[i][j - 1])
            }
        }
        var pairs: [(Token, Token)] = []
        var i = a.count, j = b.count
        while i > 0, j > 0 {
            if a[i - 1].text == b[j - 1].text {
                pairs.append((a[i - 1], b[j - 1]))
                i -= 1
                j -= 1
            } else if table[i - 1][j] >= table[i][j - 1] {
                i -= 1
            } else {
                j -= 1
            }
        }
        return pairs.reversed()
    }
}
