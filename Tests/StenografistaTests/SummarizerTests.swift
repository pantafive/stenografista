import Foundation
@testable import Stenografista
import Testing

private let testTranscriptText = """
We discussed the quarterly roadmap and agreed to prioritize the mobile launch over desktop \
improvements. The team raised concerns about timeline feasibility given current staffing levels. \
Marketing suggested a phased rollout starting with beta users in the first two weeks followed by \
a general availability release. Engineering committed to delivering the core features by end of month. \
The product manager outlined the key milestones for the next quarter including the beta release date, \
the feedback collection period, and the final launch window. We reviewed the competitive landscape \
and noted that several competitors have already shipped similar features. The design team presented \
updated mockups for the onboarding flow which received positive feedback from stakeholders. We also \
discussed the technical debt backlog and agreed to allocate twenty percent of sprint capacity to \
addressing critical items. The QA lead raised concerns about test coverage in the payment module \
and requested additional resources for automated testing. We reviewed customer support tickets from \
the last month and identified three recurring issues that need immediate attention. The infrastructure \
team reported that server costs have increased by fifteen percent due to higher traffic volumes. We \
discussed potential optimizations including caching strategies and database query improvements. The \
security audit findings were reviewed and all critical vulnerabilities have been patched. Two medium \
severity items remain and are scheduled for the next sprint. The HR department announced upcoming \
team building events and reminded everyone about the annual review process starting next month. We \
closed the meeting by reviewing action items and confirming the next meeting date. The CEO emphasized \
the importance of staying focused on customer satisfaction metrics while scaling the platform. Several \
team members volunteered to lead cross-functional working groups on key initiatives. The finance team \
provided an update on budget utilization showing we are currently under budget by eight percent. We \
discussed reallocating unused funds to accelerate the hiring pipeline for senior engineers. The legal \
team flagged upcoming regulatory changes that may affect our data processing practices. The operations \
team shared metrics showing a ninety-nine point nine percent uptime achievement for the quarter. \
Customer acquisition costs have decreased by twelve percent compared to the previous quarter. The \
partnership team announced a new strategic alliance that could significantly expand our market reach. \
We reviewed the content calendar for the upcoming product launch and assigned responsibilities. The \
analytics team demonstrated a new dashboard for tracking user engagement metrics in real time. Several \
improvements to the notification system were proposed to reduce alert fatigue among users.
"""

// MARK: - Summarizer Tests

@Test func summarizerFormatsTranscriptFromSegments() {
    let result = TranscriptionResult(
        segments: [
            TranscriptSegment(
                speaker: "You",
                startTime: 0.0,
                endTime: 1.0,
                text: "Hello there",
                words: []
            ),
            TranscriptSegment(
                speaker: "S1",
                startTime: 1.0,
                endTime: 2.0,
                text: "Hi, how are you?",
                words: []
            )
        ],
        speakers: ["You", "S1"],
        duration: 2.0
    )

    let formatted = Summarizer.formatTranscript(result)
    #expect(formatted == "[Host] Hello there\n[Speaker 1] Hi, how are you?")
}

@Test func humanReadableLabelMappings() {
    #expect(Summarizer.humanReadableLabel("You") == "Host")
    #expect(Summarizer.humanReadableLabel("Them") == "Speaker 1")
    #expect(Summarizer.humanReadableLabel("Unknown") == "Unknown Speaker")
    #expect(Summarizer.humanReadableLabel("S1") == "Speaker 1")
    #expect(Summarizer.humanReadableLabel("S2") == "Speaker 2")
    #expect(Summarizer.humanReadableLabel("S10") == "Speaker 10")
    #expect(Summarizer.humanReadableLabel("CustomLabel") == "CustomLabel")
}

