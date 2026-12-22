import AVFoundation
import CryptoKit
import Foundation

public final class MediaImportCoordinator: @unchecked Sendable {
    public enum Outcome: Sendable {
        case imported(mergedPath: String, filename: String)
        case duplicate(filename: String, existingMergedPath: String)
        case failed(filename: String, reason: String)
    }

    private let queue = DispatchQueue(label: "com.pantafive.stenografista.import", qos: .utility)

    public init() { /* no-op */ }

    public func importFiles(_ urls: [URL], into directory: String, autoSummary: Bool = true,
                            completion: @escaping (Outcome) -> Void) {
        queue.async {
            for url in urls {
                completion(Self.importOne(url, into: directory, autoSummary: autoSummary))
            }
        }
    }

    func cleanUpBeforeImports(in directory: String) {
        queue.async { Self.removeStaleStaging(in: directory) }
    }

    static func importOne(_ source: URL, into directory: String, now: Date = Date(), autoSummary: Bool = true) -> Outcome {
        let filename = source.lastPathComponent
        guard source.isFileURL,
              (try? source.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            return .failed(filename: filename, reason: "Choose a local audio or video file.")
        }
        let staging = URL(fileURLWithPath: directory).appendingPathComponent(".import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        do {
            let probe = try runBlocking { try await MediaNormalizer.probe(source, now: now) }
            let sha = try sha256(of: source)
            if let existing = ImportRules.duplicate(sha256: sha, bytes: probe.sourceBytes, in: directory) {
                try RecordingMetadataStore.saveSourceDate(probe.creationDate, source: probe.dateSource, at: PathUtils.metaPath(for: existing))
                try RecordingMetadataStore.refreshImportSource(title: probe.title, sourcePath: source.standardizedFileURL.path,
                                                           at: PathUtils.metaPath(for: existing))
                return .duplicate(filename: filename, existingMergedPath: existing)
            }
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)

            let prefix = ImportRules.timestampPrefix(
                creationDate: probe.creationDate, now: now,
                isTaken: { ImportRules.prefixTaken($0, in: directory) }
            )
            let mergedName = "\(prefix)_merged.m4a"
            let stagedAudio = staging.appendingPathComponent(mergedName)
            try runBlocking { try await MediaNormalizer.normalize(source, to: stagedAudio, date: probe.creationDate) }

            var meta = RecordingMetadata(sourceApp: nil, createdAt: probe.creationDate)
            meta.dateSource = probe.dateSource
            meta.source = "import"
            meta.autoSummary = autoSummary
            meta.importInfo = .init(originalFilename: filename, sourceBytes: probe.sourceBytes, sha256: sha, importedAt: now)
            meta.applyImportSource(title: probe.title, path: source.standardizedFileURL.path)
            let mergedPath = URL(fileURLWithPath: directory).appendingPathComponent(mergedName).path
            let metaName = URL(fileURLWithPath: PathUtils.metaPath(for: mergedPath)).lastPathComponent
            try RecordingMetadataStore.save(meta, to: staging.appendingPathComponent(metaName).path)

            let fm = FileManager.default
            try fm.moveItem(at: staging.appendingPathComponent(metaName), to: URL(fileURLWithPath: PathUtils.metaPath(for: mergedPath)))
            try fm.moveItem(at: stagedAudio, to: URL(fileURLWithPath: mergedPath))
            Log.info("Imported \(mergedName) (\(String(format: "%.1f", probe.duration)) s)", tag: "Import")
            return .imported(mergedPath: mergedPath, filename: filename)
        } catch {
            let reason = error as NSError
            Log.info("Import failed: \(reason.domain) \(reason.code)", tag: "Import")
            return .failed(filename: filename, reason: error.localizedDescription)
        }
    }

    public static func removeStaleStaging(in directory: String) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory) else { return }
        for name in ImportRules.stagingFolders(in: names) {
            try? fm.removeItem(atPath: URL(fileURLWithPath: directory).appendingPathComponent(name).path)
            Log.info("Removed stale import staging \(name)", tag: "Import")
        }
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var reachedEnd = false
        while !reachedEnd {
            // Without a pool of its own, every chunk stays in memory until the import ends
            try autoreleasepool {
                let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
                hasher.update(data: chunk)
                reachedEnd = chunk.isEmpty
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Rules (pure)

enum ImportRules {
    static func stagingFolders(in names: [String]) -> [String] {
        names.filter { $0.hasPrefix(".import-") }
    }

    static func timestampPrefix(creationDate: Date?, now: Date, isTaken: (String) -> Bool) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let earliest = Date(timeIntervalSince1970: 946_684_800)
        var date = creationDate.flatMap { $0 >= earliest && $0 <= now.addingTimeInterval(60) ? $0 : nil } ?? now
        for _ in 0..<3600 where isTaken(formatter.string(from: date)) {
            date = date.addingTimeInterval(1)
        }
        return formatter.string(from: date)
    }

    static func prefixTaken(_ prefix: String, in directory: String) -> Bool {
        let base = URL(fileURLWithPath: directory).appendingPathComponent(prefix).path
        return ["_merged.m4a", "_meta.yaml", "_transcript.srt", "_mic.wav"].contains {
            FileManager.default.fileExists(atPath: base + $0)
        }
    }

    static func duplicate(sha256: String, bytes: Int64, in directory: String) -> String? {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory) else { return nil }
        let entries: [(mergedPath: String, info: RecordingMetadata.ImportInfo?, exists: Bool)] = names
            .filter { $0.hasSuffix("_meta.yaml") }
            .map { name in
                let metaPath = URL(fileURLWithPath: directory).appendingPathComponent(name).path
                let prefix = String(name.dropLast("_meta.yaml".count))
                let mergedPath = URL(fileURLWithPath: directory).appendingPathComponent("\(prefix)_merged.m4a").path
                let transcript = PathUtils.transcriptPath(for: mergedPath)
                return (mergedPath, RecordingMetadataStore.load(from: metaPath)?.importInfo,
                        fm.fileExists(atPath: mergedPath) || fm.fileExists(atPath: transcript))
            }
        return duplicate(sha256: sha256, bytes: bytes, among: entries)
    }

    static func duplicate(
        sha256: String, bytes: Int64,
        among entries: [(mergedPath: String, info: RecordingMetadata.ImportInfo?, exists: Bool)]
    ) -> String? {
        entries.first { $0.exists && $0.info?.sha256 == sha256 && $0.info?.sourceBytes == bytes }?.mergedPath
    }

    static func aacSampleRate(forSource rate: Double) -> Double {
        let supported: [Double] = [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000]
        return supported.last { $0 <= rate } ?? 8000
    }
}

