import Foundation

public enum PathUtils {
    static let transcriptDebugSuffixes = ["attribution_debug", "reconstruction_debug"]

    public static func timestampPrefix(fromMicFilename filename: String) -> String {
        if let range = filename.range(of: "_mic.wav") {
            return String(filename[filename.startIndex..<range.lowerBound])
        }
        return URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
    }

    public static func mergedPath(fromMicPath micPath: String) -> String {
        let url = URL(fileURLWithPath: micPath)
        let dir = url.deletingLastPathComponent().path
        let prefix = timestampPrefix(fromMicFilename: url.lastPathComponent)
        return URL(fileURLWithPath: dir).appendingPathComponent("\(prefix)_merged.m4a").path
    }

    public static func derivedPath(from mergedPath: String, suffix: String, ext: String) -> String {
        let url = URL(fileURLWithPath: mergedPath)
        let dir = url.deletingLastPathComponent().path
        var stem = url.deletingPathExtension().lastPathComponent
        if stem.hasSuffix("_merged") { stem.removeLast("_merged".count) }
        return URL(fileURLWithPath: dir).appendingPathComponent("\(stem)_\(suffix).\(ext)").path
    }

    public static func transcriptPath(for mergedPath: String) -> String {
        derivedPath(from: mergedPath, suffix: "transcript", ext: "srt")
    }

    public static func summaryPath(for mergedPath: String) -> String {
        derivedPath(from: mergedPath, suffix: "summary", ext: "md")
    }

    public static func summaryDebugPath(for mergedPath: String) -> String {
        derivedPath(from: mergedPath, suffix: "summary_debug", ext: "md")
    }

    public static func metaPath(for mergedPath: String) -> String {
        derivedPath(from: mergedPath, suffix: "meta", ext: "yaml")
    }

    public static func timestampPrefix(fromMergedFilename filename: String) -> String {
        if let range = filename.range(of: "_merged.m4a") {
            return String(filename[filename.startIndex..<range.lowerBound])
        }
        return URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent
    }

    public static func outputPath(directory: String, prefix: String, suffix: String, ext: String) -> String {
        URL(fileURLWithPath: directory).appendingPathComponent("\(prefix)_\(suffix).\(ext)").path
    }
}