@Test(.timeLimit(.minutes(1))) func summarizerWritesSummaryFile() async throws {
    let engine = MockSummaryEngine()
    engine.stubbedSummary = "# Meeting Summary\n\nKey decisions were made."

    let summarizer = Summarizer(engine: engine)

    let result = TranscriptionResult(
        segments: [
            TranscriptSegment(
                speaker: "You",
                startTime: 0.0,
                endTime: 1.0,
                text: testTranscriptText,
                words: []
            )
        ],
        speakers: ["You"],
        duration: 1.0
    )

    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("test_summarize_merged.m4a").path
    let expectedPath = Summarizer.summaryPath(for: mergedPath)

    _ = try await summarizer.summarize(result, for: mergedPath)

    let written = try String(contentsOfFile: expectedPath, encoding: .utf8)
    #expect(written.contains("# Meeting Summary\n\nKey decisions were made."))

    try? FileManager.default.removeItem(atPath: expectedPath)
    try? FileManager.default.removeItem(atPath: PathUtils.summaryDebugPath(for: mergedPath))
}

@Test(.timeLimit(.minutes(1))) func summarizerThrowsOnEmptyTranscript() async throws {
    let engine = MockSummaryEngine()
    let summarizer = Summarizer(engine: engine)

    let result = TranscriptionResult(segments: [], speakers: [], duration: 0.0)

    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("empty_merged.m4a").path

    await #expect(throws: SummarizerError.self) {
        try await summarizer.summarize(result, for: mergedPath)
    }
}

@Test(.timeLimit(.minutes(1))) func summarizerPropagatesEngineErrors() async throws {
    let engine = MockSummaryEngine()
    engine.shouldThrow = true
    let summarizer = Summarizer(engine: engine)

    let result = TranscriptionResult(
        segments: [
            TranscriptSegment(
                speaker: "You",
                startTime: 0.0,
                endTime: 1.0,
                text: testTranscriptText,
                words: []
            )
        ],
        speakers: ["You"],
        duration: 1.0
    )

    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("error_merged.m4a").path

    await #expect(throws: MockSummaryError.self) {
        try await summarizer.summarize(result, for: mergedPath)
    }
}

@Test(.timeLimit(.minutes(1))) func summarizerCustomPromptExtendsNarrativeAndStripsSpeakers() async throws {
    let engine = MockSummaryEngine()
    engine.stubbedSummary = "A custom narrative summary output of sufficient length."

    let summarizer = Summarizer(
        engine: engine,
        promptTemplate: .custom,
        customPrompt: "Translate this to French:\n{transcript}"
    )

    let result = TranscriptionResult(
        segments: [
            TranscriptSegment(
                speaker: "You",
                startTime: 0.0,
                endTime: 1.0,
                text: testTranscriptText,
                words: []
            )
        ],
        speakers: ["You"],
        duration: 1.0
    )

    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("custom_merged.m4a").path

    _ = try await summarizer.summarize(result, for: mergedPath)

    #expect(engine.callHistory.last?.user.contains("Translate this to French") == true)
    #expect(engine.callHistory.last?.user.contains("quarterly roadmap") == true)
    #expect(engine.callHistory.last?.user.contains("[Host]") == false)

    try? FileManager.default.removeItem(atPath: Summarizer.summaryPath(for: mergedPath))
    try? FileManager.default.removeItem(atPath: PathUtils.summaryDebugPath(for: mergedPath))
}

@Test func summaryPathDerivation() {
    #expect(Summarizer.summaryPath(for: "/tmp/2025-01-15_14-30-00_merged.m4a") == "/tmp/2025-01-15_14-30-00_summary.md")
    #expect(Summarizer.summaryPath(for: "/records/session_merged.m4a") == "/records/session_summary.md")
}

// swiftlint:disable:next async_without_await unneeded_throws_rethrows - async throws context required by Swift Testing, no await/throw in body
@Test(.timeLimit(.minutes(1))) func summarizerAsyncCallsCompletionCallback() async throws {
    let engine = MockSummaryEngine()
    engine.stubbedSummary = "Async summary of the meeting discussing project timeline and deliverables"

    let summarizer = Summarizer(engine: engine)

    let result = TranscriptionResult(
        segments: [
            TranscriptSegment(
                speaker: "You",
                startTime: 0.0,
                endTime: 1.0,
                text: testTranscriptText,
                words: []
            )
        ],
        speakers: ["You"],
        duration: 1.0
    )

    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("async_merged.m4a").path

    let box = CallbackBox()
    summarizer.onSummaryComplete = { path, r in
        box.set(path: path, result: r)
    }

    summarizer.summarizeAsync(result, for: mergedPath)
    let completed = summarizer.waitForCompletion(timeout: 5)
    #expect(completed)

    let value = box.get()
    #expect(value != nil)
    #expect(value?.path == mergedPath)
    if case .success(let summary) = value?.result {
        #expect(summary.contains("Async summary"))
    } else {
        Issue.record("Expected success result")
    }

    try? FileManager.default.removeItem(atPath: Summarizer.summaryPath(for: mergedPath))
    try? FileManager.default.removeItem(atPath: PathUtils.summaryDebugPath(for: mergedPath))
}

