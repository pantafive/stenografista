import Foundation
@testable import Stenografista
import Testing

private let russianCall = String(repeating: "участники обсудили сроки выпуска и расходы на инфраструктуру ", count: 5)
private let englishCall = String(repeating: "the group agreed to ship the mobile beta to a small set of users first ", count: 5)
private let russianTechCall = """
Вчера перенесли сборку на GitHub Actions. Образы Docker собираются за шесть минут, но в кластере Kubernetes поды иногда \
падают, потому что не хватает памяти. Ещё Redis перезапускался ночью, надо поднять лимиты и посмотреть графики.
"""
private let germanCall = """
Das Marketing Team braucht bis Freitag die neue Landingpage, und das Release der Mobile App ist für Montag geplant. Wir haben \
noch zwei offene Bugs im Checkout, und du sprichst bitte mit dem Support Team über den Rollout, das klären wir im Meeting.
"""
private let polishCall = """
Wczoraj przenieśliśmy build na nowy serwer, ale deployment dalej się wywala, bo brakuje pamięci. Ja zrobię release, a ty \
sprawdź monitoring i alerty. A frontend? Frontend czeka na nowy design system, w piątek mamy demo dla klienta.
"""
private let chineseCall = String(repeating: "今天的会议上我们讨论了新版本的发布时间表和下个季度的预算，然后决定了谁来为客户准备报告。", count: 3)
private let japaneseCall = String(repeating: "参加者はモバイルアプリのリリース時期について話し合い、費用の増加についても検討した。", count: 60)

private func transcript(_ text: String) -> TranscriptionResult {
    TranscriptionResult(
        segments: [TranscriptSegment(speaker: "You", startTime: 0, endTime: 1, text: text, words: [])], speakers: ["You"], duration: 1
    )
}

private final class Prompts: @unchecked Sendable {
    var list: [String] = []
}

private func tempMergedPath(_ label: String) -> String {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("title_\(label)_\(UUID().uuidString)_merged.m4a").path
}

private func removeOutputs(for mergedPath: String) {
    try? FileManager.default.removeItem(atPath: Summarizer.summaryPath(for: mergedPath))
    try? FileManager.default.removeItem(atPath: PathUtils.metaPath(for: mergedPath))
}

// MARK: - Response cleanup

@Test(arguments: [
    ("\"Release plan review\"\n\nThis title captures the main topic.", "Release plan review"),
    ("# Title: Release plan review", "Release plan review"),
    ("«Сроки релиза»", "Сроки релиза"),
    ("Философское движение «Стоицизм»", "Философское движение «Стоицизм»"),
    ("   ", nil),
    ("Niestety, nie mogę potwierdzić, kim jest osoba na nagraniu.", nil),
    ("I can't help with that.", nil),
    ("This recording is a long conversation in which the participants go through the roadmap and the budget.", nil),
    ("Infrastrukturkostenanalyse Quartalsplanungsbesprechung Datenbankabfrageoptimierung", nil),
    (japaneseCall, nil)
] as [(String, String?)])
func answerIsATitleOrNothing(answer: String, title: String?) {
    #expect(Summarizer.cleanTitle(answer) == title)
}

// MARK: - Title from the transcript

@Test(arguments: [
    (russianCall, "Сроки релиза и расходы", "Сроки релиза и расходы"),
    (russianCall, "Каша, кот и кофе", "Каша, кот и кофе"),
    (russianCall, "Response is needed", nil),
    (russianCall, "Najem mieszkania w Warszawie", nil),
    (russianCall, "Docker и Kubernetes", "Docker и Kubernetes"),
    (russianCall, "Настройка CI/CD в GitHub Actions", "Настройка CI/CD в GitHub Actions"),
    (russianTechCall, "Docker, Kubernetes, Redis", "Docker, Kubernetes, Redis"),
    (russianTechCall, "Coffee, Cat, and Video", nil),
    (germanCall, "Marketing-Meeting: Landingpage, Mobile App, Bugs", "Marketing-Meeting: Landingpage, Mobile App, Bugs"),
    (germanCall, "Marketing, Mobile App Release, Bugs", "Marketing, Mobile App Release, Bugs"),
    (germanCall, "Marketing, App Release and Support", nil),
    (germanCall, "Сроки релиза", nil),
    (polishCall, "Release i monitoring frontend", "Release i monitoring frontend"),
    (polishCall, "Apartment rent and pet policy discussion", nil),
    (chineseCall, "Kubernetes迁移", "Kubernetes迁移"),
    (englishCall, "Mobile beta for a few users", "Mobile beta for a few users"),
    (englishCall, "Сроки релиза", nil),
    ("Hello? Hello, can you hear me? Yes. Yes, I can hear you now. One second. Okay. Bye. Bye bye.", "Audio check", nil)
] as [(String, String, String?)])
func titleIsInTheLanguageOfTheCall(call: String, answer: String, title: String?) async throws {
    #expect(try await RecordingTitle.title(of: call) { _, _ in answer } == title)
}

