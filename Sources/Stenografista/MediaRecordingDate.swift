import AVFoundation
import Foundation

enum MediaRecordingDate {
    static func read(from asset: AVAsset, now: Date, uploadDate: Date? = nil) -> Date? {
        let metadata = asset.metadata
        let identifiers: [AVMetadataIdentifier] = [
            .id3MetadataRecordingTime, .quickTimeMetadataCreationDate, .quickTimeUserDataCreationDate
        ]
        var candidates = identifiers.flatMap { identifier in metadata.filter { $0.identifier == identifier } }
        let release: [AVMetadataIdentifier] = [.id3MetadataOriginalReleaseTime, .id3MetadataReleaseTime, .iTunesMetadataReleaseDate]
        candidates += release.flatMap { identifier in metadata.filter { $0.identifier == identifier } }
        if let date = firstDate(in: candidates, now: now) ?? uploadDate { return date }
        guard let containerDate = asset.creationDate else { return nil }
        return firstDate(in: [containerDate], now: now)
    }

    private static func firstDate(in items: [AVMetadataItem], now: Date) -> Date? {
        for item in items {
            let date: Date?
            if let nativeDate = item.value as? Date {
                date = nativeDate
            } else if let string = item.stringValue {
                date = parse(string)
            } else {
                continue
            }
            if let date, date <= now.addingTimeInterval(60) { return date }
        }
        return nil
    }

    struct VideoInfo: Decodable {
        let uploadDate: String?
        let title: String?
    }

    static func videoInfo(for url: URL) -> VideoInfo? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let info = url.deletingPathExtension().appendingPathExtension("info.json")
        guard let data = try? Data(contentsOf: info) else { return nil }
        return try? decoder.decode(VideoInfo.self, from: data)
    }

    static func tag(_ date: Date) -> AVMetadataItem {
        let tag = AVMutableMetadataItem()
        tag.identifier = .commonIdentifierCreationDate
        tag.value = ISO8601DateFormatter().string(from: date) as (NSCopying & NSObjectProtocol)
        return tag
    }

    static func archivedDate(for url: URL) -> (Date, RecordingMetadata.DateSource)? {
        if let embedded = read(from: AVURLAsset(url: url), now: Date()) {
            return (embedded, .media)
        }
        return fileCreation(url).map { ($0, .file) }
    }

    static func fileCreation(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
    }

    static func captureDate(mic: URL, system: URL) -> Date? {
        [fileCreation(mic), fileCreation(system)].compactMap { $0 }.min()
    }

    static func parse(_ raw: String) -> Date? {
        var string = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if string.range(of: #"^[0-9]{8}$"#, options: .regularExpression) != nil {
            string = "\(string.prefix(4))-\(string.dropFirst(4).prefix(2))-\(string.suffix(2))"
        }
        guard string.range(of: #"^\d{4}-\d{2}-\d{2}($|[T ])"#, options: .regularExpression) != nil else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        let day = String(string.prefix(10))
        guard let parsedDay = formatter.date(from: day), formatter.string(from: parsedDay) == day else { return nil }
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX", "yyyy-MM-dd'T'HH:mm:ssXXXXX",
                       "yyyy-MM-dd'T'HH:mm:ssZ", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: string.replacingOccurrences(of: " ", with: "T")) { return date }
        }
        return nil
    }
}
