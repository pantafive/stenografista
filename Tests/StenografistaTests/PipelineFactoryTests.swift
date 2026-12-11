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
