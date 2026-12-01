import Foundation

final class MediaImportJobs: @unchecked Sendable {
    enum Status: Equatable, Sendable {
        case importing
        case imported(recordingID: String)
        case failed(message: String)
    }

    enum StartError: LocalizedError {
        case queueFull

        var errorDescription: String? {
            "Too many media imports are pending. Wait for an import to finish, then try again."
        }
    }

    private struct Job {
        let source: URL
        var status = Status.importing
        var completedAt: ContinuousClock.Instant?
    }

    private let lock = NSLock()
    private let clock = ContinuousClock()
    private let maxPending: Int
    private let maxCompleted: Int
    private let retention: Duration
    private var jobs: [UUID: Job] = [:]

    init(maxPending: Int = 8, maxCompleted: Int = 128, retention: Duration = .seconds(1800)) {
        self.maxPending = maxPending
        self.maxCompleted = maxCompleted
        self.retention = retention
    }

    func start(at url: URL, importFile: @escaping @Sendable (URL) async throws -> String) throws -> UUID {
        let source = url.standardizedFileURL
        let (id, created) = try lock.withLock {
            pruneCompleted()
            if let existing = jobs.first(where: { $0.value.source == source && $0.value.completedAt == nil }) {
                return (existing.key, false)
            }
            guard jobs.values.filter({ $0.completedAt == nil }).count < maxPending else { throw StartError.queueFull }
            let id = UUID()
            jobs[id] = Job(source: source)
            return (id, true)
        }
        if created {
            Task.detached(priority: .utility) {
                let status: Status
                do {
                    status = .imported(recordingID: try await importFile(source))
                } catch {
                    status = .failed(message: error.localizedDescription)
                }
                self.complete(id, status: status)
            }
        }
        return id
    }

    func status(of id: UUID) -> Status? {
        lock.withLock {
            pruneCompleted()
            return jobs[id]?.status
        }
    }

    private func complete(_ id: UUID, status: Status) {
        lock.withLock {
            jobs[id]?.status = status
            jobs[id]?.completedAt = clock.now
            pruneCompleted()
        }
    }

    private func pruneCompleted() {
        let cutoff = clock.now - retention
        let completed = jobs.compactMap { id, job in job.completedAt.map { (id, $0) } }
            .sorted { $0.1 > $1.1 }
        for (index, (id, completedAt)) in completed.enumerated() where index >= maxCompleted || completedAt < cutoff {
            jobs.removeValue(forKey: id)
        }
    }
}
