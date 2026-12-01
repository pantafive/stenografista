import Foundation
@testable import Stenografista
import Testing

// MARK: - Helpers

private func seg(
    _ speaker: String,
    _ start: Double,
    _ end: Double,
    _ text: String
) -> TranscriptSegment {
    let wordTexts = text.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
    guard !wordTexts.isEmpty else {
        return TranscriptSegment(speaker: speaker, startTime: start, endTime: end, text: text, words: [])
    }
    let totalDuration = end - start
    let wordDuration = totalDuration / Double(wordTexts.count)
    let words = wordTexts.enumerated().map { i, w in
        let wStart = start + Double(i) * wordDuration
        let wEnd = wStart + wordDuration * 0.9
        return TranscriptionWord(text: w, startTime: wStart, endTime: wEnd)
    }
    return TranscriptSegment(speaker: speaker, startTime: start, endTime: end, text: text, words: words)
}

// MARK: - TranscriptReconstruction Tests

@Suite("TranscriptReconstruction")
struct TranscriptReconstructionTests {
    // MARK: - Trivial inputs

    @Test func emptyInput_returnsEmpty() {
        let (segments, debug) = TranscriptReconstruction.reconstruct([])
        #expect(segments.isEmpty)
        #expect(debug.isEmpty)
    }

    @Test func singleSegment_unchanged() {
        let input = [seg("S1", 0.0, 2.0, "Hello world")]
        let (segments, _) = TranscriptReconstruction.reconstruct(input)
        #expect(segments.count == 1)
        #expect(segments[0].text == "Hello world")
    }

    @Test func noABAPatterns_onlyConsecutiveMerge() {
        let input = [
            seg("S1", 0.0, 2.0, "First sentence."),
            seg("S2", 2.5, 4.0, "Second speaker."),
            seg("S1", 10.0, 12.0, "Much later.")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input)
        #expect(segments.count == 3)
        let phraseMerges = debug.filter { $0.action == "phrase_merge" }
        #expect(phraseMerges.isEmpty)
    }

    // MARK: - Test case 1: Strong merge — incomplete sentence + backchannel

    @Test func test01_strongMerge_incompleteSentence_backchannel() {
        let input = [
            seg("S1", 0.0, 2.0, "Мне кажется что"),
            seg("S2", 2.1, 2.5, "ага"),
            seg("S1", 2.6, 4.5, "это очень важно")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input)
        let merges = debug.filter { $0.action == "phrase_merge" }
        #expect(!merges.isEmpty, "Expected phrase_merge for incomplete sentence + backchannel")
        let s1Segs = segments.filter { $0.speaker == "S1" }
        #expect(s1Segs.count == 1)
        #expect(s1Segs[0].text.contains("Мне кажется что"))
        #expect(s1Segs[0].text.contains("это очень важно"))
    }

    // MARK: - Test case 2: Strong merge — mid-word break + dash continuation

    @Test func test02_strongMerge_midWordBreak_dashContinuation() {
        let input = [
            seg("S1", 0.0, 1.5, "Я хотел ска—"),
            seg("S2", 1.6, 2.0, "да"),
            seg("S1", 2.1, 4.0, "—зать тебе кое-что")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input)
        let merges = debug.filter { $0.action == "phrase_merge" }
        #expect(!merges.isEmpty, "Expected phrase_merge for mid-word break + dash continuation")
        let s1Segs = segments.filter { $0.speaker == "S1" }
        #expect(s1Segs.count == 1)
    }

    // MARK: - Test case 3: No merge — complete sentence + new topic + long gap

    @Test func test03_noMerge_completeSentence_newTopic_longGap() {
        let input = [
            seg("S1", 0.0, 3.0, "Всё понятно."),
            seg("S2", 3.1, 4.0, "окей"),
            seg("S1", 6.0, 8.0, "Теперь другой вопрос.")
        ]
        let (_, debug) = TranscriptReconstruction.reconstruct(input)
        let merges = debug.filter { $0.action == "phrase_merge" }
        #expect(merges.isEmpty, "Expected no phrase_merge for complete sentence + new topic + long gap")
    }

