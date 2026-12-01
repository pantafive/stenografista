import Foundation
import NaturalLanguage

enum NameScrubber {
    private static let givenNames: Set<String> = [
        "Александр", "Алексей", "Анатолий", "Андрей", "Антон", "Артём", "Артем", "Богдан", "Борис",
        "Вадим", "Валентин", "Валерий", "Василий", "Виктор", "Виталий", "Владимир", "Вячеслав",
        "Геннадий", "Георгий", "Глеб", "Григорий", "Даниил", "Денис", "Дмитрий", "Евгений", "Егор",
        "Захар", "Иван", "Игнат", "Игорь", "Илья", "Кирилл", "Константин", "Леонид", "Максим",
        "Марк", "Михаил", "Никита", "Николай", "Олег", "Павел", "Пётр", "Петр", "Роман", "Руслан",
        "Савва", "Сергей", "Степан", "Тарас", "Тимур", "Фёдор", "Федор", "Эдгар", "Юрий", "Ярослав",
        "Алла", "Анастасия", "Анна", "Валентина", "Галина", "Дарья", "Диана", "Евгения",
        "Екатерина", "Елена", "Зоя", "Ирина", "Ксения", "Лена", "Людмила", "Марина", "Мария",
        "Наталья", "Ольга", "Полина", "Светлана", "Света", "Татьяна", "Виктория", "Юлия", "Грета",
        "Алёша", "Алеша", "Ваня", "Витя", "Влад", "Вова", "Гоша", "Гриша", "Дима", "Женя", "Костя",
        "Коля", "Лёша", "Леша", "Макс", "Миша", "Паша", "Петя", "Рома", "Саша", "Серёжа", "Сережа",
        "Стас", "Толя", "Юра",
        "Аня", "Алина", "Вика", "Даша", "Зина", "Инна", "Ира", "Катя", "Кристина", "Ксюша", "Лиза",
        "Маша", "Наташа", "Настя", "Нина", "Оля", "Рита", "Соня", "Таня", "Юля",
        "Андрій", "Володимир", "Дмитро", "Іван", "Ігор", "Микола", "Олексій", "Сашко", "Сергій",
        "Катерина", "Марія", "Наталя", "Оксана", "Олена", "Тетяна",
        "Alex", "Alexander", "Andrew", "Anna", "Anton", "Boris", "Chris", "Daniel", "David", "Diana",
        "Dmitry", "Elena", "Emma", "Fred", "Gleb", "Igor", "Ivan", "John", "Kirill", "Lena", "Maria",
        "Mark", "Michael", "Mike", "Nikita", "Oleg", "Olga", "Paul", "Peter", "Roman", "Sergey",
        "Sergei", "Tim", "Timur"
    ]

    private static let allowlist: Set<String> = ["siri", "alexa", "cortana", "сони"]

    private static let cyrillicSuffixes = [
        "а", "я", "у", "ю", "е", "и", "ы", "ой", "ей", "ою", "ею", "ом", "ем", "ий", "ии", "ью"
    ]

    private static let latinSuffixes = ["s"]

    private static let cyrillicStemEndings: Set<Character> = [
        "а", "е", "ё", "и", "о", "у", "ы", "э", "ю", "я", "й", "ь", "і", "ї", "є"
    ]

    static let homographForms: Set<String> = [
        "аллей", "аллею", "вита", "витии", "витий", "витой", "витом", "виты", "витью",
        "владей", "владею", "вовью", "гретом", "жена", "женой", "жену", "жены",
        "кола", "колем", "колею", "колом", "колу", "колы", "костью", "ленью", "лешем", "леший",
        "лизом", "макси", "марки", "маркий", "маркой", "машем", "наста", "настой", "настом",
        "настою", "насту", "насты", "оленей", "оленем", "олений", "оленью", "оленю", "оленя",
        "пашем", "пета", "петой", "петом", "петы", "романы", "ромом", "свети", "светом", "светя",
        "тана", "таном", "тану", "таны", "тола", "толем", "толом", "толу", "толы",
        "юла", "юлой", "юлою", "юлу", "юлы", "юри", "юром",
        "жене", "кости", "марка", "олене", "олени", "света", "свету",
        "роман", "вики", "roman",
        "johns", "marks", "mikes", "peters", "romans"
    ]

