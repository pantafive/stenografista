import Foundation
@testable import Stenografista
import Testing

private func words(_ text: String, at start: Double) -> [TranscriptionWord] {
    text.split(separator: " ").enumerated().map { index, word in
        let begin = start + Double(index) * 0.3
        return TranscriptionWord(text: String(word), startTime: begin, endTime: begin + 0.28)
    }
}

private func run(
    mic: [TranscriptionWord], system: [TranscriptionWord], label: String = "S1"
) -> MicEchoFilter.Result {
    MicEchoFilter.filter(
        micWords: mic, systemWords: system, systemLabels: [String](repeating: label, count: system.count)
    )
}

private let remote = "The attention mechanism lets every token look at every other token."

// MARK: - Issue acceptance

@Test func micEchoOfARemoteSentenceIsDropped() {
    let result = run(mic: words(remote, at: 10.12), system: words(remote, at: 10))
    #expect(result.micWords.isEmpty)
    #expect(result.droppedSegments == 1)
    #expect(result.droppedWords == 11)
}

@Test func aNearMissEchoAboveTheThresholdIsStillDropped() {
    let heard = "The attention mechanism let every token look at each other token."
    #expect(run(mic: words(heard, at: 10.1), system: words(remote, at: 10)).micWords.isEmpty)
}

@Test func aPartialEchoBelowTheThresholdIsKept() {
    let mic = words("So the attention part is what I wanted to ask about.", at: 10.1)
    #expect(run(mic: mic, system: words(remote, at: 10)).micWords == mic)
}

@Test func hostTalkingOverTheRemoteSideIsKept() {
    let mic = words("Wait, can you go back to the previous slide please?", at: 10.5)
    #expect(run(mic: mic, system: words(remote, at: 10)).micWords == mic)
}

// MARK: - Host speech the filter must not take

@Test func hostVoiceReturnedByTheFarEndKeepsTheMicCopy() {
    let host = "I think we should ship the second version on Monday."
    let mic = words(host, at: 20)
    #expect(run(mic: mic, system: words(host, at: 20.25)).micWords == mic)
}

@Test func groupDebateHostRepeatingAnEarlierRemotePhraseIsKept() {
    let longTurn = words("Attention is all you need, and then we spent an hour on positional "
        + "encodings and why sinusoids extrapolate to longer sequences than training", at: 0)
    let mic = words("Attention is all you need.", at: 9)
    #expect(run(mic: mic, system: longTurn).micWords == mic)
}

@Test func monologueThenDialogKeepsTheMonologueAndDropsTheEcho() {
    let monologue = words("Let me explain the architecture first. It has an encoder and a decoder.", at: 0)
    let echo = words(remote, at: 30.1)
    let result = run(mic: monologue + echo, system: words(remote, at: 30))
    #expect(result.micWords == monologue)
    #expect(result.droppedSegments == 1)
}

@Test func cyrillicEchoIsDroppedAndCyrillicHostSpeechIsKept() {
    let sentence = "Механизм внимания позволяет каждому токену смотреть на все остальные."
    let host = words("Подожди, а как это работает на длинных последовательностях?", at: 13)
    let result = run(mic: words(sentence, at: 10.1) + host, system: words(sentence, at: 10))
    #expect(result.micWords == host)
}

@Test func shortSegmentsNeedAnExactMatch() {
    let system = words("Okay then.", at: 5)
    let backchannel = words("Okay yes.", at: 5.1)
    #expect(run(mic: backchannel, system: system).micWords == backchannel)
    #expect(run(mic: words("Okay then.", at: 5.1), system: system).micWords.isEmpty)
}

@Test func withoutDiarizedSystemWordsNothingIsDropped() {
    let mic = words(remote, at: 10.1)
    #expect(run(mic: mic, system: []).micWords == mic)
    #expect(run(mic: mic, system: words(remote, at: 10), label: "Unknown").micWords == mic)
}

@Test func aPunctuationOnlySegmentIsKept() {
    let mic = [TranscriptionWord(text: "...", startTime: 10.1, endTime: 10.3)]
    #expect(run(mic: mic, system: words(remote, at: 10)).micWords == mic)
}

@Test func micSegmentsSplitAtSentenceEndsAndPauses() {
    let mic = words("One two. Three", at: 0) + words("four five", at: 3)
    #expect(MicEchoFilter.segments(mic) == [0..<2, 2..<3, 3..<5])
}

// MARK: - Pipeline and metadata

@Test(.timeLimit(.minutes(1))) func separatePipelineDropsMicEchoAndReportsTheCount() async throws {
    let recognizer = MockSpeechRecognizer()
    let extractor = MockTrackExtractor()
    let diarizer = MockSpeakerDiarizer()
    extractor.stubbedTracks = [
        1: [Float](repeating: 0.1, count: 16000 * 5),
        2: [Float](repeating: 0.1, count: 16000 * 5)
    ]
    let sentence = "the model reads the whole sentence at once"
    recognizer.callResults = [words(sentence, at: 1.12), words(sentence, at: 1)]
    diarizer.stubbedSegments = [DiarizationSegment(speakerId: "SPEAKER_00", startTime: 0, endTime: 5)]

    let pipeline = SeparateTracksPipeline(speechRecognizer: recognizer, speakerDiarizer: diarizer)
    let result = try await pipeline.run(m4aPath: "/tmp/test.m4a", trackExtractor: extractor, sttSampleRate: 16000)

    #expect(result.labeledWords.allSatisfy { $0.speaker != "You" })
    #expect(result.labeledWords.count == 8)
    #expect(result.micEchoSegmentsDropped == 1)
}

@Test func micEchoCountSurvivesAMetaRoundTripAndLaterSaves() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mic-echo-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let path = dir.appendingPathComponent("x_meta.yaml").path

    RecordingMetadataStore.setMicEchoSegmentsDropped(3, at: path)
    #expect(!FileManager.default.fileExists(atPath: path))

    try RecordingMetadataStore.save(RecordingMetadata(), to: path)
    RecordingMetadataStore.setMicEchoSegmentsDropped(3, at: path)
    RecordingMetadataStore.saveUserTitle("Call", to: path)
    #expect(RecordingMetadataStore.load(from: path)?.micEchoSegmentsDropped == 3)

    RecordingMetadataStore.setMicEchoSegmentsDropped(nil, at: path)
    #expect(RecordingMetadataStore.load(from: path)?.micEchoSegmentsDropped == nil)
}
