import Foundation
@testable import Stenografista
import Testing

// MARK: - Error Wrapping Tests

@Test func mlxSummarizerErrorWrapFileNotFound() {
    let fakeError = NSError(domain: "test", code: 0, userInfo: [
        NSLocalizedDescriptionKey: "fileNotFound(\"main\")"
    ])
    let wrapped = MLXSummarizerError.wrap(fakeError, modelID: "test-model")
    let desc = "\(wrapped)"
    #expect(desc.contains("download"))
    #expect(desc.contains("test-model"))
    #expect(!desc.contains("fileNotFound"))
    #expect(!desc.contains("main"))
}

@Test func mlxSummarizerErrorWrapGenericError() {
    let fakeError = NSError(domain: "test", code: 0, userInfo: [
        NSLocalizedDescriptionKey: "Metal shader compilation failed"
    ])
    let wrapped = MLXSummarizerError.wrap(fakeError, modelID: "test-model")
    let desc = "\(wrapped)"
    #expect(desc.contains("test-model"))
    #expect(desc.contains("Metal shader"))
}

@Test(.enabled(if: slowTestsEnabled), .timeLimit(.minutes(1)))
func mlxSummarizerRetryAfterFailure() async {
    let engine = MLXSummarizer(modelID: "nonexistent/model-that-does-not-exist")
    do {
        _ = try await engine.summarize(
            transcript: "test", systemPrompt: "test", userPrompt: "test"
        )
        Issue.record("Expected error")
    } catch {
        let desc = "\(error)"
        #expect(desc.contains("nonexistent/model-that-does-not-exist"))
    }

    do {
        _ = try await engine.summarize(
            transcript: "test", systemPrompt: "test", userPrompt: "test"
        )
        Issue.record("Expected error on retry too")
    } catch {
        let desc = "\(error)"
        #expect(desc.contains("nonexistent/model-that-does-not-exist"))
    }
}

// MARK: - Strip Thinking Tests

@Test func stripThinkingRemovesTaggedBlocks() {
    let input = "<think>Let me analyze this...</think>Here is the summary."
    let result = MLXSummarizer.stripThinkingTokens(input)
    #expect(result == "Here is the summary.")
}

@Test func stripThinkingRemovesIncompleteBlock() {
    let input = "<think>Still thinking about this..."
    let result = MLXSummarizer.stripThinkingTokens(input)
    #expect(result == input.trimmingCharacters(in: .whitespacesAndNewlines))
}

@Test func stripThinkingRemovesUntaggedThinkingProcess() {
    let input = """
        Thinking Process:

        1. **Analyze the Request:** The user wants a summary.
        2. **Draft:** Let me write it.

        Обсуждалась подготовка к походу. Решили взять палатку побольше.

        Wait... I need to check something.
        """
    let result = MLXSummarizer.stripThinkingTokens(input)
    #expect(result.hasPrefix("Обсуждалась подготовка"))
    #expect(!result.contains("Thinking Process"))
    #expect(!result.contains("Analyze the Request"))
    #expect(!result.contains("Wait..."))
}

@Test func stripThinkingRemovesWaitLoops() {
    let input = """
        Wait, I need to check the language.
        Wait... looking at the system instruction.
        Actually, the user wants Russian output.

        Встреча была посвящена обсуждению архитектуры.

        Wait... one more check. Yes, Russian.
        """
    let result = MLXSummarizer.stripThinkingTokens(input)
    #expect(result.hasPrefix("Встреча была"))
    #expect(!result.contains("Wait"))
}

@Test func stripThinkingPreservesCleanOutput() {
    let input = "Обсуждалась стратегия. Были приняты решения."
    let result = MLXSummarizer.stripThinkingTokens(input)
    #expect(result == input)
}

// MARK: - Model Family

@Test func onlyQwenGetsThinkingSwitchInTemplate() {
    let qwen = MLXSummarizer.templateContext(for: "mlx-community/Qwen3-8B-4bit-AWQ")
    #expect(qwen?["enable_thinking"] as? Bool == false)
    #expect(MLXSummarizer.templateContext(for: "mlx-community/gemma-4-e4b-it-4bit") == nil)
    #expect(MLXSummarizer.templateContext(for: "mlx-community/gemma-4-12B-it-4bit") == nil)
}

@Test func gemmaResponseKeepsLinesThatLookLikeReasoning() {
    let response = "\nFirst, the team agreed on the release date.\nLet's note that QA signed off.\n"
    #expect(MLXSummarizer.cleanResponse(response, modelID: "mlx-community/gemma-4-e4b-it-4bit")
        == "First, the team agreed on the release date.\nLet's note that QA signed off.")
    #expect(MLXSummarizer.cleanResponse("<think>x</think>Итог.", modelID: "mlx-community/Qwen3-8B-4bit-AWQ") == "Итог.")
}

@Test func gemmaResponseDropsLeadingThoughtChannel() {
    let id = "mlx-community/gemma-4-12B-it-4bit"
    #expect(MLXSummarizer.cleanResponse("<|channel>thought\nPlan the answer.<channel|>Команда договорилась.", modelID: id)
        == "Команда договорилась.")
    #expect(MLXSummarizer.cleanResponse("\n<|channel>thought\nPlan the answer, then", modelID: id) == "")
    #expect(MLXSummarizer.cleanResponse("Итог.\n<|channel>x<channel|>", modelID: id) == "Итог.\n<|channel>x<channel|>")
}

// MARK: - Helpers

private func isAppleSilicon() -> Bool {
    #if arch(arm64)
    return true
    #else
    return false
    #endif
}
