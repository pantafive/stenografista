import Foundation
@testable import Stenografista
import Testing

// MARK: - Tail trimming (pure)

@Test func trimTruncatedTailCutsMidWordEnding() {
    let text = "The team shipped the release on time and closed the remaining tickets. "
        + "The next review is scheduled for the first week of the month. Costs were revie"
    let trimmed = SummaryPipeline.trimTruncatedTail(text)
    #expect(trimmed == "The team shipped the release on time and closed the remaining tickets. "
        + "The next review is scheduled for the first week of the month.")
}

@Test func trimTruncatedTailLeavesCompleteTextAlone() {
    let text = "The team shipped the release on time and closed the remaining tickets."
    #expect(SummaryPipeline.trimTruncatedTail(text) == text)
}

@Test func trimTruncatedTailLeavesTrailingWhitespaceTextAlone() {
    let text = "The team shipped the release and closed the tickets.\n"
    #expect(SummaryPipeline.trimTruncatedTail(text) == text)
}

@Test func trimTruncatedTailKeepsClosingQuoteAfterEllipsis() {
    let text = "Прозвучало предложение отложить релиз, а в ответ — «подождём до следующей недели…»"
    #expect(SummaryPipeline.trimTruncatedTail(text) == text)
}

@Test func trimTruncatedTailKeepsTextWhenCutWouldCostTooManyWords() {
    let text = "First point closed. Then the discussion moved on to the roadmap "
        + "and the team went through every open item befor"
    #expect(SummaryPipeline.trimTruncatedTail(text) == text)
}

@Test func trimTruncatedTailKeepsTextJustAboveTheFifteenPercentGuard() {
    let text = "The team closed the release and moved on to the roadmap review with the main client. "
        + "Costs were comp"
    #expect(SummaryPipeline.trimTruncatedTail(text) == text)
}

@Test func trimTruncatedTailKeepsEarlierParagraphsIntact() {
    let text = "First paragraph is complete and covers the roadmap discussion in full detail.\n\n"
        + "Second paragraph is also complete and covers the budget review.\n\nThird para"
    let trimmed = SummaryPipeline.trimTruncatedTail(text)
    #expect(trimmed.hasPrefix("First paragraph is complete"))
    #expect(trimmed.contains("\n\nSecond paragraph"))
    #expect(trimmed.hasSuffix("budget review."))
}

@Test func trimTruncatedTailIgnoresDecimalPoints() {
    let text = "Revenue grew 12.5 percent this quarter and margins improved as much as the team had expec"
    #expect(SummaryPipeline.trimTruncatedTail(text) == text)
}

@Test func trimTruncatedTailHandlesEmptyAndSingleSentenceInput() {
    #expect(SummaryPipeline.trimTruncatedTail("") == "")
    #expect(SummaryPipeline.trimTruncatedTail("Одно предложение.") == "Одно предложение.")
    #expect(SummaryPipeline.trimTruncatedTail("Одно оборванное предлож") == "Одно оборванное предлож")
}

@Test(arguments: [
    ("会议确认新网站按计划在下个月一号上线，支付功能本周五之前完成测试，退款错误明天修复。"
        + "首页图片在测试之后更换，大约需要两天，推广方案「下星期二之前提交。」", "培训材料由"),
    ("会議では来月の公開日を守ることが確認され、支払い機能の試験は金曜日までに終える予定となった。"
        + "予算の残りは「紹介と電子メール」に使うことで合意した（広告は減らす。）", "研修の資"),
    ("预算还剩下百分之三十，主要用于服务器和推广！是否需要增加广告费用，『下次会议再决定？』", "翻译")
])
func trimTruncatedTailKnowsTheMarksOfChineseAndJapanese(complete: String, cutOff: String) {
    #expect(SummaryPipeline.trimTruncatedTail(complete + cutOff) == complete)
    #expect(SummaryPipeline.trimTruncatedTail(complete) == complete)
}