@Test func chosenSummaryLanguageIsTheLanguageOfTheTitle() async throws {
    let title = try await RecordingTitle.title(of: russianCall, language: "no") { _, prompt in
        prompt.contains("in Norwegian") ? "Lansering og kostnader" : "Сроки релиза"
    }
    #expect(title == "Lansering og kostnader")
}

@Test(arguments: [String(repeating: "word ", count: 2000), japaneseCall])
func tooLongPromptIsHalvedOnce(call: String) async throws {
    let prompts = Prompts()
    await #expect(throws: RecordingTitle.PromptTooLong.self) {
        try await RecordingTitle.title(of: call) { _, prompt in
            prompts.list.append(prompt)
            throw RecordingTitle.PromptTooLong()
        }
    }
    #expect(prompts.list.count == 2)
    #expect(prompts.list[0].count < call.count)
    #expect(prompts.list[1].count < prompts.list[0].count * 2 / 3)
}

// MARK: - Title of a recording

@Test(.timeLimit(.minutes(1))) func summaryModelWritesTheTitleBeforeTheSummary() async throws {
    let engine = MockSummaryEngine()
    engine.callResults = ["Сроки релиза и расходы", "Участники обсудили сроки выпуска и расходы."]
    let summarizer = Summarizer(engine: engine)
    let mergedPath = tempMergedPath("before")
    defer { removeOutputs(for: mergedPath) }
    var summaryExisted: [Bool] = []
    summarizer.onTitleWritten = { summaryExisted.append(FileManager.default.fileExists(atPath: Summarizer.summaryPath(for: mergedPath))) }

    _ = try await summarizer.summarize(transcript(russianCall), for: mergedPath)

    #expect(summaryExisted == [false])
    #expect(engine.callHistory.first?.user.contains(russianCall.prefix(60)) == true)
    let metadata = RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))
    #expect(metadata?.title == "Сроки релиза и расходы")
    #expect(metadata?.summaryLanguage == "ru")
}

@Test(.timeLimit(.minutes(1))) func unusableTitleLeavesTheRecordingWithoutOne() async throws {
    let engine = MockSummaryEngine()
    engine.stubbedSummary = "The group agreed to ship the mobile beta to a small set of users before general availability."
    let mergedPath = tempMergedPath("unusable")
    defer { removeOutputs(for: mergedPath) }

    _ = try await Summarizer(engine: engine).summarize(transcript(englishCall), for: mergedPath)

    #expect(FileManager.default.fileExists(atPath: Summarizer.summaryPath(for: mergedPath)))
    #expect(RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))?.title == nil)
}

enum TitleOwner: Sendable { case user, agent }

@Test(arguments: [TitleOwner.user, .agent], [false, true])
func titleGivenBySomebodyIsNeverReplaced(owner: TitleOwner, whileTheModelWrites: Bool) async throws {
    let mergedPath = tempMergedPath("given")
    let metaPath = PathUtils.metaPath(for: mergedPath)
    defer { removeOutputs(for: mergedPath) }
    let give: @Sendable () -> Void = {
        if owner == .user {
            RecordingMetadataStore.saveUserTitle("My title", to: metaPath)
        } else {
            RecordingMetadataStore.savePipelineTitle("My title", to: metaPath)
        }
    }
    if !whileTheModelWrites { give() }

    _ = try await RecordingTitle.write(for: mergedPath, transcript: transcript(englishCall)) { _, _ in
        give()
        return "Mobile beta for users"
    }

    #expect(RecordingMetadataStore.load(from: metaPath)?.title == "My title")
}

@Test(.timeLimit(.minutes(1))) func failedSummaryStoresNoLanguage() async throws {
    let engine = MockSummaryEngine()
    engine.shouldThrow = true
    let mergedPath = tempMergedPath("failed")
    defer { removeOutputs(for: mergedPath) }

    await #expect(throws: (any Error).self) {
        try await Summarizer(engine: engine).summarize(transcript(russianCall), for: mergedPath)
    }

    #expect(RecordingMetadataStore.load(from: PathUtils.metaPath(for: mergedPath))?.summaryLanguage == nil)
}
