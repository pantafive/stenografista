@testable import Stenografista
import Testing

@Test func makePipeline_whisperWithPreciseWordTiming_hasAligner() {
    let config = Config(sttModel: .whisperSmall, preciseWordTiming: true)
    let pipeline = PostRecordingPipeline.makePipeline(config: config, hostVoiceprint: nil, diarizer: nil)
    #expect(pipeline.forcedAligner != nil)
}

@Test func makePipeline_preciseWordTimingOff_noAligner() {
    let config = Config(sttModel: .whisperSmall, preciseWordTiming: false)
    let pipeline = PostRecordingPipeline.makePipeline(config: config, hostVoiceprint: nil, diarizer: nil)
    #expect(pipeline.forcedAligner == nil)
}

@Test func makePipeline_nonWhisperModel_noAligner() {
    let config = Config(sttModel: .parakeet, preciseWordTiming: true)
    let pipeline = PostRecordingPipeline.makePipeline(config: config, hostVoiceprint: nil, diarizer: nil)
    #expect(pipeline.forcedAligner == nil)
}

@Test func makeSummarizerIfEnabled_summariesOff_buildsNothing() {
    #expect(PostRecordingPipeline.makeSummarizerIfEnabled(config: Config(summaryEnabled: false)) == nil)
}

@Test func makeSummarizerIfEnabled_summariesOn_buildsSummarizer() {
    #expect(PostRecordingPipeline.makeSummarizerIfEnabled(config: Config(summaryEnabled: true)) != nil)
}

@Test func makePipeline_gigaAM_recognizesTheChosenLanguage() throws {
    for (chosen, hint) in [("ru", "ru-en"), ("de", "de")] {
        let pipeline = PostRecordingPipeline.makePipeline(
            config: Config(sttModel: .gigaam, sttLanguage: chosen), hostVoiceprint: nil, diarizer: nil)
        let recognizer = try #require(
            (pipeline as? SeparateTracksPipeline)?.speechRecognizer as? GigaAMMLXSpeechRecognizer)
        #expect(recognizer.languageHint == hint)
    }
}
