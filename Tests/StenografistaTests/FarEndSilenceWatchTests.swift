import Foundation
@testable import Stenografista
import Testing

private let speech: Int16 = 3000
private let comfortNoise: Int16 = 3

private func run(
    _ seconds: Int, mic: (Int) -> Int16, system: (Int) -> Int16
) -> [(Int, FarEndSilenceWatch.Transition)] {
    var watch = FarEndSilenceWatch()
    var events: [(Int, FarEndSilenceWatch.Transition)] = []
    for second in 0..<seconds {
        let t = Double(second)
        if let transition = watch.observe(.microphone, peak: mic(second), elapsed: t) { events.append((second, transition)) }
        if let transition = watch.observe(.system, peak: system(second), elapsed: t) { events.append((second, transition)) }
    }
    return events
}

@Test func hostTalkingOverAZeroSystemTrackWarnsOnceAndResolvesWhenAudioReturns() {
    let events = run(900, mic: { _ in speech }, system: { $0 == 400 ? speech : 0 })
    #expect(events.map(\.1) == [.warn, .resolve])
    #expect(events.first?.0 == 301)
    #expect(events.last?.0 == 400)
}

@Test func callAudioKnownToBeMissingIsNotAnnouncedAgain() {
    var watch = FarEndSilenceWatch()
    for second in 0..<900 {
        #expect(watch.observe(.microphone, peak: speech, elapsed: Double(second), callAudioMissing: true) == nil)
    }
    #expect(watch.observe(.microphone, peak: speech, elapsed: 900) == nil)
}

@Test func monologueToASilentAudienceNeverWarns() {
    #expect(run(1800, mic: { _ in speech }, system: { Int16(1 + $0 % 5) }).isEmpty)
}

@Test func aNormalTwoSidedCallNeverWarns() {
    let events = run(3600, mic: { $0 % 60 < 30 ? speech : comfortNoise }, system: { $0 % 60 >= 30 ? speech : comfortNoise })
    #expect(events.isEmpty)
}

@Test func listenOnlyNeverWarns() {
    #expect(run(1800, mic: { _ in 0 }, system: { _ in 0 }).isEmpty)
    #expect(run(1800, mic: { _ in comfortNoise }, system: { $0 % 10 == 0 ? speech : comfortNoise }).isEmpty)
}

@Test func presenterSilentHostNeverWarns() {
    #expect(run(1800, mic: { _ in comfortNoise }, system: { _ in speech }).isEmpty)
}

@Test func hostWhoStoppedTalkingLongAgoDoesNotCount() {
    #expect(run(900, mic: { $0 < 60 ? speech : comfortNoise }, system: { _ in 0 }).isEmpty)
}

@Test func peakHandlesTheFullInt16Range() {
    var samples: [Int16] = [12, -400, .min, 7]
    let data = Data(bytes: &samples, count: samples.count * 2)
    #expect(FarEndSilenceWatch.peak(ofInt16: data) == .max)
    var quiet: [Int16] = [3, -5]
    #expect(FarEndSilenceWatch.peak(ofInt16: Data(bytes: &quiet, count: 4)) == 5)
}
