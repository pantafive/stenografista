import Foundation

// MARK: - Debug entry

public struct ReconstructionDebugEntry: Codable {
    public let action: String
    public let segments: [String]
    public let scores: [String: Double]?
    public let probability: Double?
    public let reason: String

    public init(action: String, segments: [String], scores: [String: Double]? = nil,
                probability: Double? = nil, reason: String) {
        self.action = action
        self.segments = segments
        self.scores = scores
        self.probability = probability
        self.reason = reason
    }
}

// MARK: - Reconstruction engine

public enum TranscriptReconstruction {
    // MARK: - Public API

    public static func reconstruct(
        _ segments: [TranscriptSegment],
        isMultiTrack: Bool = false
    ) -> (segments: [TranscriptSegment], debug: [ReconstructionDebugEntry]) {
        guard !segments.isEmpty else { return ([], []) }

        var debug: [ReconstructionDebugEntry] = []

        var current = segments
        if isMultiTrack {
            current = relabelUnknownSpeakers(current, debug: &debug)
        }

        let filtered = filterMicroSegments(current, debug: &debug)

        let reconstructed = reconstructInterruptedPhrases(filtered, debug: &debug)

        let merged = mergeConsecutiveSegments(reconstructed, debug: &debug)

        return (merged, debug)
    }

    // MARK: - Phase 0: Unknown Speaker Relabeling

    static func relabelUnknownSpeakers(
        _ segments: [TranscriptSegment],
        debug: inout [ReconstructionDebugEntry]
    ) -> [TranscriptSegment] {
        guard !segments.isEmpty else { return segments }

        var result = segments
        var relabelCount = 0

        var i = 0
        while i < result.count {
            guard result[i].speaker == "Unknown" else {
                i += 1
                continue
            }

            var blockEnd = i
            while blockEnd < result.count, result[blockEnd].speaker == "Unknown" {
                blockEnd += 1
            }

            let blockDuration = result[blockEnd - 1].endTime - result[i].startTime

            let prevSpeaker: String? = i > 0 ? result[i - 1].speaker : nil
            let nextSpeaker: String? = blockEnd < result.count ? result[blockEnd].speaker : nil

            let newSpeaker: String?
            let reason: String

            if let prev = prevSpeaker, let next = nextSpeaker {
                if prev == next {
                    guard blockDuration < 5.0 else {
                        i = blockEnd
                        continue
                    }
                    newSpeaker = prev
                    reason = "A-Unk-A sandwich, relabeled Unknown -> \(prev) (duration \(String(format: "%.2f", blockDuration))s)"
                } else {
                    guard blockDuration < 3.0 else {
                        i = blockEnd
                        continue
                    }
                    let gapToPrev = result[i].startTime - result[i - 1].endTime
                    let gapToNext = result[blockEnd].startTime - result[blockEnd - 1].endTime
                    if gapToPrev <= gapToNext {
                        newSpeaker = prev
                    } else {
                        newSpeaker = next
                    }
                    let dur = String(format: "%.2f", blockDuration)
                    // newSpeaker assigned in both branches of the if above
                    // swiftlint:disable:next force_unwrapping
                    reason = "A-Unk-B, relabeled Unknown -> \(newSpeaker!) (nearest by edge distance, duration \(dur)s)"
                }
            } else if let neighbor = prevSpeaker ?? nextSpeaker {
                let gap: Double
                if prevSpeaker != nil {
                    gap = result[i].startTime - result[i - 1].endTime
                } else {
                    gap = result[blockEnd].startTime - result[blockEnd - 1].endTime
                }
                if gap < 3.0 {
                    newSpeaker = neighbor
                    let position = prevSpeaker != nil ? "end" : "start"
                    reason = "transcript \(position), relabeled Unknown -> \(neighbor) (duration \(String(format: "%.2f", blockDuration))s)"
                } else {
                    newSpeaker = nil
                    reason = ""
                }
            } else {
                newSpeaker = nil
                reason = ""
            }

            if let speaker = newSpeaker {
                var blockDescs: [String] = []
                for j in i..<blockEnd {
                    blockDescs.append(describeSegment(result[j]))
                    let seg = result[j]
                    result[j] = TranscriptSegment(
                        speaker: speaker,
                        startTime: seg.startTime,
                        endTime: seg.endTime,
                        text: seg.text,
                        words: seg.words
                    )
                }
                debug.append(ReconstructionDebugEntry(
                    action: "unknown_relabel",
                    segments: blockDescs,
                    reason: reason
                ))
                relabelCount += 1
            }

            i = blockEnd
        }

        if relabelCount > 0 {
            Log.info("Phase 0: relabeled \(relabelCount) Unknown segment block(s)", tag: "Reconstruction")
        }

        return result
    }