    static let generatedForms: Set<String> = {
        var forms = Set<String>()
        for name in givenNames {
            let low = name.lowercased()
            forms.insert(low)
            if isCyrillic(low) {
                var stem = low
                if low.count >= 3, let last = low.last, cyrillicStemEndings.contains(last) {
                    stem.removeLast()
                }
                for suffix in cyrillicSuffixes { forms.insert(stem + suffix) }
            } else {
                for suffix in latinSuffixes { forms.insert(low + suffix) }
            }
        }
        return forms
    }()

    private static let surfaceForms: Set<String> = generatedForms.subtracting(homographForms)

    private static func isCyrillic(_ word: String) -> Bool {
        guard let scalar = word.unicodeScalars.first else { return false }
        return (0x0400...0x04FF).contains(scalar.value)
    }

    private static let wordRegex = try? NSRegularExpression(pattern: "\\p{L}{2,}")

    private static let participantPhrases: [String: String] = [
        "ar": "أحد المشاركين",
        "bg": "един от участниците",
        "cs": "jeden z účastníků",
        "da": "en af deltagerne",
        "de": "einer der Teilnehmenden",
        "el": "ένας από τους συμμετέχοντες",
        "en": "someone",
        "es": "uno de los participantes",
        "fa": "یکی از شرکت\u{200C}کنندگان",
        "fi": "yksi osallistujista",
        "fr": "l'un des participants",
        "he": "אחד המשתתפים",
        "hi": "प्रतिभागियों में से एक",
        "hu": "az egyik résztvevő",
        "id": "salah satu peserta",
        "it": "uno dei partecipanti",
        "ja": "参加者の一人",
        "kk": "қатысушылардың бірі",
        "ko": "참가자 중 한 명",
        "mn": "оролцогчдын нэг",
        "ms": "salah seorang peserta",
        "nb": "en av deltakerne",
        "nl": "een van de deelnemers",
        "no": "en av deltakerne",
        "pl": "jeden z uczestników",
        "pt": "um dos participantes",
        "ro": "unul dintre participanți",
        "ru": "один из участников",
        "sk": "jeden z účastníkov",
        "sv": "en av deltagarna",
        "th": "หนึ่งในผู้เข้าร่วม",
        "tr": "katılımcılardan biri",
        "uk": "один з учасників",
        "vi": "một trong những người tham gia",
        "zh": "其中一位参与者"
    ]

    private static func replacement(for language: String) -> String {
        participantPhrases[String(language.lowercased().prefix(2))] ?? "someone"
    }

    static func scrub(_ text: String, language: String) -> String {
        guard let regex = wordRegex, !text.isEmpty else { return text }
        let ner = personalNameTokens(text)
        let replacement = replacement(for: language)
        // swiftlint:disable:next legacy_objc_type - matches come back as NSRange (UTF-16 offsets); only NSString indexes by those.
        let ns = text as NSString
        var output = ""
        var cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: match.range)
            output += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            output += isName(token, ner: ner) ? replacement : token
            cursor = match.range.location + match.range.length
        }
        output += ns.substring(from: cursor)
        return output
    }

    private static func isName(_ token: String, ner: Set<String>) -> Bool {
        guard let first = token.first, first.isUppercase else { return false }
        let low = token.lowercased()
        if allowlist.contains(low) { return false }
        return surfaceForms.contains(low) || ner.contains(token)
    }

    private static func personalNameTokens(_ text: String) -> Set<String> {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var found = Set<String>()
        let options: NLTagger.Options = [.omitWhitespace, .omitPunctuation, .joinNames]
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: options
        ) { tag, range in
            if tag == .personalName, let head = text[range].split(separator: " ").first {
                found.insert(String(head))
            }
            return true
        }
        return found
    }
}