// MARK: - Normaliser

enum MediaNormalizer {
    struct Probe {
        let duration: Double
        let sourceRate: Double
        let title: String?
        let sourceBytes: Int64
        let creationDate: Date
        let dateSource: RecordingMetadata.DateSource
    }

    enum NormalizeError: LocalizedError {
        case noAudioTrack
        case invalidDuration
        case cannotRead(String)
        case cannotWrite(String)

        var errorDescription: String? {
            switch self {
            case .noAudioTrack: return "The file has no audio track"
            case .invalidDuration: return "The file has no playable duration"
            case .cannotRead(let why): return "Cannot read the audio: \(why)"
            case .cannotWrite(let why): return "Cannot write the recording: \(why)"
            }
        }
    }

    static func probe(_ url: URL, now: Date = Date()) async throws -> Probe {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw NormalizeError.noAudioTrack }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw NormalizeError.invalidDuration }
        let descriptions = try await track.load(.formatDescriptions)
        let rate = descriptions.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mSampleRate } ?? 48000
        let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
        let info = MediaRecordingDate.videoInfo(for: url)
        let uploadDate = info?.uploadDate.flatMap(MediaRecordingDate.parse).flatMap { $0 <= now.addingTimeInterval(60) ? $0 : nil }
        let title = await mediaTitle(asset, fallback: info?.title)
        let embeddedDate = MediaRecordingDate.read(from: asset, now: now, uploadDate: uploadDate)
        guard let date = embeddedDate ?? values?.creationDate else {
            throw NormalizeError.cannotRead("the original file has no creation date")
        }
        return Probe(
            duration: duration, sourceRate: rate, title: title,
            sourceBytes: Int64(values?.fileSize ?? 0),
            creationDate: date, dateSource: embeddedDate == nil ? .file : .media
        )
    }

    private static func mediaTitle(_ asset: AVAsset, fallback: String?) async -> String? {
        let metadata = (try? await asset.load(.commonMetadata)) ?? []
        for item in metadata where item.commonKey == .commonKeyTitle {
            if let value = try? await item.load(.stringValue), let title = cleanTitle(value) { return title }
        }
        return fallback.flatMap(cleanTitle)
    }

    private static func cleanTitle(_ raw: String) -> String? {
        let title = raw.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }

    static func normalize(_ source: URL, to destination: URL, date: Date) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw NormalizeError.noAudioTrack }
        let descriptions = try await track.load(.formatDescriptions)
        let sourceRate = descriptions.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mSampleRate } ?? 48000
        let rate = ImportRules.aacSampleRate(forSource: sourceRate)

        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) } catch { throw NormalizeError.cannotRead(error.localizedDescription) }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { throw NormalizeError.cannotRead("unsupported audio format") }
        reader.add(output)

        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: destination, fileType: .m4a) } catch {
            throw NormalizeError.cannotWrite(error.localizedDescription)
        }
        writer.metadata = [MediaRecordingDate.tag(date)]
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: 1
        ])
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw NormalizeError.cannotWrite("AAC input rejected") }
        writer.add(input)

        guard reader.startReading() else { throw NormalizeError.cannotRead(reader.error?.localizedDescription ?? "reader did not start") }
        guard writer.startWriting() else { throw NormalizeError.cannotWrite(writer.error?.localizedDescription ?? "writer did not start") }
        writer.startSession(atSourceTime: .zero)

        while true {
            guard input.isReadyForMoreMediaData else {
                guard writer.status == .writing else {
                    reader.cancelReading()
                    throw NormalizeError.cannotWrite(writer.error?.localizedDescription ?? "writer stopped")
                }
                try await Task.sleep(nanoseconds: 5_000_000)
                continue
            }
            guard let buffer = output.copyNextSampleBuffer() else { break }
            guard input.append(buffer) else {
                reader.cancelReading()
                throw NormalizeError.cannotWrite(writer.error?.localizedDescription ?? "append failed")
            }
        }
        if reader.status == .failed { throw NormalizeError.cannotRead(reader.error?.localizedDescription ?? "read failed") }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw NormalizeError.cannotWrite(writer.error?.localizedDescription ?? "writer status \(writer.status.rawValue)")
        }
    }
}