    // MARK: - Phase 1: Micro-segment pre-filter

    static func filterMicroSegments(
        _ segments: [TranscriptSegment],
        debug: inout [ReconstructionDebugEntry]
    ) -> [TranscriptSegment] {
        var result: [TranscriptSegment] = []
        var i = 0

        while i < segments.count {
            let seg = segments[i]
            let duration = seg.endTime - seg.startTime

            if duration < 0.3, !result.isEmpty {
                let prev = result[result.count - 1]
                let gap = seg.startTime - prev.endTime

                if prev.speaker == seg.speaker, gap < 0.2 {
                    let merged = mergeTwo(prev, seg)
                    result[result.count - 1] = merged
                    debug.append(ReconstructionDebugEntry(
                        action: "micro_merge",
                        segments: [describeSegment(prev), describeSegment(seg)],
                        reason: "Same speaker, duration \(String(format: "%.2f", duration))s < 0.3s, gap \(String(format: "%.2f", gap))s < 0.2s"
                    ))
                    i += 1
                    continue
                }
            }

            result.append(seg)
            i += 1
        }

        return result
    }

    // MARK: - Phase 2: Interrupted phrase reconstruction

    static func reconstructInterruptedPhrases(
        _ segments: [TranscriptSegment],
        debug: inout [ReconstructionDebugEntry]
    ) -> [TranscriptSegment] {
        guard segments.count >= 3 else { return segments }

        let result = segments
        var newResult: [TranscriptSegment] = []
        var i = 0

        while i < result.count {
            guard i + 2 < result.count else {
                newResult.append(contentsOf: result[i...])
                break
            }

            let a1 = result[i]

            var j = i + 1
            while j < result.count, result[j].speaker != a1.speaker {
                j += 1
            }

            guard j < result.count, j >= i + 2 else {
                newResult.append(result[i])
                i += 1
                continue
            }

            let a2 = result[j]
            let bSegments = Array(result[(i + 1)..<j])

            let totalSpan = a2.endTime - a1.startTime
            guard totalSpan <= 30.0 else {
                newResult.append(result[i])
                i += 1
                continue
            }

            let sComplete = completenessSignal(a1)
            let sContinue = continuationSignal(a2, preceding: a1)
            // bSegments is non-empty (it contains the B block between A1 and A2)
            // swiftlint:disable:next force_unwrapping
            let lastB = bSegments.last!
            let gapAfterB = a2.startTime - lastB.endTime
            let sTime = max(0.0, min(1.0, 1.0 - gapAfterB / 2.0))
            let sInterrupt = interruptionSignal(bSegments)

            if sComplete < 0.2, sInterrupt < 0.2 {
                newResult.append(result[i])
                let scoreMap: [String: Double] = [
                    "completeness": sComplete,
                    "continuation": sContinue,
                    "time": sTime,
                    "interruption": sInterrupt
                ]
                debug.append(ReconstructionDebugEntry(
                    action: "phrase_skip",
                    segments: describeABA(a1, bSegments, a2),
                    scores: scoreMap,
                    reason: "TRP gate: S_complete \(String(format: "%.2f", sComplete)) < 0.2 "
                        + "AND S_interrupt \(String(format: "%.2f", sInterrupt)) < 0.2"
                ))
                i += 1
                continue
            }

            if sComplete < 0.2, sContinue < 0.2 {
                newResult.append(result[i])
                let scoreMap: [String: Double] = [
                    "completeness": sComplete,
                    "continuation": sContinue,
                    "time": sTime,
                    "interruption": sInterrupt
                ]
                debug.append(ReconstructionDebugEntry(
                    action: "phrase_skip",
                    segments: describeABA(a1, bSegments, a2),
                    scores: scoreMap,
                    reason: "Secondary gate: S_complete \(String(format: "%.2f", sComplete)) < 0.2 "
                        + "AND S_continue \(String(format: "%.2f", sContinue)) < 0.2"
                ))
                i += 1
                continue
            }

            let logOdds = -3.0
                + 4.0 * sComplete
                + 3.0 * sTime
                + 1.5 * sContinue
                + 1.0 * sInterrupt
                + 1.5 * sComplete * sTime
            let p = 1.0 / (1.0 + exp(-logOdds))

            let scoreMap: [String: Double] = [
                "completeness": sComplete,
                "continuation": sContinue,
                "time": sTime,
                "interruption": sInterrupt,
                "logOdds": logOdds
            ]

            if p > 0.6 {
                let mergedA = mergeInterrupted(a1, a2)
                newResult.append(mergedA)
                newResult.append(contentsOf: bSegments)

                debug.append(ReconstructionDebugEntry(
                    action: "phrase_merge",
                    segments: describeABA(a1, bSegments, a2),
                    scores: scoreMap,
                    probability: p,
                    reason: "P=\(String(format: "%.3f", p)) > 0.6 → merge interrupted phrase"
                ))
                i = j + 1
            } else {
                newResult.append(result[i])
                debug.append(ReconstructionDebugEntry(
                    action: "phrase_skip",
                    segments: describeABA(a1, bSegments, a2),
                    scores: scoreMap,
                    probability: p,
                    reason: "P=\(String(format: "%.3f", p)) ≤ 0.6 → keep separate"
                ))
                i += 1
            }
        }

        newResult.sort { a, b in
            if a.startTime != b.startTime {
                return a.startTime < b.startTime
            }
            return a.endTime < b.endTime
        }
        return newResult
    }