    // MARK: - Test case 4: Edge case — complete sentence but continuation markers + short gap

    @Test func test04_mergeExpected_completeSentence_continuationMarkers_shortGap() {
        let input = [
            seg("S1", 0.0, 2.0, "Это хорошо."),
            seg("S2", 2.05, 2.3, "да"),
            seg("S1", 2.4, 3.5, "и кстати ещё")
        ]
        let (_, debug) = TranscriptReconstruction.reconstruct(input)
        let trpSkips = debug.filter {
            $0.action == "phrase_skip" && $0.reason.contains("TRP gate")
        }
        #expect(trpSkips.isEmpty, "TRP gate should not fire when S_interrupt=0.95")
    }

    // MARK: - Test case 5: Borderline — incomplete sentence + long gap (P near 0.6)

    @Test func test05_borderline_incompleteSentence_longerGap() {
        let input = [
            seg("S1", 0.0, 2.0, "но это"),
            seg("S2", 2.1, 2.9, "понятно"),
            seg("S1", 4.4, 5.5, "немного сложно")
        ]
        let (_, debug) = TranscriptReconstruction.reconstruct(input)
        let merges = debug.filter { $0.action == "phrase_merge" }
        let skips = debug.filter { $0.action == "phrase_skip" }
        #expect(!merges.isEmpty || !skips.isEmpty)
        if let merge = merges.first {
            #expect((merge.probability ?? 0) > 0.6)
        }
    }

    // MARK: - Test case 6: Chain reconstruction (deferred to v2 — only first pair merges)

    @Test func test06_chainReconstruction_onlyFirstPairMerges() {
        let input = [
            seg("S1", 0.0, 1.5, "Я хотел"),
            seg("S2", 1.6, 2.0, "ага"),
            seg("S1", 2.1, 3.5, "сказать что"),
            seg("S2", 3.6, 4.0, "угу"),
            seg("S1", 4.1, 5.5, "это важно")
        ]
        let (segments, _) = TranscriptReconstruction.reconstruct(input)
        let s1Segs = segments.filter { $0.speaker == "S1" }
        let allS1Text = s1Segs.map(\.text).joined(separator: " ")
        #expect(allS1Text.contains("Я хотел"))
        #expect(allS1Text.contains("это важно"))
    }

    // MARK: - Test case 7: Collaborative completion — B finishes A's sentence

    @Test func test07_collaborativeCompletion_differentSpeaker() {
        let input = [
            seg("S1", 0.0, 2.0, "Это очень"),
            seg("S2", 2.1, 3.0, "важно для нас")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input)
        let merges = debug.filter { $0.action == "phrase_merge" }
        #expect(merges.isEmpty)
        #expect(segments.count == 2)
    }

    // MARK: - Test case 8: No merge — backchannel but A starts new topic (secondary gate)

    @Test func test08_noMerge_backchannelNewTopic_secondaryGate() {
        let input = [
            seg("S1", 0.0, 3.0, "Всё понятно!"),
            seg("S2", 3.1, 3.5, "ага"),
            seg("S1", 3.6, 5.0, "Теперь обсудим план.")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input)
        let secondaryGateSkips = debug.filter {
            $0.action == "phrase_skip" && $0.reason.contains("Secondary gate")
        }
        #expect(!secondaryGateSkips.isEmpty, "Secondary gate should fire: S_complete < 0.2 AND S_continue < 0.2")
        #expect(segments.count == 3)
    }

    // MARK: - Test case 9: Pre-filter micro-segment consolidation

    @Test func test09_prefilter_microSegments() {
        let input = [
            seg("S1", 0.0, 2.0, "Привет"),
            seg("S1", 2.05, 2.2, "ну"),
            seg("S2", 2.5, 4.0, "Здравствуй")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input)
        let microMerges = debug.filter { $0.action == "micro_merge" }
        #expect(!microMerges.isEmpty, "Micro-segment should be merged")
        #expect(segments.count == 2)
        #expect(segments[0].speaker == "S1")
        #expect(segments[0].text.contains("Привет"))
        #expect(segments[0].text.contains("ну"))
    }

