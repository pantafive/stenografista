import Foundation
@testable import Stenografista

final class MockSummaryEngine: SummaryEngine, @unchecked Sendable {
    var summarizeCallCount = 0
    var availableModelsCallCount = 0
    var isAvailableCallCount = 0

    var shouldThrow = false
    var throwOnCallIndex: Int?
    var stubbedSummary = "Mock summary"
    var stubbedModels: [String] = ["mock-model:7b"]
    var stubbedAvailable = true

    var callResults: [String]?

    var stubbedResponses: [String]? {
        get { callResults }
        set { callResults = newValue }
    }

    private var callIndex = 0

    var lastTranscript: String?
    var lastSystemPrompt: String?
    var lastUserPrompt: String?

    var lastMaxTokens: Int?

    var lastTemperature: Float?
    var lastRepetitionPenalty: Float?

    var stubbedTruncated = false
    var whileRunning: (() -> Void)?
    var answer: (@Sendable (_ userPrompt: String) async throws -> String)?

    var callHistory: [(system: String, user: String, transcript: String)] = []

    func summarize(transcript: String, systemPrompt: String, userPrompt: String) async throws -> String {
        return try await summarize(transcript: transcript, systemPrompt: systemPrompt, userPrompt: userPrompt, maxTokens: 0)
    }

    func summarize(transcript: String, systemPrompt: String, userPrompt: String, maxTokens: Int) async throws -> String {
        if maxTokens > 0 { lastMaxTokens = maxTokens }
        summarizeCallCount += 1
        whileRunning?()
        lastTranscript = transcript
        lastSystemPrompt = systemPrompt
        lastUserPrompt = userPrompt
        callHistory.append((system: systemPrompt, user: userPrompt, transcript: transcript))

        if let answer { return try await answer(userPrompt) }
        if shouldThrow { throw MockSummaryError.summarizeFailed }
        if let throwIndex = throwOnCallIndex, (summarizeCallCount - 1) == throwIndex {
            throw MockSummaryError.summarizeFailed
        }

        if let results = callResults, callIndex < results.count {
            let result = results[callIndex]
            callIndex += 1
            return result
        }

        return stubbedSummary
    }

    func summarize(transcript: String, systemPrompt: String, userPrompt: String,
                   maxTokens: Int, temperature: Float, repetitionPenalty: Float) async throws -> String {
        lastTemperature = temperature
        lastRepetitionPenalty = repetitionPenalty
        return try await summarize(transcript: transcript, systemPrompt: systemPrompt,
                                   userPrompt: userPrompt, maxTokens: maxTokens)
    }

    func generate(transcript: String, systemPrompt: String, userPrompt: String,
                  maxTokens: Int, temperature: Float, repetitionPenalty: Float) async throws -> SummaryGeneration {
        let text = try await summarize(transcript: transcript, systemPrompt: systemPrompt, userPrompt: userPrompt,
                                       maxTokens: maxTokens, temperature: temperature, repetitionPenalty: repetitionPenalty)
        return SummaryGeneration(text: text, truncated: stubbedTruncated)
    }

    // swiftlint:disable:next async_without_await - mock conforming to SummaryEngine protocol
    func availableModels() async -> [String] {
        availableModelsCallCount += 1
        return stubbedModels
    }

    // swiftlint:disable:next async_without_await - mock conforming to SummaryEngine protocol
    func isAvailable() async -> Bool {
        isAvailableCallCount += 1
        return stubbedAvailable
    }
}

enum MockSummaryError: Error {
    case summarizeFailed
}