// MARK: - Pipeline

@Test(.timeLimit(.minutes(1))) func summaryPipelineTrimsGenerationCutOffByTokenCap() async throws {
    let engine = MockSummaryEngine()
    engine.stubbedTruncated = true
    engine.stubbedSummary = "The group reviewed the quarterly plan and agreed to ship the mobile release first, "
        + "with a phased rollout to beta users before general availability. The remaining budget covered "
        + "the extra testing that the new payment flow needed. the support tickets from las"

    let pipeline = SummaryPipeline(engine: engine)
    let transcript = String(repeating: "the team talked about the release and the budget ", count: 20)
    let result = TranscriptionResult(
        segments: [TranscriptSegment(speaker: "You", startTime: 0, endTime: 1, text: transcript, words: [])],
        speakers: ["You"],
        duration: 1.0
    )

    let summary = try await pipeline.summarize(result: result, onProgress: nil)

    #expect(summary.hasSuffix("needed."))
    #expect(!summary.contains("support tickets"))
}

@Test(.timeLimit(.minutes(1))) func summaryPipelineLeavesUntruncatedGenerationAlone() async throws {
    let engine = MockSummaryEngine()
    engine.stubbedTruncated = false
    engine.stubbedSummary = "The group reviewed the quarterly plan and agreed to ship the mobile release first, "
        + "with a phased rollout to beta users before general availability. The remaining budget covered "
        + "the extra testing that the new payment flow needed. the support tickets from las"

    let pipeline = SummaryPipeline(engine: engine)
    let transcript = String(repeating: "the team talked about the release and the budget ", count: 20)
    let result = TranscriptionResult(
        segments: [TranscriptSegment(speaker: "You", startTime: 0, endTime: 1, text: transcript, words: [])],
        speakers: ["You"],
        duration: 1.0
    )

    let summary = try await pipeline.summarize(result: result, onProgress: nil)
    #expect(summary.contains("support tickets from las"))
}

// MARK: - Cap detection

@Test func spentTokenBudgetCountsAsTruncated() {
    #expect(MLXSummarizer.hitTokenCap(reportedLength: false, generated: 1024, maxTokens: 1024))
    #expect(MLXSummarizer.hitTokenCap(reportedLength: false, generated: 1030, maxTokens: 1024))
}

@Test func engineReportedLengthStillCountsAsTruncated() {
    #expect(MLXSummarizer.hitTokenCap(reportedLength: true, generated: 700, maxTokens: 1024))
}

@Test func generationUnderTheCapIsNotTruncated() {
    #expect(!MLXSummarizer.hitTokenCap(reportedLength: false, generated: 1023, maxTokens: 1024))
}

@Test func unknownTokenCountsNeverClaimTruncation() {
    #expect(!MLXSummarizer.hitTokenCap(reportedLength: false, generated: 0, maxTokens: 0))
}

// MARK: - Map partials

@Test(.timeLimit(.minutes(1))) func mapPartialsAreTrimmedBeforeTheFuse() async throws {
    let engine = MockSummaryEngine()
    engine.stubbedTruncated = true
    engine.stubbedSummary = "The team reviewed the release plan, closed the budget review, and agreed to ship "
        + "the mobile beta to a small group of users before general availability. The remaining wo"

    let pipeline = SummaryPipeline(engine: engine)
    let chunkText = String(repeating: "the team talked about the release and the budget ", count: 375)
    let segments = (0..<3).map {
        TranscriptSegment(speaker: "You", startTime: Double($0), endTime: Double($0) + 1, text: chunkText, words: [])
    }
    let result = TranscriptionResult(segments: segments, speakers: ["You"], duration: 3.0)

    _ = try await pipeline.summarize(result: result, onProgress: nil)

    let fusePrompt = try #require(engine.lastUserPrompt)
    #expect(fusePrompt.contains("general availability."))
    #expect(!fusePrompt.contains("The remaining wo"))
}
