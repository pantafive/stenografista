import AudioCommon
import Foundation
@testable import Stenografista
import Testing
import WhisperKit

@Suite("Spaces between words")
struct WordSpacingTests {
    private let specialToken = 50257

    private func recognizedSegment(_ parts: [String], tokens: [Int]? = nil) -> TranscriptionSegment {
        let words = parts.enumerated().map { index, part in
            WordTiming(word: part, tokens: [index], start: Float(index) * 0.2, end: Float(index) * 0.2 + 0.2, probability: 1)
        }
        return TranscriptionSegment(tokens: [specialToken] + (tokens ?? Array(parts.indices)), words: words)
    }

    private func recognized(_ language: String?, _ segments: [String]...) -> [TranscriptionWord] {
        WhisperKitSpeechRecognizer.words(
            from: [(language: language, segments: segments.map { recognizedSegment($0) })], specialTokenBegin: specialToken
        )
    }

    private func transcript(_ words: [TranscriptionWord], speakers: [String]? = nil) -> [String] {
        let labels = speakers ?? Array(repeating: "You", count: words.count)
        let labeled = zip(words, labels).map { LabeledWord(word: $0, speaker: $1) }
        return TranscriptReconstruction.reconstruct(Transcriber.groupIntoSegments(labeled)).segments.map(\.text)
    }

    private func word(_ text: String, _ start: Double, _ end: Double, attached: Bool = false) -> TranscriptionWord {
        TranscriptionWord(text: text, startTime: start, endTime: end, attachment: attached ? .always : nil)
    }

    private func segment(_ words: [TranscriptionWord]) -> TranscriptSegment {
        Transcriber.groupIntoSegments(words.map { LabeledWord(word: $0, speaker: "You") })[0]
    }

    @Test("Japanese characters are joined without spaces")
    func japanese() {
        let words = recognized("ja", ["もし", "もし、", "明", "日", "の", "3", "時", "の", "会", "議", "は", "予", "定", "通", "り", "ですか?"])
        #expect(transcript(words) == ["もしもし、明日の3時の会議は予定通りですか?"])
    }

    @Test("Thai vowel and tone marks return to their consonants, spaces between phrases stay")
    func thai() {
        let words = recognized("th", ["ส", "ว", "ั", "ส", "ด", "ี", "คร", "ั", "บ", " พ", "ร", "ุ", "่", "ง", "น", "ี้", " ", "บ", "่", "าย"])
        #expect(transcript(words) == ["สวัสดีครับ พรุ่งนี้ บ่าย"])
    }

    @Test("Chinese has no space before a comma")
    func chinese() {
        let words = recognized("zh", ["喂", ",你好", ",明天下午三点的会议还照常开吗?"])
        #expect(transcript(words) == ["喂,你好,明天下午三点的会议还照常开吗?"])
    }

    @Test("Latin words and numbers inside such a text keep their spaces")
    func latinInsideJapanese() {
        let words = recognized("ja", ["Google", " Meet", "で", "話", "し", "ます。", "iPhone", " 16", " Pro", "も", "70", "%", "です"])
        #expect(transcript(words) == ["Google Meetで話します。iPhone 16 Proも70%です"])
    }

    @Test("A phrase that ends with a mark needs no space before the next one, a phrase without a mark does")
    func phrasesOfChinese() {
        #expect(transcript(recognized("zh", ["好的。"], ["我们开始吧!"], ["今天讨论"], ["预算"])) == ["好的。我们开始吧!今天讨论 预算"])
        #expect(transcript(recognized("ja", ["以上。"], ["Thank", " you."], ["Bye."])) == ["以上。Thank you. Bye."])
    }

    @Test("A space the recognizer writes after a mark is dropped, one between two phrases without a mark stays")
    func recognizersOwnSpaces() {
        #expect(transcript(recognized("ja", ["はい。", " 昨", "日", "の", " Google", " Meet", "、", " ", "録", "画"])) == ["はい。昨日の Google Meet、録画"])
        #expect(transcript(recognized("zh", ["大家好", " 我们", "开始吧"])) == ["大家好 我们开始吧"])
    }

