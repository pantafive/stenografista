import Foundation
@testable import Stenografista
import Testing

struct MediaImportJobsTests {
    @Test(.timeLimit(.minutes(1))) func concurrentRequestsReuseOneJobBeforeImportCompletes() async throws {
        let jobs = MediaImportJobs(maxPending: 1)
        let (release, gate) = AsyncStream<Void>.makeStream()
        defer { gate.finish() }
        let source = URL(fileURLWithPath: "/audio/podcast.mp3")
        let importFile: @Sendable (URL) async -> String = { _ in
            var iterator = release.makeAsyncIterator()
            _ = await iterator.next()
            return "recording"
        }

        let ids = try await withThrowingTaskGroup(of: UUID.self) { group in
            for _ in 0..<8 {
                group.addTask { try jobs.start(at: source, importFile: importFile) }
            }
            return try await group.reduce(into: Set<UUID>()) { $0.insert($1) }
        }
        let id = try #require(ids.first)
        #expect(ids == [id])
        #expect(jobs.status(of: id) == .importing)
        #expect(throws: MediaImportJobs.StartError.queueFull) {
            try jobs.start(at: URL(fileURLWithPath: "/audio/other.mp3"), importFile: importFile)
        }

        gate.finish()
        #expect(try await settledStatus(of: id, in: jobs) == .imported(recordingID: "recording"))
        let replacement = try jobs.start(at: source) { _ in "replacement" }
        #expect(replacement != id)
        #expect(try await settledStatus(of: replacement, in: jobs) == .imported(recordingID: "replacement"))
    }

    @Test(.timeLimit(.minutes(1))) func failedImportsCanRetryAndOldResultsAreEvicted() async throws {
        let jobs = MediaImportJobs(maxCompleted: 1)
        let source = URL(fileURLWithPath: "/audio/podcast.mp3")
        let failed = try jobs.start(at: source) { _ in throw MediaImportJobs.StartError.queueFull }
        #expect(try await settledStatus(of: failed, in: jobs) ==
            .failed(message: MediaImportJobs.StartError.queueFull.localizedDescription))

        let retry = try jobs.start(at: source) { _ in "recording" }
        #expect(retry != failed)
        #expect(try await settledStatus(of: retry, in: jobs) == .imported(recordingID: "recording"))
        #expect(jobs.status(of: failed) == nil)
    }

    private func settledStatus(of id: UUID, in jobs: MediaImportJobs) async throws -> MediaImportJobs.Status? {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        while jobs.status(of: id) == .importing, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        return jobs.status(of: id)
    }
}
