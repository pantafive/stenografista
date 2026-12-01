@testable import Stenografista
import Testing

@Test func scrubsRussianNamesIncludingDeclensions() {
    let text = "Кирилл сообщил, что Лена начнёт тестирование. Обсудили со Светой и с Мариной."
    let out = NameScrubber.scrub(text, language: "ru")
    #expect(!out.contains("Кирилл"))
    #expect(!out.contains("Лена"))
    #expect(!out.contains("Светой"))
    #expect(!out.contains("Мариной"))
    #expect(out.contains("один из участников"))
}

@Test func scrubsRussianDiminutivesInDeclinedForms() {
    let text = "Задачу отдали Мише на доработку. Договорились спросить у Саши. "
        + "Отправил Диме вчера. Лёша согласился."
    let out = NameScrubber.scrub(text, language: "ru")
    #expect(!out.contains("Мише"))
    #expect(!out.contains("Саши"))
    #expect(!out.contains("Диме"))
    #expect(!out.contains("Лёша"))
    #expect(out.contains("один из участников"))
}

@Test func preservesProductsAndNonNameCapitalizedTokens() {
    let text = "Команда обсудила Slack, Amazon, S3 и Figma. Маркетинг идёт по плану."
    let out = NameScrubber.scrub(text, language: "ru")
    #expect(out.contains("Slack"))
    #expect(out.contains("Amazon"))
    #expect(out.contains("Figma"))
    #expect(out.contains("Маркетинг"))
}

@Test func preservesE023ProductSet() {
    let text = "Команда перенесла Slack, Amazon, S3, Firebase и GitHub. Маркетинг не трогали."
    #expect(NameScrubber.scrub(text, language: "ru") == text)
}

@Test func preservesEnglishWordsThatStartWithAName() {
    let text = "Time is short. Times have changed. The Timer fired."
    #expect(NameScrubber.scrub(text, language: "en") == text)
}

@Test func preservesRussianWordsThatStartWithAName() {
    let text = "Маркет открыт. Маркетинг запущен. Левша написал. "
        + "Обсудили Swift, Apple, Meta, Metal, Page, Мир, Сила и Сокол."
    #expect(NameScrubber.scrub(text, language: "ru") == text)
}

@Test func allowlistKeepsProductNamedLikeAPerson() {
    let text = "Артём настроил Siri для напоминаний."
    let out = NameScrubber.scrub(text, language: "ru")
    #expect(out.contains("Siri"))
    #expect(!out.contains("Артём"))
}

@Test func scrubsEnglishNamesWithEnglishReplacement() {
    let text = "Kirill said that Lena will start testing on Amazon."
    let out = NameScrubber.scrub(text, language: "en")
    #expect(!out.contains("Kirill"))
    #expect(!out.contains("Lena"))
    #expect(out.contains("Amazon"))
    #expect(out.contains("someone"))
}

@Test func scrubsLatinPossessiveButNotDerivedWords() {
    let text = "Tim's report is ready. The Timer fired again."
    let out = NameScrubber.scrub(text, language: "en")
    #expect(!out.contains("Tim's"))
    #expect(out.contains("someone's"))
    #expect(out.contains("Timer"))
}

@Test func replacementPhraseFollowsConversationLanguage() {
    let cases: [(language: String, phrase: String)] = [
        ("de", "einer der Teilnehmenden"),
        ("fr", "l'un des participants"),
        ("ja", "参加者の一人"),
        ("uk", "один з учасників"),
        ("ru", "один из участников"),
        ("en", "someone"),
        ("zh-Hans", "其中一位参与者"),
        ("xx", "someone")
    ]
    for (language, phrase) in cases {
        let out = NameScrubber.scrub("Kirill sent the plan.", language: language)
        #expect(out.contains(phrase), "language \(language) -> \(out)")
        #expect(!out.contains("Kirill"), "language \(language) -> \(out)")
    }
}

@Test func emptyTextIsUnchanged() {
    #expect(NameScrubber.scrub("", language: "ru").isEmpty)
}

@Test func preservesRussianWordsGeneratedFromDiminutives() {
    let cases = [
        "Жена рассказала о поездке.",
        "Кола закончилась ещё вчера.",
        "Марка выпускает новую линейку.",
        "Кости болят к перемене погоды.",
        "Настой готовят из трав.",
        "Света в комнате не хватает.",
        "Роман вышел в прошлом году.",
        "Вики страница уже обновлена."
    ]
    for text in cases {
        #expect(NameScrubber.scrub(text, language: "ru") == text, "over-scrubbed: \(text)")
    }
}

@Test func preservesEnglishPluralsThatAreOrdinaryWords() {
    let text = "Romans built roads across the empire. Roman numerals are on the chart."
    #expect(NameScrubber.scrub(text, language: "en") == text)
}

@Test func homographExclusionKeepsDiminutiveRecall() {
    let text = "Отдали задачу Мише. Спросили у Коли. Отправили Насте. Обсудили с Марком."
    let out = NameScrubber.scrub(text, language: "ru")
    #expect(!out.contains("Мише"))
    #expect(!out.contains("Коли"))
    #expect(!out.contains("Насте"))
    #expect(!out.contains("Марком"))
}

@Test func everyHomographExclusionMatchesAGeneratedForm() {
    let stale = NameScrubber.homographForms.subtracting(NameScrubber.generatedForms)
    #expect(stale.isEmpty, "not produced by the generator: \(stale.sorted())")
}