    @Test("Two phrases are joined by what stands next to each other after the speakers are told apart")
    func phrasesOfOneSpeaker() {
        let words = recognized("zh", ["增加了", "25", "%"], ["太好了?"], ["还没有。"], ["好的"])
        #expect(transcript(words, speakers: ["S1", "S1", "S1", "You", "S1", "S1"]).contains("增加了25% 还没有。好的"))
    }

    @Test("Phrases of Thai are separated by a space")
    func phrasesOfThai() {
        #expect(transcript(recognized("th", ["ได", "้"], ["ครับ"])) == ["ได้ ครับ"])
    }

    @Test("A segment that begins in the middle of its phrase adds no space")
    func segmentBeginsLate() {
        let words = WhisperKitSpeechRecognizer.words(from: [(language: "ja", segments: [
            recognizedSegment(["増えて", "います。", "それは"], tokens: [0, 1]),
            recognizedSegment(["すごい", "ですね。"], tokens: [2, 0, 1])
        ])], specialTokenBegin: specialToken)
        #expect(transcript(words) == ["増えています。それはすごいですね。"])
    }

    @Test("Without a configured language every window follows the language detected in it")
    func detectedLanguagePerWindow() {
        let words = WhisperKitSpeechRecognizer.words(from: [
            (language: "en", segments: [recognizedSegment([" See", " you", " -", "later."])]),
            (language: "ja", segments: [recognizedSegment(["また", "明", "日。"])])
        ], specialTokenBegin: specialToken)
        #expect(transcript(words) == ["See you - later.また明日。"])
    }

    @Test("Every language written without spaces is joined", arguments: ["zh", "yue", "ja", "th", "lo", "my"])
    func languagesWithoutSpaces(language: String) {
        #expect(transcript(recognized(language, ["a", "b"])) == ["ab"])
    }

    @Test("Languages written with spaces do not change", arguments: ["ko", "en", "ru", "vi", nil] as [String?])
    func spacedLanguages(language: String?) {
        let words = recognized(language, [" 내일", " 회의", "는", " 3", "시"], ["70", " %", "well", "-known"])
        #expect(words.allSatisfy { $0.attachment == nil })
        #expect(transcript(words) == ["내일 회의 는 3 시 70 % well -known"])
    }

    @Test("New times keep the word attached", arguments: [true, false])
    func newTimesKeepSpacing(attached: Bool) {
        let map = [VoiceActivityDetector.SegmentMap(compactStart: 0, compactEnd: 16000, originalStartTime: 5, originalEndTime: 6)]
        let moved = VoiceActivityDetector().remapTimestamps([word("日", 0.2, 0.4, attached: attached)], map: map, sampleRate: 16000)
        #expect(moved == [word("日", 5.2, 5.4, attached: attached)])
    }

    @Test("Alignment keeps the words attached")
    func alignmentKeepsSpacing() {
        let words = [word("明", 0, 0.1), word("日", 0.1, 0.2, attached: true), word("の", 0.2, 0.3, attached: true)]
        let aligned = ["明", "x", "の"].enumerated().map { index, text in
            AlignedWord(text: text, startTime: Float(index), endTime: Float(index) + 0.5)
        }
        for align in [ForcedAligner().matchByText, ForcedAligner().mapAlignedToOriginal] {
            let result = align(words, aligned, 0)
            #expect(result.map(\.attachment) == [nil, .always, .always])
            #expect(result.map(\.startTime) != words.map(\.startTime))
        }
        let split = [("の", 1), ("明", 0), ("日", 0)].map { AlignedWord(text: $0, startTime: $1, endTime: $1) }
        let corrected = ForcedAligner().matchByText(
            original: [word("の", 0, 0.1, attached: true), word("明日", 0.1, 0.2, attached: true)], aligned: split, audioOffset: 0
        )
        #expect(corrected.map(\.attachment) == [.always, .always])
    }

