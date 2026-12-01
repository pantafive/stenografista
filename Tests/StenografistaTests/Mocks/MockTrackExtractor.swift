import Foundation
@testable import Stenografista

final class MockTrackExtractor: TrackExtracting, @unchecked Sendable {
    var extractCallCount = 0
    var extractedIndices: [Int] = []
    var shouldThrow = false

    var stubbedTracks: [Int: [Float]] = [:]

    var stubbedTrackCount: Int?

    // swiftlint:disable:next async_without_await unneeded_throws_rethrows - mock conforming to TrackExtracting protocol
    func audioTrackCount(from _: String) async throws -> Int {
        return stubbedTrackCount ?? stubbedTracks.count
    }

    // swiftlint:disable:next async_without_await - mock conforming to TrackExtractor protocol
    func extractTrack(at trackIndex: Int, from _: String, targetSampleRate _: Float64) async throws -> [Float] {
        extractCallCount += 1
        extractedIndices.append(trackIndex)
        if shouldThrow { throw MockTranscriptionError.extractFailed }
        return stubbedTracks[trackIndex] ?? []
    }
}