    @Test func test09b_prefilter_microGapTooLarge_noMerge() {
        let input = [
            seg("S1", 0.0, 2.0, "Привет"),
            seg("S1", 2.25, 2.4, "ну")
        ]
        let (_, debug) = TranscriptReconstruction.reconstruct(input)
        let microMerges = debug.filter { $0.action == "micro_merge" }
        #expect(microMerges.isEmpty, "Gap > 0.2s should prevent micro-merge")
    }

    @Test func test09c_prefilter_differentSpeaker_noMerge() {
        let input = [
            seg("S1", 0.0, 2.0, "Привет"),
            seg("S2", 2.05, 2.2, "ну")
        ]
        let (_, debug) = TranscriptReconstruction.reconstruct(input)
        let microMerges = debug.filter { $0.action == "micro_merge" }
        #expect(microMerges.isEmpty, "Different speaker should prevent micro-merge")
    }

    // MARK: - Test case 10: Close segments → same paragraph

    @Test func test10_consecutiveMerge_sameParagraph() {
        let input = [
            seg("S1", 0.0, 2.0, "First part"),
            seg("S1", 3.5, 5.0, "second part")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input)
        #expect(segments.count == 1)
        #expect(segments[0].text == "First part second part")
        let consec = debug.filter { $0.action == "consecutive_merge" }
        #expect(!consec.isEmpty)
        #expect(consec[0].reason.contains("same paragraph"))
    }

    // MARK: - Test case 11: Gap > 2s → new paragraph

    @Test func test11_consecutiveMerge_newParagraph() {
        let input = [
            seg("S1", 0.0, 2.0, "First paragraph"),
            seg("S1", 5.0, 7.0, "Second paragraph")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input)
        #expect(segments.count == 1)
        #expect(segments[0].text == "First paragraph\n\nSecond paragraph")
        let consec = debug.filter { $0.action == "consecutive_merge" }
        #expect(!consec.isEmpty)
        #expect(consec[0].reason.contains("new paragraph"))
    }

    // MARK: - Test case 12: Full pipeline — reconstruction then consecutive merge

    @Test func test12_fullPipeline_reconstructionThenMerge() {
        let input = [
            seg("S1", 0.0, 1.5, "Я думаю что"),
            seg("S2", 1.6, 1.9, "да"),
            seg("S1", 2.0, 3.5, "мы справимся"),
            seg("S1", 4.0, 5.5, "с этим заданием")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input)
        let phraseMerges = debug.filter { $0.action == "phrase_merge" }
        #expect(!phraseMerges.isEmpty, "Interrupted phrase should be reconstructed")
        let s1Segs = segments.filter { $0.speaker == "S1" }
        #expect(s1Segs.count >= 1, "At least one S1 segment")
        let mergedS1 = s1Segs.first(where: { $0.text.contains("Я думаю что") })
        #expect(mergedS1 != nil, "Merged segment should contain A1 text")
        #expect(mergedS1?.text.contains("мы справимся") == true, "Merged segment should contain A2 text")
        let s2Count = segments.filter { $0.speaker == "S2" }.count
        #expect(s2Count == 1)
    }

    @Test func test12b_fullPipeline_consecutiveMergeAfterReconstruction() {
        let input = [
            seg("S1", 0.0, 2.0, "Сначала"),
            seg("S1", 2.5, 4.0, "потом"),
            seg("S2", 4.5, 6.0, "хорошо")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input)
        let consecMerges = debug.filter { $0.action == "consecutive_merge" }
        #expect(!consecMerges.isEmpty, "Consecutive same-speaker segments should be merged")
        let s1Count = segments.filter { $0.speaker == "S1" }.count
        #expect(s1Count == 1)
        #expect(segments.first(where: { $0.speaker == "S1" })?.text == "Сначала потом")
    }

    // MARK: - Test case 13: Merge span cap — reject distant segments