    // MARK: - Phase 3: Consecutive segment merge

    static let maxConsecutiveMergedDuration: Double = 60.0

    static func mergeConsecutiveSegments(
        _ segments: [TranscriptSegment],
        debug: inout [ReconstructionDebugEntry]
    ) -> [TranscriptSegment] {
        guard !segments.isEmpty else { return [] }

        var result: [TranscriptSegment] = []
        var current = segments[0]
        var accumulatedStart: Double = current.startTime

        for i in 1..<segments.count {
            let next = segments[i]

            if next.speaker == current.speaker {
                let gap = next.startTime - current.endTime

                let mergedDuration = next.endTime - accumulatedStart
                if mergedDuration > maxConsecutiveMergedDuration {
                    result.append(current)
                    current = next
                    accumulatedStart = next.startTime
                    let cap = Int(maxConsecutiveMergedDuration)
                    let dur = String(format: "%.1f", mergedDuration)
                    debug.append(ReconstructionDebugEntry(
                        action: "consecutive_merge",
                        segments: [describeSegment(current), describeSegment(next)],
                        reason: "Same speaker but merged duration \(dur)s > \(cap)s cap → forced new segment"
                    ))
                    continue
                }

                let separator = gap <= 2.0 ? WordSpacing.separator(after: current.text, before: next.words.first) : "\n\n"
                let paragraphNote = gap <= 2.0 ? "same paragraph" : "new paragraph"

                let mergedText = current.text + separator + next.text
                let mergedWords = current.words + next.words
                let merged = TranscriptSegment(
                    speaker: current.speaker,
                    startTime: current.startTime,
                    endTime: next.endTime,
                    text: mergedText,
                    words: mergedWords
                )
                debug.append(ReconstructionDebugEntry(
                    action: "consecutive_merge",
                    segments: [describeSegment(current), describeSegment(next)],
                    reason: "Same speaker, gap \(String(format: "%.2f", gap))s → \(paragraphNote)"
                ))
                current = merged
            } else {
                result.append(current)
                current = next
                accumulatedStart = next.startTime
            }
        }

        result.append(current)
        return result
    }

    // MARK: - Signal functions

