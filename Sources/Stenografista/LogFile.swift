import Foundation

struct LogFile {
    private let handle: FileHandle
    private let sizeLimit: UInt64

    init?(path: String, sizeLimit: UInt64 = 10_000_000) {
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let descriptor = open(path, O_RDWR | O_APPEND | O_CREAT, 0o644)
        guard descriptor >= 0 else { return nil }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        self.sizeLimit = sizeLimit
    }

    func append(_ line: Data) {
        try? handle.write(contentsOf: line)
        try? dropOldLines()
    }

    private func dropOldLines() throws {
        let size = try handle.seekToEnd()
        guard size > sizeLimit else { return }
        try handle.seek(toOffset: size - sizeLimit / 2)
        let recent = try handle.readToEnd() ?? Data()
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: recent.drop { $0 != UInt8(ascii: "\n") }.dropFirst())
    }
}