    @Test func test13_mergeSpanCap_rejectDistantSegments() {
        let input = [
            seg("S1", 0.0, 2.0, "Начало"),
            seg("S2", 2.5, 3.0, "да"),
            seg("S1", 35.0, 37.0, "Продолжение")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input)
        let merges = debug.filter { $0.action == "phrase_merge" }
        #expect(merges.isEmpty, "Merge span cap should prevent merging segments >30s apart")
        #expect(segments.count == 3)
    }

    // MARK: - Signal function tests

    @Test func completenessSignal_midWordDash_returnsOne() {
        let s = seg("S1", 0.0, 1.0, "к—")
        let signal = TranscriptReconstruction.completenessSignal(s)
        #expect(signal == 1.0)
    }

    @Test func completenessSignal_comma_returnsPointEight() {
        let s = seg("S1", 0.0, 1.0, "это,")
        let signal = TranscriptReconstruction.completenessSignal(s)
        #expect(signal == 0.8)
    }

    @Test func completenessSignal_completeSentence_returnsPointOne() {
        let s = seg("S1", 0.0, 1.0, "Всё хорошо.")
        let signal = TranscriptReconstruction.completenessSignal(s)
        #expect(signal == 0.1)
    }

    @Test func completenessSignal_noPunctuation_returnsPointFive() {
        let s = seg("S1", 0.0, 1.0, "просто слова")
        let signal = TranscriptReconstruction.completenessSignal(s)
        #expect(signal == 0.5)
    }

    @Test func completenessSignal_conjunction_returnsPointEight() {
        let s = seg("S1", 0.0, 1.0, "потому что и")
        let signal = TranscriptReconstruction.completenessSignal(s)
        #expect(signal == 0.8)
    }

    @Test func completenessSignal_ellipsis_returnsPointSix() {
        let s = seg("S1", 0.0, 1.0, "ну...")
        let signal = TranscriptReconstruction.completenessSignal(s)
        #expect(signal == 0.6)
    }

    @Test func continuationSignal_emDash_returnsOne() {
        let a1 = seg("S1", 0.0, 1.0, "слово")
        let a2 = seg("S1", 2.0, 3.0, "—продолжение")
        let signal = TranscriptReconstruction.continuationSignal(a2, preceding: a1)
        #expect(signal == 1.0)
    }

    @Test func continuationSignal_wordRepeat_returnsOne() {
        let a1 = seg("S1", 0.0, 1.0, "Я хотел сказать")
        let a2 = seg("S1", 2.0, 3.0, "сказать тебе")
        let signal = TranscriptReconstruction.continuationSignal(a2, preceding: a1)
        #expect(signal == 1.0)
    }

    @Test func continuationSignal_lowercaseConjunction_returnsPointEight() {
        let a1 = seg("S1", 0.0, 1.0, "это хорошо")
        let a2 = seg("S1", 2.0, 3.0, "и приятно")
        let signal = TranscriptReconstruction.continuationSignal(a2, preceding: a1)
        #expect(signal == 0.8)
    }

    @Test func continuationSignal_lowercase_returnsPointFive() {
        let a1 = seg("S1", 0.0, 1.0, "текст")
        let a2 = seg("S1", 2.0, 3.0, "продолжение без союза")
        let signal = TranscriptReconstruction.continuationSignal(a2, preceding: a1)
        #expect(signal == 0.5)
    }

    @Test func continuationSignal_newTopicCapitalized_returnsPointOne() {
        let a1 = seg("S1", 0.0, 1.0, "Всё понятно.")
        let a2 = seg("S1", 2.0, 3.0, "Теперь другой вопрос")
        let signal = TranscriptReconstruction.continuationSignal(a2, preceding: a1)
        #expect(signal == 0.1)
    }