    static func completenessSignal(_ segment: TranscriptSegment) -> Double {
        let text = segment.text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return 0.5 }

        // text is non-empty (guarded above)
        // swiftlint:disable:next force_unwrapping
        let lastChar = text.last!
        if lastChar == "—" || lastChar == "-" {
            let beforeLast = text.dropLast()
            if let prevChar = beforeLast.last, prevChar != " " {
                return 1.0
            }
        }

        if lastChar == "," {
            return 0.8
        }

        let lower = text.lowercased()
        let words = lower.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        let lastWord = words.last ?? ""

        let conjunctions: Set<String> = [
            "и", "а", "но", "или", "что", "как", "если", "когда", "потому",
            "чтобы", "хотя", "пока",
            "and", "but", "or", "that", "which", "when", "if", "while", "as", "so", "for",
            "since", "because"
        ]
        let prepositions: Set<String> = [
            "в", "на", "о", "об", "от", "до", "из", "к", "у", "по",
            "за", "над", "под", "при", "через", "между",
            "with", "in", "on", "at", "to", "of", "by", "about", "into", "from"
        ]

        if conjunctions.contains(lastWord) || prepositions.contains(lastWord) {
            return 0.8
        }

        if text.hasSuffix("...") || text.hasSuffix("…") {
            return 0.6
        }

        if lastChar == "." || lastChar == "!" || lastChar == "?" {
            return 0.1
        }