    @Test("A phrase interrupted by the other speaker is put together without a space")
    func interruptedPhrase() {
        let words = [
            word("会", 0, 0.2), word("議", 0.2, 0.4, attached: true), word("はい", 0.5, 0.8),
            word("室", 0.9, 1.1, attached: true), word("です", 1.1, 1.3, attached: true)
        ]
        #expect(transcript(words, speakers: ["You", "You", "S1", "You", "You"]) == ["会議室です", "はい"])
    }

    @Test("A repeated beginning is removed as a whole phrase")
    func repeatedPhrase() {
        let before = segment([word("พรุ่ง", 0, 0.2), word("นี้", 0.2, 0.4, attached: true)])
        let after = segment([
            word("พรุ่ง", 1, 1.2), word("นี้", 1.2, 1.4, attached: true), word("บ่าย", 1.4, 1.6), word("สาม", 1.6, 1.8, attached: true)
        ])
        let merged = TranscriptReconstruction.mergeInterrupted(before, after)
        #expect(merged.text == "พรุ่งนี้ บ่ายสาม")
    }

    @Test("Short and neighbouring segments of one speaker are joined without a space")
    func neighbouringSegments() {
        let segments = [segment([word("明", 0, 0.5)]), segment([word("日", 0.5, 0.6, attached: true)]),
                        segment([word("です", 1, 2, attached: true)])]
        #expect(TranscriptReconstruction.reconstruct(segments).segments.map(\.text) == ["明日です"])
    }

    @Test("Paragraphs read from a file are joined the same way")
    func paragraphsFromFile() {
        func read(_ text: String) -> String? {
            SRTParser.parse(string: "1\n00:00:00,000 --> 00:00:05,000\n[You] \(text)\n").segments.first?.text
        }
        #expect(read("いいですか?\n了解しました。\nZoomで") == "いいですか?了解しました。Zoomで")
        #expect(read("本当？\nZoomで") == "本当？Zoomで")
        #expect(read("ได้ครับ\nคืนนี้") == "ได้ครับ คืนนี้")
        #expect(read("좋아요.\n내일 봐요.") == "좋아요. 내일 봐요.")
        #expect(read("Is it fine?\nGot it… \nYes.") == "Is it fine? Got it… Yes.")
    }

    @Test("A paragraph that begins with a Thai vowel or tone mark is written like every other", arguments: [
        ("ชั้น 2\n\n่วยเอาข้อมูลมา", "ชั้น 2\n่วยเอาข้อมูลมา"), ("ได้ครับ\n\nคืนนี้", "ได้ครับ\nคืนนี้"),
        ("Да.\n\nЁлка", "Да.\nЁлка"), ("Is it fine?\n\nYes.", "Is it fine?\nYes.")
    ])
    func paragraphIsWritten(text: String, lines: String) throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".srt").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let segment = TranscriptSegment(speaker: "S1", startTime: 0, endTime: 5, text: text, words: [])
        try Transcriber.writeSRT(TranscriptionResult(segments: [segment], speakers: ["S1"], duration: 5), to: path)
        let file = try String(contentsOfFile: path, encoding: .utf8)
        #expect(Array(file.utf8) == Array("1\n00:00:00,000 --> 00:00:05,000\n[S1] \(lines)\n\n".utf8))
    }

    @Test("A paragraph that an earlier version cut off before a Thai vowel or tone mark is read")
    func paragraphOfEarlierVersion() {
        let file = "1\n00:00:00,000 --> 00:00:05,000\n[S1] ชั้น 2\n\n่วยเอาข้อมูลมา\n\n2\n00:00:06,000 --> 00:00:07,000\n[You] ครับ\n\n"
        #expect(SRTParser.parse(string: file).segments.map(\.text) == ["ชั้น 2 ่วยเอาข้อมูลมา", "ครับ"])
    }

    @Test("Words saved by an earlier version can still be read")
    func wordsOfEarlierVersion() throws {
        let saved = Data(#"{"text":"明","startTime":1,"endTime":2}"#.utf8)
        #expect(try JSONDecoder().decode(TranscriptionWord.self, from: saved) == word("明", 1, 2))
        let attached = word("日", 2, 3, attached: true)
        #expect(try JSONDecoder().decode(TranscriptionWord.self, from: JSONEncoder().encode(attached)) == attached)
    }
}
