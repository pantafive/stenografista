import Foundation
@testable import Stenografista
import Testing

private let russianSummary = """
    Участники обсудили сроки выпуска мобильного приложения и договорились сначала выкатить \
    бета-версию для небольшой группы пользователей. Отдельно разобрали расходы на инфраструктуру: \
    они выросли примерно на пятнадцать процентов из-за возросшего трафика. Решили вернуться к \
    вопросу оптимизации запросов к базе данных на следующей неделе.
    """

private let englishSummary = """
    The group agreed to ship the mobile beta to a small set of users before general availability, \
    and to hold the desktop work until the next quarter. Infrastructure spend rose by roughly \
    fifteen percent on higher traffic, so query optimisation was moved up the list.
    """

// MARK: - Prompt and sampling

@Test(.timeLimit(.minutes(1))) func generateTitleNamesRussianAndUsesNarrativeSampling() async throws {
    let engine = MockSummaryEngine()
    engine.stubbedSummary = "Сроки релиза и расходы"
    let summarizer = Summarizer(engine: engine)

    let title = try await summarizer.generateTitle(russianSummary)

    let detected = Summarizer.languageName(for: SummaryPipeline.detectLanguage(russianSummary))
    #expect(detected == "Russian")
    #expect(engine.lastUserPrompt?.contains("in \(detected)") == true)
    #expect(title == "Сроки релиза и расходы")
    #expect(engine.lastMaxTokens == 48)
    #expect(engine.lastTemperature == Float(0.4))
    #expect(engine.lastRepetitionPenalty == Float(1.15))
}

@Test(.timeLimit(.minutes(1))) func generateTitleNamesEnglishAndAvoidsGenreWording() async throws {
    let engine = MockSummaryEngine()
    engine.stubbedSummary = "Mobile beta and infrastructure spend"
    let summarizer = Summarizer(engine: engine)

    _ = try await summarizer.generateTitle(englishSummary)

    let prompt = (engine.lastSystemPrompt ?? "") + (engine.lastUserPrompt ?? "")
    let detected = Summarizer.languageName(for: SummaryPipeline.detectLanguage(englishSummary))
    #expect(detected == "English")
    #expect(prompt.contains("in \(detected)"))
    #expect(prompt.lowercased().contains("meeting") == false)
    #expect(prompt.contains("Never use a person's name"))
}

@Test(.timeLimit(.minutes(1))) func generateTitleThrowsOnEmptySummary() async throws {
    let engine = MockSummaryEngine()
    let summarizer = Summarizer(engine: engine)

    await #expect(throws: SummarizerError.self) {
        try await summarizer.generateTitle("   \n  ")
    }
    #expect(engine.summarizeCallCount == 0)
}

// MARK: - Response cleanup

@Test func cleanTitleStripsQuotesAndKeepsFirstLine() {
    let raw = "\"Release plan review\"\n\nThis title captures the main topic of the recording."
    #expect(Summarizer.cleanTitle(raw, fallbackSource: englishSummary) == "Release plan review")
}

@Test func cleanTitleStripsMarkdownAndTitleLabel() {
    #expect(Summarizer.cleanTitle("# Title: Release plan review", fallbackSource: englishSummary) == "Release plan review")
    #expect(Summarizer.cleanTitle("«Сроки релиза»", fallbackSource: russianSummary) == "Сроки релиза")
}

@Test func cleanTitleFallsBackWhenResponseIsUnusable() {
    let runOn = "This recording is a long conversation in which the participants go through the roadmap, "
        + "the budget and several other items one after another without pausing."
    #expect(Summarizer.cleanTitle(runOn, fallbackSource: russianSummary)
        == "Участники обсудили сроки выпуска мобильного приложения и")
    #expect(Summarizer.cleanTitle("   ", fallbackSource: russianSummary)
        == "Участники обсудили сроки выпуска мобильного приложения и")
}

@Test func fallbackTitleTakesFirstSevenWordsOfFirstSentence() {
    #expect(Summarizer.fallbackTitle(from: "Один. Два.") == "Один")
    #expect(Summarizer.fallbackTitle(from: englishSummary)
        == "The group agreed to ship the mobile")
}

// MARK: - Language agreement with the summary

private func russianTranscript() -> TranscriptionResult {
    let russian = String(repeating: "участники обсудили сроки выпуска и расходы на инфраструктуру ", count: 5)
    return TranscriptionResult(
        segments: [TranscriptSegment(speaker: "You", startTime: 0, endTime: 1, text: russian, words: [])],
        speakers: ["You"],
        duration: 1.0
    )
}

private func tempMergedPath(_ label: String) -> String {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("title_\(label)_\(UUID().uuidString)_merged.m4a").path
}

private func removeOutputs(for mergedPath: String) {
    try? FileManager.default.removeItem(atPath: Summarizer.summaryPath(for: mergedPath))
    try? FileManager.default.removeItem(atPath: PathUtils.metaPath(for: mergedPath))
}

