import Foundation

extension App {
    private enum MediaImportError: LocalizedError {
        case transcriptionDisabled
        case duplicate(filename: String, existingMergedPath: String)
        case failed(filename: String, reason: String)

        var errorDescription: String? {
            switch self {
            case .transcriptionDisabled:
                return "Enable transcription in Settings before importing a file for transcription."
            case .duplicate(let filename, let existingMergedPath):
                let name = URL(fileURLWithPath: existingMergedPath).lastPathComponent
                return "\(filename) was already imported (\(name))."
            case .failed(let filename, let reason):
                return "\(filename): \(reason)"
            }
        }
    }

    public func importMediaFile(at url: URL, requiresTranscription: Bool = true) async throws -> String {
        let settings = config
        guard !requiresTranscription || settings.transcriptionEnabled else { throw MediaImportError.transcriptionDisabled }
        return try await withCheckedThrowingContinuation { continuation in
            importMedia([url], into: settings.resolvedOutputDirectory) { result in continuation.resume(with: result) }
        }
    }

    func importMediaForTranscription(at url: URL) async throws -> String {
        do {
            return try await importMediaFile(at: url)
        } catch MediaImportError.duplicate(_, let existingMergedPath) {
            return Self.importedRecordingID(mergedPath: existingMergedPath)
        }
    }

    public func importMedia(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        importMedia(urls, into: config.resolvedOutputDirectory) { [errorReporter] result in
            switch result {
            case .success:
                errorReporter.resolve(.importFailed)
            case .failure(let error):
                errorReporter.report(.importFailed, message: error.localizedDescription, hint: nil)
            }
        }
    }

    private func importMedia(_ urls: [URL], into directory: String, completion: @escaping (Result<String, Error>) -> Void) {
        importer.importFiles(urls, into: directory, autoSummary: config.summaryEnabled) { outcome in
            self.queue.async {
                switch outcome {
                case .imported(let mergedPath, let filename):
                    self.ensurePipeline()
                    self.pipeline?.transcribe(mergedPath: mergedPath)
                    self.pipeline?.triggerScan()
                    self.notifyStateChange()
                    self.log("Imported \(filename)")
                    NotificationCenter.default.post(name: Self.pipelineDidCompleteWorkNotification, object: nil)
                    completion(.success(Self.importedRecordingID(mergedPath: mergedPath)))
                case .duplicate(let filename, let existing):
                    NotificationCenter.default.post(name: Self.pipelineDidCompleteWorkNotification, object: nil)
                    completion(.failure(MediaImportError.duplicate(filename: filename, existingMergedPath: existing)))
                case .failed(let filename, let reason):
                    completion(.failure(MediaImportError.failed(filename: filename, reason: reason)))
                }
            }
        }
    }

    private static func importedRecordingID(mergedPath: String) -> String {
        PathUtils.timestampPrefix(fromMergedFilename: URL(fileURLWithPath: mergedPath).lastPathComponent)
    }
}