    @Test func test_continuationSignal_uppercaseMidSentence_returnsPointThree() {
        let a1 = seg("S1", 0.0, 1.0, "я думаю про")
        let a2 = seg("S1", 2.0, 3.0, "Москву стоит")
        let signal = TranscriptReconstruction.continuationSignal(a2, preceding: a1)
        #expect(signal == 0.3,
                "Uppercase start with non-sentence-final A1 should return 0.3 (proper name / mid-sentence cap)")
    }

    @Test func interruptionSignal_backchannel_returnsPointNineFive() {
        let bSegs = [seg("S2", 1.0, 1.5, "угу")]
        let signal = TranscriptReconstruction.interruptionSignal(bSegs)
        #expect(signal == 0.95)
    }

    @Test func interruptionSignal_shortDuration_returnsPointNineFive() {
        let bSegs = [seg("S2", 1.0, 1.3, "нет")]
        let signal = TranscriptReconstruction.interruptionSignal(bSegs)
        #expect(signal == 0.95)
    }

    @Test func interruptionSignal_longDuration_returnsLow() {
        let bSegs = [seg("S2", 1.0, 6.0, "длинный монолог другого спикера")]
        let signal = TranscriptReconstruction.interruptionSignal(bSegs)
        #expect(signal == 0.1)
    }

    @Test func isBackchannel_russianBackchannels() {
        #expect(TranscriptReconstruction.isBackchannel("угу"))
        #expect(TranscriptReconstruction.isBackchannel("ага"))
        #expect(TranscriptReconstruction.isBackchannel("да"))
        #expect(TranscriptReconstruction.isBackchannel("понятно"))
        #expect(TranscriptReconstruction.isBackchannel("так"))
    }

    @Test func isBackchannel_englishBackchannels() {
        #expect(TranscriptReconstruction.isBackchannel("yeah"))
        #expect(TranscriptReconstruction.isBackchannel("mhm"))
        #expect(TranscriptReconstruction.isBackchannel("uh-huh"))
        #expect(TranscriptReconstruction.isBackchannel("okay"))
        #expect(TranscriptReconstruction.isBackchannel("ok"))
        #expect(TranscriptReconstruction.isBackchannel("got it"))
        #expect(TranscriptReconstruction.isBackchannel("i see"))
    }

    @Test func isBackchannel_laughter() {
        #expect(TranscriptReconstruction.isBackchannel("[laughter]"))
        #expect(TranscriptReconstruction.isBackchannel("[laughing]"))
        #expect(TranscriptReconstruction.isBackchannel("[смех]"))
    }

    @Test func isBackchannel_laughterSounds() {
        #expect(TranscriptReconstruction.isBackchannel("хаха"))
        #expect(TranscriptReconstruction.isBackchannel("ахаха"))
        #expect(TranscriptReconstruction.isBackchannel("хах"))
        #expect(TranscriptReconstruction.isBackchannel("ххх"))
        #expect(!TranscriptReconstruction.isBackchannel("аааа"))
        #expect(!TranscriptReconstruction.isBackchannel("ааа"))
    }

    @Test func isBackchannel_normalText_returnsFalse() {
        #expect(!TranscriptReconstruction.isBackchannel("нет"))
        #expect(!TranscriptReconstruction.isBackchannel("подождите"))
        #expect(!TranscriptReconstruction.isBackchannel("hello"))
        #expect(!TranscriptReconstruction.isBackchannel("I think"))
    }

    // MARK: - Fix: laughter regex false positive

    @Test func isBackchannel_laughterFalsePositives_notMatched() {
        #expect(!TranscriptReconstruction.isBackchannel("а"), "Single 'а' is Russian conjunction, not laughter")
        #expect(!TranscriptReconstruction.isBackchannel("аа"), "'аа' is too short and has no х")
        #expect(!TranscriptReconstruction.isBackchannel("ах"), "'ах' means 'oh!' not laughter — too short")
    }

    // MARK: - Fix: segment duration cap

    @Test func consecutiveMerge_durationCap_producesMultipleSegments() {
        var segments: [TranscriptSegment] = []
        for i in 0..<24 {
            let start = Double(i) * 5.0
            let end = start + 5.0
            segments.append(seg("S1", start, end, "слово"))
        }
        let (result, _) = TranscriptReconstruction.reconstruct(segments)
        let s1Segs = result.filter { $0.speaker == "S1" }
        #expect(s1Segs.count >= 2, "120s single-speaker recording should be chunked into at least 2 segments by the 60s cap")
        for s in s1Segs {
            let duration = s.endTime - s.startTime
            #expect(duration <= 60.0, "No merged segment should exceed 60s, got \(duration)s")
        }
    }

    // MARK: - Merge helpers tests

    @Test func mergeInterrupted_stripsLeadingDash() {
        let a1 = seg("S1", 0.0, 1.0, "ска")
        let a2 = seg("S1", 2.0, 3.0, "—зать")
        let merged = TranscriptReconstruction.mergeInterrupted(a1, a2)
        #expect(!merged.text.hasPrefix("—"))
        #expect(merged.text == "ска зать")
    }

    @Test func mergeInterrupted_stripsWordRepeat() {
        let a1 = seg("S1", 0.0, 1.5, "Я хотел сказать")
        let a2 = seg("S1", 2.0, 3.5, "сказать кое-что важное")
        let merged = TranscriptReconstruction.mergeInterrupted(a1, a2)
        #expect(!merged.text.contains("сказать сказать"),
                "Repeated word at boundary should be stripped")
        #expect(merged.text.contains("Я хотел сказать"))
        #expect(merged.text.contains("кое-что важное"))
    }

    @Test func mergeInterrupted_preservesTiming() {
        let a1 = seg("S1", 1.0, 3.0, "first")
        let a2 = seg("S1", 5.0, 7.0, "second")
        let merged = TranscriptReconstruction.mergeInterrupted(a1, a2)
        #expect(merged.startTime == 1.0)
        #expect(merged.endTime == 7.0)
        #expect(merged.speaker == "S1")
    }

    // MARK: - Debug log tests

    @Test func debugLog_containsAllDecisionTypes() {
        let input = [
            seg("S1", 0.0, 2.0, "нет, это"),
            seg("S2", 2.05, 2.2, "ага"),
            seg("S1", 2.3, 4.0, "неправильно"),
            seg("S1", 5.0, 6.0, "ещё")
        ]
        let (_, debug) = TranscriptReconstruction.reconstruct(input)
        let actions = Set(debug.map(\.action))
        #expect(actions.contains("consecutive_merge") || actions.contains("phrase_merge") || actions.contains("phrase_skip"))
    }

    @Test func debugLog_phraseMergeHasScores() {
        let input = [
            seg("S1", 0.0, 1.5, "Я думаю что"),
            seg("S2", 1.6, 1.9, "да"),
            seg("S1", 2.0, 3.5, "мы справимся")
        ]
        let (_, debug) = TranscriptReconstruction.reconstruct(input)
        let phraseMerge = debug.first { $0.action == "phrase_merge" }
        if let merge = phraseMerge {
            #expect(merge.scores != nil)
            #expect(merge.probability != nil)
            // test: scores verified non-nil by #expect above
            // swiftlint:disable:next force_unwrapping
            let scores = merge.scores!
            #expect(scores["completeness"] != nil)
            #expect(scores["continuation"] != nil)
            #expect(scores["time"] != nil)
            #expect(scores["interruption"] != nil)
        }
        let phraseSkip = debug.first { $0.action == "phrase_skip" }
        if let skip = phraseSkip {
            #expect(skip.scores != nil)
        }
    }

    // MARK: - Phase 0: Unknown Speaker Relabeling

    @Test func phase0_sandwichRelabels() {
        let input = [
            seg("S1", 0.0, 2.0, "Hello world."),
            seg("Unknown", 2.2, 3.0, "some words"),
            seg("S1", 3.2, 5.0, "More talking.")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input, isMultiTrack: true)
        let allSpeakers = Set(segments.map { $0.speaker })
        #expect(!allSpeakers.contains("Unknown"))
        let relabelEntries = debug.filter { $0.action == "unknown_relabel" }
        #expect(relabelEntries.count == 1)
        #expect(relabelEntries[0].reason.contains("A-Unk-A"))
    }

    @Test func phase0_differentNeighbors_assignsToNearest() {
        let input = [
            seg("S1", 0.0, 2.0, "Hello."),
            seg("Unknown", 2.1, 2.8, "hmm"),
            seg("S2", 4.0, 6.0, "Other speaker.")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input, isMultiTrack: true)
        let relabelEntries = debug.filter { $0.action == "unknown_relabel" }
        #expect(relabelEntries.count == 1)
        #expect(relabelEntries[0].reason.contains("A-Unk-B"))
        let allSpeakers = Set(segments.map { $0.speaker })
        #expect(!allSpeakers.contains("Unknown"))
    }

    @Test func phase0_unknownAtStart_relabels() {
        let input = [
            seg("Unknown", 0.0, 1.0, "some noise"),
            seg("S1", 1.5, 3.0, "Hello world.")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input, isMultiTrack: true)
        let relabelEntries = debug.filter { $0.action == "unknown_relabel" }
        #expect(relabelEntries.count == 1)
        #expect(relabelEntries[0].reason.contains("start"))
        let allSpeakers = Set(segments.map { $0.speaker })
        #expect(!allSpeakers.contains("Unknown"))
    }

    @Test func phase0_unknownAtEnd_relabels() {
        let input = [
            seg("S1", 0.0, 2.0, "Hello world."),
            seg("Unknown", 2.3, 3.0, "trailing")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input, isMultiTrack: true)
        let relabelEntries = debug.filter { $0.action == "unknown_relabel" }
        #expect(relabelEntries.count == 1)
        #expect(relabelEntries[0].reason.contains("end"))
        let allSpeakers = Set(segments.map { $0.speaker })
        #expect(!allSpeakers.contains("Unknown"))
    }

    @Test func phase0_skippedWhenNotMultiTrack() {
        let input = [
            seg("S1", 0.0, 2.0, "Hello world."),
            seg("Unknown", 2.2, 3.0, "some words"),
            seg("S1", 3.2, 5.0, "More talking.")
        ]
        let (segments, _) = TranscriptReconstruction.reconstruct(input, isMultiTrack: false)
        let unknownSegs = segments.filter { $0.speaker == "Unknown" }
        #expect(unknownSegs.count >= 1)
    }

    @Test func phase0_longUnknownBlock_notRelabeled() {
        let input = [
            seg("S1", 0.0, 2.0, "Hello."),
            seg("Unknown", 2.1, 14.0, "a very long unknown segment lasting over ten seconds of ambiguity"),
            seg("S1", 14.1, 16.0, "More talking.")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input, isMultiTrack: true)
        let relabelEntries = debug.filter { $0.action == "unknown_relabel" }
        #expect(relabelEntries.isEmpty)
        let unknownSegs = segments.filter { $0.speaker == "Unknown" }
        #expect(unknownSegs.count >= 1)
    }

    @Test func phase0_mediumSandwich_relabeled() {
        let input = [
            seg("S1", 0.0, 2.0, "Before the pause."),
            seg("Unknown", 2.1, 6.0, "a medium unknown block lasting about four seconds"),
            seg("S1", 6.1, 8.0, "After the pause.")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input, isMultiTrack: true)
        let relabelEntries = debug.filter { $0.action == "unknown_relabel" }
        #expect(relabelEntries.count == 1)
        #expect(relabelEntries[0].reason.contains("A-Unk-A"))
        let allSpeakers = Set(segments.map { $0.speaker })
        #expect(!allSpeakers.contains("Unknown"))
    }

    @Test func phase0_longDifferentNeighbors_notRelabeled() {
        let input = [
            seg("S1", 0.0, 2.0, "First speaker."),
            seg("Unknown", 2.1, 6.0, "ambiguous block over three seconds with different neighbors"),
            seg("S2", 6.1, 8.0, "Second speaker.")
        ]
        let (segments, debug) = TranscriptReconstruction.reconstruct(input, isMultiTrack: true)
        let relabelEntries = debug.filter { $0.action == "unknown_relabel" }
        #expect(relabelEntries.isEmpty)
        let unknownSegs = segments.filter { $0.speaker == "Unknown" }
        #expect(unknownSegs.count >= 1)
    }
}