@Test(.timeLimit(.minutes(1))) func titleUsesTheLanguageTheSummaryWasWrittenIn() async throws {
    let engine = MockSummaryEngine()
    engine.stubbedSummary = "A short English mock summary of the conversation that was recorded."
    let summarizer = Summarizer(engine: engine)

    let mergedPath = tempMergedPath("language")
    defer { removeOutputs(for: mergedPath) }

    let summary = try await summarizer.summarize(russianTranscript(), for: mergedPath)
    summarizer.generateTitleAsync(summary, for: mergedPath)
    #expect(summarizer.waitForCompletion(timeout: 30))

    #expect(engine.lastUserPrompt?.contains("in Russian") == true)
    #expect(RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))?.summaryLanguage == "ru")
}

@Test(.timeLimit(.minutes(1))) func titleLanguageDoesNotLeakBetweenRecordings() async throws {
    let engine = MockSummaryEngine()
    engine.stubbedSummary = "A mock summary of the recorded conversation, long enough to pass validation."
    let summarizer = Summarizer(engine: engine)

    let russianPath = tempMergedPath("leak_ru")
    let backfillPath = tempMergedPath("leak_en")
    defer {
        removeOutputs(for: russianPath)
        removeOutputs(for: backfillPath)
    }

    _ = try await summarizer.summarize(russianTranscript(), for: russianPath)
    #expect(engine.lastUserPrompt?.contains("Russian") == true)

    summarizer.generateTitleAsync(englishSummary, for: backfillPath)
    #expect(summarizer.waitForCompletion(timeout: 30))

    #expect(engine.lastUserPrompt?.contains("in English") == true)
    #expect(engine.lastUserPrompt?.contains("in Russian") == false)
}

@Test(.timeLimit(.minutes(1))) func failedSummaryStoresNoLanguage() async throws {
    let engine = MockSummaryEngine()
    engine.shouldThrow = true
    let summarizer = Summarizer(engine: engine)

    let mergedPath = tempMergedPath("failed")
    defer { removeOutputs(for: mergedPath) }

    await #expect(throws: (any Error).self) {
        try await summarizer.summarize(russianTranscript(), for: mergedPath)
    }

    #expect(RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))?.summaryLanguage == nil)
}

// MARK: - Scripts without word spaces

private let japaneseSummary = "参加者はモバイルアプリのリリース時期について話し合い、まず少人数のユーザーにベータ版を配布することで合意し、"
    + "その後インフラ費用の増加についても検討した。データベースへの問い合わせの最適化は来週あらためて議論する。"

private let chineseSummary = "参与者讨论了移动应用的发布时间，决定先向一小部分用户推出测试版，并且审查了基础设施成本的增长情况。"
    + "数据库查询优化的问题将在下周再次讨论。"

private let thaiSummary = "ผู้เข้าร่วมหารือเกี่ยวกับกำหนดการเปิดตัวแอปพลิเคชันบนมือถือและตกลงกันว่าจะปล่อยรุ่นทดลอง"
    + "ให้ผู้ใช้กลุ่มเล็กก่อนจากนั้นจึงพูดถึงค่าใช้จ่ายด้านโครงสร้างพื้นฐานที่เพิ่มขึ้น"

@Test func fallbackTitleCapsScriptsWithoutWordSpaces() {
    for summary in [japaneseSummary, chineseSummary, thaiSummary] {
        let title = Summarizer.fallbackTitle(from: summary)
        #expect(!title.isEmpty)
        #expect(title.count <= Summarizer.titleCharacterLimit)
        #expect(summary.hasPrefix(title))
    }
}

@Test func fallbackTitleSplitsOnCJKSentenceTerminator() {
    #expect(!Summarizer.fallbackTitle(from: japaneseSummary).contains("来週"))
    #expect(!Summarizer.fallbackTitle(from: chineseSummary).contains("下周"))
}

@Test func cleanTitleFallsBackOnRunOnWithoutWordSpaces() {
    let title = Summarizer.cleanTitle(japaneseSummary, fallbackSource: japaneseSummary)
    #expect(title.count <= Summarizer.titleCharacterLimit)
    #expect(title != japaneseSummary)
}

@Test func cleanTitleRejectsAnOverlongTitleWithFewWords() {
    let raw = "Infrastrukturkostenanalyse Quartalsplanungsbesprechung Datenbankabfrageoptimierung"
    #expect(raw.count > Summarizer.titleCharacterLimit)
    #expect(Summarizer.cleanTitle(raw, fallbackSource: englishSummary) == "The group agreed to ship the mobile")
}

@Test func fallbackTitleCutsAtAWordBoundaryWhenTheCapBites() {
    let summary = "Представители подразделения проанализировали инфраструктурные расходы организации "
        + "за прошедший квартал. Второе предложение."
    let title = Summarizer.fallbackTitle(from: summary)
    #expect(title.count <= Summarizer.titleCharacterLimit)
    #expect(title == "Представители подразделения проанализировали")
}