// MARK: - Language Name Helper Tests

@Test func languageNameKnownCodes() {
    #expect(Summarizer.languageName(for: "ru") == "Russian")
    #expect(Summarizer.languageName(for: "en") == "English")
    #expect(Summarizer.languageName(for: "de") == "German")
    #expect(Summarizer.languageName(for: "fr") == "French")
    #expect(Summarizer.languageName(for: "ja") == "Japanese")
}

@Test func languageNameUnknownCodeFallsBackToCode() {
    #expect(Summarizer.languageName(for: "zzz") == "zzz")
}

// MARK: - Map-Reduce Tests

@Test(.timeLimit(.minutes(1))) func summarizerMapReduceForLongTranscript() async throws {
    let engine = MockSummaryEngine()
    engine.callResults = [
        "Title of the call",
        "Summary of chunk 1",
        "Summary of chunk 2"
    ]
    engine.stubbedSummary = "A combined narrative summary of the whole conversation."

    let summarizer = Summarizer(engine: engine)

    var segments = [TranscriptSegment]()
    let longText = String(repeating: "word ", count: 1000)
    for i in 0..<20 {
        segments.append(TranscriptSegment(
            speaker: i % 2 == 0 ? "You" : "Them",
            startTime: Double(i),
            endTime: Double(i + 1),
            text: longText,
            words: []
        ))
    }

    let result = TranscriptionResult(
        segments: segments,
        speakers: ["You", "Them"],
        duration: 20.0
    )

    let tmpDir = NSTemporaryDirectory()
    let mergedPath = URL(fileURLWithPath: tmpDir).appendingPathComponent("long_chunk_test_merged.m4a").path

    _ = try await summarizer.summarize(result, for: mergedPath)

    #expect(engine.summarizeCallCount > 2)
    #expect(engine.callHistory.last?.user.contains("Summary of chunk 1") == true)

    try? FileManager.default.removeItem(atPath: Summarizer.summaryPath(for: mergedPath))
    try? FileManager.default.removeItem(atPath: PathUtils.summaryDebugPath(for: mergedPath))
}

private func requestsToSummarize(_ sentence: String, times: Int) async throws -> Int {
    let engine = MockSummaryEngine()
    engine.stubbedSummary = "双方约定明天下午三点在二楼开会。"
    let segments = (0..<times).map {
        TranscriptSegment(speaker: "You", startTime: Double($0), endTime: Double($0 + 1), text: sentence, words: [])
    }
    let result = TranscriptionResult(segments: segments, speakers: ["You"], duration: Double(times))
    _ = try await SummaryPipeline(engine: engine).summarize(result: result, onProgress: nil)
    return engine.summarizeCallCount
}

@Test(.timeLimit(.minutes(1)), arguments: [
    "明天下午三点的会议照常开，不过地点改到二楼的小会议室了。",
    "明日の三時の会議は予定どおりです。場所は二階の会議室に変わりました。",
    "พรุ่งนี้บ่ายสามโมงยังประชุมเหมือนเดิม แต่เปลี่ยนไปใช้ห้องประชุมเล็กชั้นสอง"
])
func summarizesLanguagesWrittenWithoutSpaces(sentence: String) async throws {
    #expect(try await requestsToSummarize(sentence, times: 1) == 1)
    #expect(try await requestsToSummarize(sentence, times: 600) > 2)
}

// MARK: - Deduplication Tests