        return 0.5
    }

    static func continuationSignal(_ a2: TranscriptSegment, preceding a1: TranscriptSegment) -> Double {
        let a2Text = a2.text.trimmingCharacters(in: .whitespaces)
        guard !a2Text.isEmpty else { return 0.1 }

        let a1Text = a1.text.trimmingCharacters(in: .whitespaces)

        if a2Text.hasPrefix("—") || a2Text.hasPrefix("–") {
            return 1.0
        }

        let a1Words = a1Text.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        let a2Words = a2Text.components(separatedBy: .whitespaces).filter { !$0.isEmpty }

        if let a1Last = a1Words.last, let a2First = a2Words.first {
            let a1Clean = a1Last.lowercased().trimmingCharacters(in: .punctuationCharacters)
            let a2Clean = a2First.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if !a1Clean.isEmpty, a1Clean == a2Clean {
                return 1.0
            }
        }

        guard let firstChar = a2Text.first else { return 0.1 }

        if firstChar.isLowercase {
            let lower = a2Text.lowercased()
            let continuationConjunctions = [
                "и ", "а ", "но ", "или ", "что ", "как ", "потому", "чтобы",
                "хотя ", "пока ", "и,",
                "and ", "but ", "or ", "so ", "because ", "that ", "which ", "while ", "since "
            ]
            for conj in continuationConjunctions where lower.hasPrefix(conj) {
                return 0.8
            }
            return 0.5
        }

        let a1EndsWithSentence = a1Text.hasSuffix(".") || a1Text.hasSuffix("!") || a1Text.hasSuffix("?")
        if firstChar.isUppercase, !a1EndsWithSentence {
            return 0.3
        }

        return 0.1
    }

    static func interruptionSignal(_ bSegments: [TranscriptSegment]) -> Double {
        for b in bSegments {
            let bText = b.text.trimmingCharacters(in: .whitespaces)
            if isBackchannel(bText) {
                return 0.95
            }
        }

        let totalDuration = bSegments.reduce(0.0) { $0 + ($1.endTime - $1.startTime) }

        switch totalDuration {
        case ..<0.5:
            return 0.95
        case 0.5..<1.0:
            return 0.8
        case 1.0..<2.0:
            return 0.6
        case 2.0..<4.0:
            return 0.3
        default:
            return 0.1
        }
    }

    static func isBackchannel(_ text: String) -> Bool {
        let stripped = text.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,!?—-–"))
            .trimmingCharacters(in: .whitespaces)

        let backchannels: Set<String> = [
            "угу", "ага", "да", "да-да", "так", "ну да", "понятно", "ясно",
            "конечно", "точно", "ну", "ладно",
            "mhm", "mm", "uh-huh", "yeah", "yep", "right", "sure",
            "okay", "ok", "got it", "i see"
        ]

        if backchannels.contains(stripped) {
            return true
        }

        let laughTokens = ["[laughter]", "[laughing]", "[смех]"]
        for token in laughTokens where stripped == token {
            return true
        }

        if stripped.count >= 3 {
            let allLaughChars = stripped.unicodeScalars.allSatisfy { scalar in
                scalar.value == 0x445 ||
                scalar.value == 0x430 ||
                scalar.value == 0x61
            }
            let hasKh = stripped.unicodeScalars.contains { $0.value == 0x445 }
            if allLaughChars, hasKh {
                return true
            }
        }

        return false
    }

    // MARK: - Merge helpers

    static func mergeTwo(_ a: TranscriptSegment, _ b: TranscriptSegment) -> TranscriptSegment {
        let text: String
        if a.text.isEmpty {
            text = b.text
        } else if b.text.isEmpty {
            text = a.text
        } else {
            text = a.text + WordSpacing.separator(after: a.text, before: b.words.first) + b.text
        }
        return TranscriptSegment(
            speaker: a.speaker,
            startTime: a.startTime,
            endTime: b.endTime,
            text: text,
            words: a.words + b.words
        )
    }

    static func mergeInterrupted(_ a1: TranscriptSegment, _ a2: TranscriptSegment) -> TranscriptSegment {
        let a1Text = a1.text.trimmingCharacters(in: .whitespaces)
        var a2Text = a2.text.trimmingCharacters(in: .whitespaces)

        let dashChars = CharacterSet(charactersIn: "—–-")
        while let firstChar = a2Text.unicodeScalars.first, dashChars.contains(firstChar) {
            a2Text = String(a2Text.dropFirst()).trimmingCharacters(in: .whitespaces)
        }

        let a1WordsArr = a1Text.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        let a2WordsArr = a2Text.components(separatedBy: .whitespaces).filter { !$0.isEmpty }

        var stripCount = 0
        let maxCheck = min(a1WordsArr.count, a2WordsArr.count)
        for n in stride(from: maxCheck, through: 1, by: -1) {
            let a1Tail = a1WordsArr.suffix(n).map {
                $0.lowercased().trimmingCharacters(in: .punctuationCharacters)
            }
            let a2Head = a2WordsArr.prefix(n).map {
                $0.lowercased().trimmingCharacters(in: .punctuationCharacters)
            }
            if Array(a1Tail) == Array(a2Head) {
                stripCount = n
                break
            }
        }

        let finalA2Words = stripCount > 0 ? Array(a2WordsArr.dropFirst(stripCount)) : a2WordsArr
        let finalA2Text = finalA2Words.joined(separator: " ")

        let mergedText: String
        if a1Text.isEmpty {
            mergedText = finalA2Text
        } else if finalA2Text.isEmpty {
            mergedText = a1Text
        } else {
            let separator = stripCount > 0 ? " " : WordSpacing.separator(after: a1Text, before: a2.words.first)
            mergedText = a1Text + separator + finalA2Text
        }

        let a2WordsFiltered = stripCount > 0 ? Array(a2.words.dropFirst(min(stripCount, a2.words.count))) : a2.words

        return TranscriptSegment(
            speaker: a1.speaker,
            startTime: a1.startTime,
            endTime: a2.endTime,
            text: mergedText,
            words: a1.words + a2WordsFiltered
        )
    }

    // MARK: - Debug helpers

    static func describeSegment(_ s: TranscriptSegment) -> String {
        let duration = String(format: "%.2f", s.endTime - s.startTime)
        let shortText = s.text.count > 40 ? String(s.text.prefix(40)) + "..." : s.text
        return "[\(s.speaker) \(String(format: "%.1f", s.startTime))-\(String(format: "%.1f", s.endTime))s \(duration)s] \"\(shortText)\""
    }

    private static func describeABA(
        _ a1: TranscriptSegment,
        _ bs: [TranscriptSegment],
        _ a2: TranscriptSegment
    ) -> [String] {
        var result = [describeSegment(a1)]
        for b in bs { result.append(describeSegment(b)) }
        result.append(describeSegment(a2))
        return result
    }
}
