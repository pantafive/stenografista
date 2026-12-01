import Foundation
@testable import Stenografista
import Testing

// MARK: - SummaryLengthPolicy Tests

@Test func policyMicroRecordingSkipsSummary() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 5)
    #expect(policy.skipSummary == true)
    #expect(policy.maxTokens == 0)
    #expect(policy.targetWords == 0)
    #expect(policy.targetParagraphs == 0)
}

@Test func policyBoundary9SkipsSummary() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 9)
    #expect(policy.skipSummary == true)
}

@Test func policyBoundary10OneParagraph() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 10)
    #expect(policy.skipSummary == false)
    #expect(policy.targetWords == 30)
    #expect(policy.targetParagraphs == 1)
    #expect(policy.maxTokens == 256)
}

@Test func policyBoundary99StillOneParagraph() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 99)
    #expect(policy.skipSummary == false)
    #expect(policy.targetParagraphs == 1)
    #expect(policy.targetWords == 30)
}

@Test func policyBoundary100OneParagraph512Tokens() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 100)
    #expect(policy.skipSummary == false)
    #expect(policy.targetWords == 80)
    #expect(policy.targetParagraphs == 1)
    #expect(policy.maxTokens == 512)
}

@Test func policyBoundary499StillOneParagraph() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 499)
    #expect(policy.targetParagraphs == 1)
    #expect(policy.targetWords == 80)
}

@Test func policyBoundary500TwoParagraphs() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 500)
    #expect(policy.skipSummary == false)
    #expect(policy.targetWords == 120)
    #expect(policy.targetParagraphs == 2)
    #expect(policy.maxTokens == 512)
}

@Test func policyBoundary999StillTwoParagraphs() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 999)
    #expect(policy.targetParagraphs == 2)
    #expect(policy.targetWords == 120)
}

@Test func policyBoundary1000ThreeParagraphs() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 1000)
    #expect(policy.skipSummary == false)
    #expect(policy.targetWords == 200)
    #expect(policy.targetParagraphs == 3)
    #expect(policy.maxTokens == 1024)
}

@Test func policyBoundary2999StillThreeParagraphs() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 2999)
    #expect(policy.targetParagraphs == 3)
}

@Test func policyBoundary3000FourParagraphs() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 3000)
    #expect(policy.targetWords == 350)
    #expect(policy.targetParagraphs == 4)
    #expect(policy.maxTokens == 1536)
}

@Test func policyBoundary7999StillFourParagraphs() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 7999)
    #expect(policy.targetParagraphs == 4)
}

@Test func policyBoundary8000FiveParagraphs() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 8000)
    #expect(policy.targetWords == 500)
    #expect(policy.targetParagraphs == 5)
    #expect(policy.maxTokens == 2048)
}

@Test func policyBoundary14999StillFiveParagraphs() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 14999)
    #expect(policy.targetParagraphs == 5)
}

@Test func policyBoundary15000SixParagraphs() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 15000)
    #expect(policy.targetWords == 700)
    #expect(policy.targetParagraphs == 6)
    #expect(policy.maxTokens == 3072)
    #expect(policy.skipSummary == false)
}

@Test func policyVeryLongTranscript() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 50000)
    #expect(policy.targetWords == 700)
    #expect(policy.targetParagraphs == 6)
    #expect(policy.maxTokens == 3072)
}

@Test func policyZeroWords() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 0)
    #expect(policy.skipSummary == true)
}

// MARK: - Prompt Guidance Tests

@Test func promptGuidanceSkipSummaryReturnsEmpty() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 5)
    #expect(policy.promptGuidance == "")
}

@Test func promptGuidanceOneParagraph() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 50)
    #expect(policy.promptGuidance == "Write approximately 30 words in one short paragraph.")
}

@Test func promptGuidanceMultipleParagraphs() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 500)
    #expect(policy.promptGuidance == "Write approximately 120 words in 2 paragraphs.")
}

@Test func promptGuidanceThreeParagraphs() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 2000)
    #expect(policy.promptGuidance == "Write approximately 200 words in 3 paragraphs.")
}

@Test func promptGuidanceLargeTranscript() {
    let policy = SummaryLengthPolicy.forTranscript(wordCount: 20000)
    #expect(policy.promptGuidance == "Write approximately 700 words in 6 paragraphs.")
}