@Test func deduplicateRemovesConsecutiveDuplicateLines() {
    let input = "line1\nline2\nline2\nline3"
    let result = Summarizer.deduplicateLines(input)
    #expect(result == "line1\nline2\nline3")
}

@Test func deduplicateRemovesConsecutiveDuplicateParagraphs() {
    let input = "para1\n\npara2\n\npara2\n\npara3"
    let result = Summarizer.deduplicateLines(input)
    #expect(result == "para1\n\npara2\n\npara3")
}

@Test func deduplicatePreservesNonConsecutiveDuplicates() {
    let input = "line1\nline2\nline1"
    let result = Summarizer.deduplicateLines(input)
    #expect(result == "line1\nline2\nline1")
}

@Test func deduplicateRemovesRepeatedBlocksABAB() {
    let input = "line A\nline B\nline A\nline B\nline C"
    let result = Summarizer.deduplicateLines(input)
    #expect(result == "line A\nline B\nline C")
}

@Test func deduplicateRemovesRepeatedBlocksABCABC() {
    let input = "line A\nline B\nline C\nline A\nline B\nline C\nline D"
    let result = Summarizer.deduplicateLines(input)
    #expect(result == "line A\nline B\nline C\nline D")
}

// MARK: - SummaryPipeline Validation Tests

@Test(.timeLimit(.minutes(1))) func summaryPipelineReportsProgress() async throws {
    let engine = MockSummaryEngine()
    engine.stubbedSummary = "Summary of the meeting discussion and decisions made during the session"

    let pipeline = SummaryPipeline(engine: engine)

    let result = TranscriptionResult(
        segments: [
            TranscriptSegment(speaker: "You", startTime: 0, endTime: 1, text: testTranscriptText, words: [])
        ],
        speakers: ["You"],
        duration: 1.0
    )

    var progressEvents = [PipelineProgress]()
    _ = try await pipeline.summarize(result: result) { progress in
        progressEvents.append(progress)
    }

    #expect(progressEvents.contains(.summarizing))
}

@Test func summaryPipelineValidateOutputDetectsDegeneratePatterns() {
    #expect(SummaryPipeline.validateOutput("Hi") != nil)
    #expect(SummaryPipeline.validateOutput("Short") != nil)

    #expect(SummaryPipeline.validateOutput("This is a reasonably long meeting summary that covers the key points discussed.") == nil)

    #expect(SummaryPipeline.validateOutput("Your task is to summarize the following meeting transcript into a brief summary.") != nil)
    #expect(SummaryPipeline.validateOutput("You are a meeting summarizer. Here is the output.") != nil)

    #expect(SummaryPipeline.validateOutput("*   Task: Summarize the following transcript into meeting notes.") != nil)
    #expect(SummaryPipeline.validateOutput("- Input: The transcript contains a discussion about...") != nil)

    let metaBullets = """
        * Task: Write brief meeting notes based on provided facts.
        * Input: A list of extracted facts from the transcript.
        * Output: A concise meeting summary in paragraph form.
        * Constraints: Keep it under 500 words.
        """
    #expect(SummaryPipeline.validateOutput(metaBullets) != nil)

    let mixedBullets = """
        * The team discussed the new feature rollout timeline.
        * Task: Assign reviewers for the code changes.
        * Budget was approved for Q3 marketing campaign.
        """
    #expect(SummaryPipeline.validateOutput(mixedBullets) == nil)
}

@Test func summaryPipelineValidateOutputDetectsRepetition() {
    let repetitive = (0..<10).map { _ in "The same line repeated many times" }.joined(separator: "\n")
    #expect(SummaryPipeline.validateOutput(repetitive) != nil)

    let varied = """
        First topic was discussed at length.
        Second topic covered the budget.
        Third topic was about the timeline.
        Fourth point addressed team structure.
        Fifth item was the marketing plan.
        """
    #expect(SummaryPipeline.validateOutput(varied) == nil)
}

