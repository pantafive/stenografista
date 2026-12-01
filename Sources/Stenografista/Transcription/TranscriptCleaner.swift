import Foundation

public enum TranscriptCleaner {
    // MARK: - Public API

    public static func clean(_ words: [TranscriptionWord]) -> [TranscriptionWord] {
        let (result, _) = cleanWithStats(words)
        return result
    }

    public static func cleanWithStats(_ words: [TranscriptionWord]) -> ([TranscriptionWord], CleaningStats) {
        guard !words.isEmpty else { return ([], CleaningStats()) }

        var current = words
        var stats = CleaningStats()

        let afterStep1 = removeConsecutiveDuplicates(current)
        stats.repetitions += current.count - afterStep1.count
        current = afterStep1

        let afterStep2 = removeRepeatedPhrases(current)
        stats.repetitions += current.count - afterStep2.count
        current = afterStep2

        let afterStep3 = filterHighRepetitionSegments(current)
        stats.repetitions += current.count - afterStep3.count
        current = afterStep3

        let afterStep4 = removeHallucinationPatterns(current)
        stats.hallucinations += current.count - afterStep4.count
        current = afterStep4

        return (current, stats)
    }

    // MARK: - Statistics

    public struct CleaningStats {
        public var repetitions: Int = 0
        public var hallucinations: Int = 0

        public var total: Int { repetitions + hallucinations }

        public init() { /* no-op */ }
    }

    // MARK: - Step 1: Consecutive duplicate words

    static func removeConsecutiveDuplicates(_ words: [TranscriptionWord]) -> [TranscriptionWord] {
        guard words.count > 2 else { return words }

        var result: [TranscriptionWord] = []
        func normalized(_ text: String) -> String {
            text.lowercased().trimmingCharacters(in: .punctuationCharacters).trimmingCharacters(in: .whitespaces)
        }

        func isPunctuationOnly(_ text: String) -> Bool {
            text.unicodeScalars.allSatisfy { CharacterSet.punctuationCharacters.union(.whitespaces).contains($0) }
        }

        var i = 0
        while i < words.count {
            if isPunctuationOnly(words[i].text) {
                result.append(words[i])
                i += 1
                continue
            }

            let norm = normalized(words[i].text)
            var runLength = 1

            var j = i + 1
            while j < words.count {
                if isPunctuationOnly(words[j].text) {
                    j += 1
                    continue
                }
                if normalized(words[j].text) == norm {
                    runLength += 1
                    j += 1
                } else {
                    break
                }
            }

            if runLength >= 3 {
                result.append(words[i])
                i += 1
                var skipped = 1
                var k = i
                while k < j, skipped < runLength {
                    if !isPunctuationOnly(words[k].text) {
                        skipped += 1
                    }
                    k += 1
                }
                i = k
            } else {
                result.append(words[i])
                i += 1
            }
        }

        return result
    }

    // MARK: - Step 2: Repeated phrases

    static func removeRepeatedPhrases(_ words: [TranscriptionWord]) -> [TranscriptionWord] {
        guard words.count >= 4 else { return words }

        var result = [TranscriptionWord]()
        var i = 0

        func norm(_ w: TranscriptionWord) -> String {
            w.text.lowercased()
                .trimmingCharacters(in: .punctuationCharacters)
                .trimmingCharacters(in: .whitespaces)
        }

        while i < words.count {
            var foundPhrase = false

            for phraseLen in stride(from: 5, through: 2, by: -1) {
                guard i + phraseLen <= words.count else { continue }

                let phrase = (i..<(i + phraseLen)).map { norm(words[$0]) }

                var reps = 1
                var pos = i + phraseLen
                while pos + phraseLen <= words.count {
                    let candidate = (pos..<(pos + phraseLen)).map { norm(words[$0]) }
                    if candidate == phrase {
                        reps += 1
                        pos += phraseLen
                    } else {
                        break
                    }
                }

                if reps >= 3 {
                    result.append(contentsOf: words[i..<(i + phraseLen)])
                    i = pos
                    foundPhrase = true
                    break
                }
            }

            if !foundPhrase {
                result.append(words[i])
                i += 1
            }
        }

        return result
    }

    // MARK: - Step 3: High-repetition segment filtering

    static func filterHighRepetitionSegments(_ words: [TranscriptionWord]) -> [TranscriptionWord] {
        guard words.count > 5 else { return words }

        let windowSize = 20
        var keep = [Bool](repeating: true, count: words.count)

        func norm(_ text: String) -> String {
            text.lowercased()
                .trimmingCharacters(in: .punctuationCharacters)
                .trimmingCharacters(in: .whitespaces)
        }

        for i in 0..<words.count {
            let windowStart = max(0, i - windowSize / 2)
            let windowEnd = min(words.count, i + windowSize / 2)
            let window = Array(words[windowStart..<windowEnd])

            let norms = window.map { norm($0.text) }
            var counts = [String: Int]()
            for n in norms where !n.isEmpty {
                counts[n, default: 0] += 1
            }

            let totalWords = norms.filter { !$0.isEmpty }.count
            let repeatedWords = counts.values.filter { $0 > 1 }.reduce(0, +) - counts.values.filter { $0 > 1 }.count

            guard totalWords > 0 else { continue }
            let repetitionRatio = Double(repeatedWords) / Double(totalWords)

            if repetitionRatio > 0.70 {
                let currentNorm = norm(words[i].text)
                guard !currentNorm.isEmpty else { continue }

                let priorWindow = Array(words[windowStart..<i])
                let priorNorms = priorWindow.map { norm($0.text) }
                if priorNorms.contains(currentNorm) {
                    keep[i] = false
                }
            }
        }

        return words.enumerated().compactMap { keep[$0.offset] ? $0.element : nil }
    }

    // MARK: - Step 4: Hallucination patterns

    static func removeHallucinationPatterns(_ words: [TranscriptionWord]) -> [TranscriptionWord] {
        words.filter { !isHallucinationToken($0.text) }
    }

    // MARK: - Helpers

    private static let bracketedTokenPattern: NSRegularExpression? =
        try? NSRegularExpression(pattern: #"^[\[\(][^\]\)]{1,30}[\]\)]$"#, options: .caseInsensitive)

static func isHallucinationToken(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return true }

        let range = NSRange(trimmed.startIndex..., in: trimmed)
        if bracketedTokenPattern?.firstMatch(in: trimmed, range: range) != nil {
            return true
        }

        if trimmed.unicodeScalars.allSatisfy({ CharacterSet.punctuationCharacters.contains($0) }) {
            return false
        }

        return false
    }
}

// MARK: - Logging Helper

extension TranscriptCleaner {
    public static func cleanAndLog(_ words: [TranscriptionWord], tag: String = "TranscriptCleaner") -> [TranscriptionWord] {
        let original = words.count
        let (result, stats) = cleanWithStats(words)
        let removed = original - result.count
        if removed > 0 {
            Log.info(
                "TranscriptCleaner: removed \(removed) words " +
                "(\(stats.repetitions) repetitions, \(stats.hallucinations) hallucinations)",
                tag: tag
            )
        }
        return result
    }
}
