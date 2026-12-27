import Foundation
import FoundationModels
import NaturalLanguage

enum RecordingTitle {
    typealias Ask = @Sendable (_ instructions: String, _ prompt: String) async throws -> String

    struct PromptTooLong: Error {}

    // MARK: - Shown until there is a title

    static func placeholder(
        for mergedPath: String, metadata: RecordingMetadata?, appName: String?, registry: SpeakerRegistering?
    ) -> String? {
        func people(_ names: [String]) -> [String] {
            var seen: Set<String> = []
            return names.filter { name in
                seen.insert(name).inserted && registry.map { !CallVoiceEnrollment.isGeneric(name, in: $0) } ?? true
            }
        }
        var names = people((SpeakerNameResolver.resolve(metadata: metadata, registry: registry) ?? [:])
            .filter { $0.key != "Host" }
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map(\.value))
        let call = names.isEmpty ? CallTimeline.load(fromCallFile: CallIdentityMatcher.callFilePath(for: mergedPath)) : nil
        if let call { names = people(call.segments.compactMap { CallTimeline.displayName(ofSpeaker: $0.speaker) }) }
        if names.count > 3 { names = names.prefix(2) + ["\(names.count - 2) others"] }
        guard names.isEmpty else {
            return "Call with " + names.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
        }
        let services = ["meet": "Google Meet", "jitsi": "Jitsi Meet"]
        return (call?.service.flatMap { services[$0] } ?? appName).map { "\($0) call" }
    }

    // MARK: - Written from the transcript

    static func write(
        for mergedPath: String, transcript: TranscriptionResult, language chosen: String? = nil, ask: Ask
    ) async throws -> Bool {
        let metaPath = PathUtils.metaPath(for: mergedPath)
        guard RecordingMetadataStore.awaitsGeneratedTitle(at: metaPath),
              let title = try await Self.title(
                  of: Summarizer.formatTranscript(transcript, withSpeakers: false), language: chosen, ask: ask
              ) else { return false }
        return RecordingMetadataStore.saveGeneratedTitle(title, to: metaPath)
    }

    static func title(of transcript: String, language chosen: String? = nil, ask: Ask) async throws -> String? {
        guard let opening = Self.opening(of: transcript, words: 800) else { return nil }
        let spoken = SummaryPipeline.detectLanguage(opening)
        let language = SummaryPipeline.resolveLanguage(chosen, transcript: opening)
        let answer: String
        do {
            answer = try await ask(instructions, prompt(opening, language: language))
        } catch is PromptTooLong {
            guard let half = Self.opening(of: opening, words: 400) else { return nil }
            answer = try await ask(instructions, prompt(half, language: language))
        }
        guard let title = Summarizer.cleanTitle(answer) else { return nil }
        return language != spoken || isWritten(title, in: spoken, of: opening) ? title : nil
    }

    private static let instructions = "You write short factual titles for recordings. You answer with the title and nothing else."

    private static func prompt(_ opening: String, language: String) -> String {
        """
        Below is the beginning of a speech-recognition transcript of a recorded conversation. \
        Some words are recognized wrongly.

        \(opening)

        Write a title for that recording in \(Summarizer.languageName(for: language)), 3 to 7 words, naming what \
        was actually discussed. Never use a person's name. Output only the title, on one line, \
        with no quotes and no explanation.
        """
    }

    private static let fewestWordsWithATopic = 30

    private static func opening(of text: String, words limit: Int) -> String? {
        let words = Self.words(of: text)
        guard words.count >= fewestWordsWithATopic, let end = words.prefix(limit).last?.endIndex else { return nil }
        return String(text[..<end])
    }

    private static func words(of text: String) -> [Substring] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex).map { text[$0] }
    }

    private static func isWritten(_ title: String, in language: String, of call: String) -> Bool {
        let words = Self.words(of: title)
        let wordsOfOtherScripts = words.filter { $0.range(of: #"[\p{L}--\p{Latin}]"#, options: .regularExpression) != nil }
        guard wordsOfOtherScripts.isEmpty else {
            return isPlausible(wordsOfOtherScripts.joined(separator: " "), in: language)
        }
        let saidInTheCall = Set(Self.words(of: call).map { $0.lowercased() })
        let ownWords = words.filter { !saidInTheCall.contains($0.lowercased()) }
        return ownWords.isEmpty || isPlausible(title, in: language) || isPlausible(ownWords.joined(separator: " "), in: language)
    }

    private static func isPlausible(_ text: String, in language: String) -> Bool {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [NLLanguage(language), .english]
        recognizer.processString(text)
        return recognizer.languageHypotheses(withMaximum: 2)[NLLanguage(language)] ?? 0 > 0.1
    }

    // MARK: - Apple's on-device model

    static var isAppleModelAvailable: Bool {
        guard #available(macOS 26.0, *) else { return false }
        return SystemLanguageModel.default.isAvailable
    }

    static let askAppleModel: Ask = { instructions, prompt in
        guard #available(macOS 26.0, *) else { throw CancellationError() }
        let model = SystemLanguageModel.default
        let answerTokens = 48
        if #available(macOS 26.4, *) {
            let used = try await model.tokenCount(for: instructions + prompt)
            let marginForMarkup = 50
            if used + answerTokens + marginForMarkup > model.contextSize { throw PromptTooLong() }
        }
        return try await LanguageModelSession(model: model, instructions: instructions)
            .respond(to: prompt, options: GenerationOptions(maximumResponseTokens: answerTokens)).content
    }
}