@Test func summaryPipelineDetectsRegurgitation() {
    let transcript = """
        Добрый вечер, начнём с огорода. Помидоры в этом году взошли поздно, рассада вытянулась.
        Огурцы в теплице дают урожай, но листья желтеют, наверное, мало подкормки.
        Мы поливаем по вечерам из бочки, потому что вода из скважины слишком холодная.
        Кабачков столько, что соседи уже отказываются их брать, придётся мариновать.
        Здесь я согласен, грядки надо мульчировать соломой, тогда сорняков меньше.
        Осенью стоит посадить чеснок под зиму и закрыть клубнику лапником от мороза.
        """

    let copy = transcript + " " + transcript
    #expect(SummaryPipeline.echoRatio(copy, of: transcript) > 0.5)
    #expect(SummaryPipeline.isRegurgitation(copy, of: transcript))

    let summary = """
        Участники обсудили сезон на даче: поздние всходы томатов, пожелтевшую листву огурцов
        и тёплый полив вечером. Избыток кабачков решено заготовить впрок. Прозвучало согласие
        укрывать грядки мульчей против сорняков, а осенью высадить озимый чеснок и укрыть
        ягодные кусты от холодов, чтобы следующий урожай получился ровнее и обильнее.
        Других тем по существу разговора не поднималось вовсе.
        """
    #expect(SummaryPipeline.echoRatio(summary, of: transcript) < 0.3)
    #expect(!SummaryPipeline.isRegurgitation(summary, of: transcript))

    #expect(!SummaryPipeline.isRegurgitation("Краткий разговор о даче.", of: transcript))
}

// MARK: - Default Quality Tests

@Test func defaultSummaryQualityIsQuick() {
    let config = Config()
    #expect(config.summaryQuality == .quick)
}

// MARK: - Pipeline Debug Logger Tests

@Test func pipelineDebugLoggerWritesContent() throws {
    let logger = PipelineDebugLogger()
    logger.setHeader(model: "test-model", transcriptWords: 100)
    logger.logPhase(
        name: "Test Phase",
        systemPrompt: "You are helpful.",
        userPrompt: "Summarize this.",
        output: "A summary.",
        duration: 1.5
    )

    #expect(logger.hasContent == true)

    let tmpPath = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("debug_test.md").path
    try logger.write(to: tmpPath)

    let content = try String(contentsOfFile: tmpPath, encoding: .utf8)
    #expect(content.contains("# Summary Pipeline Debug Log"))
    #expect(content.contains("Model: test-model"))
    #expect(content.contains("Transcript words: 100"))
    #expect(content.contains("## Phase: Test Phase"))
    #expect(content.contains("You are helpful."))
    #expect(content.contains("Summarize this."))
    #expect(content.contains("A summary."))
    #expect(content.contains("Duration: 1.5s"))

    try? FileManager.default.removeItem(atPath: tmpPath)
}

@Test func pipelineDebugLoggerHasContentFalseWhenEmpty() {
    let logger = PipelineDebugLogger()
    #expect(logger.hasContent == false)
}

@Test func summaryDebugPathDerivation() {
    #expect(PathUtils.summaryDebugPath(for: "/tmp/2025-01-15_14-30-00_merged.m4a") == "/tmp/2025-01-15_14-30-00_summary_debug.md")
}

// MARK: - Pipeline Aborted Error

@Test(.timeLimit(.minutes(1))) func summaryPipelineAbortsOnRepeatedValidationFailure() async throws {
    let engine = MockSummaryEngine()
    engine.callResults = [
        "Hi",
        "Hi"
    ]

    let pipeline = SummaryPipeline(engine: engine)

    let result = TranscriptionResult(
        segments: [
            TranscriptSegment(speaker: "You", startTime: 0, endTime: 1, text: testTranscriptText, words: [])
        ],
        speakers: ["You"],
        duration: 1.0
    )

    await #expect(throws: SummarizerError.self) {
        try await pipeline.summarize(result: result, onProgress: nil)
    }
}

// MARK: - Helpers

/// Thread-safe box for capturing async callback results in tests.
private final class CallbackBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: (path: String, result: Result<String, Error>)?

    func set(path: String, result: Result<String, Error>) {
        lock.lock()
        _value = (path, result)
        lock.unlock()
    }

    func get() -> (path: String, result: Result<String, Error>)? {
        lock.lock()
        defer { lock.unlock() }
        return _value
    }
}
