import Foundation

final class WAVWriter: AudioWriter {
    private let queue = DispatchQueue(label: "com.pantafive.stenografista.wav-writer")
    private var fileHandle: FileHandle?
    private var filePath: String?
    private var _bytesWritten: Int64 = 0
    private var sampleRate: Int = 48000
    private var channels: Int = 1
    private var bitsPerSample: Int = 16
    private var lastHeaderUpdate: Date = Date()
    private let headerUpdateInterval: TimeInterval = 5.0

    static let headerSize: Int = 44

    var bytesWritten: Int64 {
        queue.sync { _bytesWritten }
    }

    func start(sampleRate: Int, channels: Int, bitsPerSample: Int) throws {
        try queue.sync {
            guard fileHandle == nil else {
                throw WAVWriterError.alreadyStarted
            }

            self.sampleRate = sampleRate
            self.channels = channels
            self.bitsPerSample = bitsPerSample

            let tempDir = NSTemporaryDirectory()
            let timestamp = ISO8601DateFormatter().string(from: Date())
                .replacingOccurrences(of: ":", with: "-")
            let path = URL(fileURLWithPath: tempDir).appendingPathComponent("stenografista_\(timestamp)_\(UUID().uuidString).wav").path

            FileManager.default.createFile(atPath: path, contents: nil)
            guard let handle = FileHandle(forWritingAtPath: path) else {
                throw WAVWriterError.cannotCreateFile(path)
            }

            self.filePath = path
            self.fileHandle = handle
            self._bytesWritten = 0
            self.lastHeaderUpdate = Date()

            let header = Self.buildHeader(
                dataSize: 0,
                sampleRate: sampleRate,
                channels: channels,
                bitsPerSample: bitsPerSample
            )
            try handle.write(contentsOf: header)
        }
    }

    func start(at path: String, sampleRate: Int, channels: Int, bitsPerSample: Int) throws {
        try queue.sync {
            guard fileHandle == nil else {
                throw WAVWriterError.alreadyStarted
            }

            self.sampleRate = sampleRate
            self.channels = channels
            self.bitsPerSample = bitsPerSample

            let dir = URL(fileURLWithPath: path).deletingLastPathComponent().path
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

            FileManager.default.createFile(atPath: path, contents: nil)
            guard let handle = FileHandle(forWritingAtPath: path) else {
                throw WAVWriterError.cannotCreateFile(path)
            }

            self.filePath = path
            self.fileHandle = handle
            self._bytesWritten = 0
            self.lastHeaderUpdate = Date()

            let header = Self.buildHeader(
                dataSize: 0,
                sampleRate: sampleRate,
                channels: channels,
                bitsPerSample: bitsPerSample
            )
            try handle.write(contentsOf: header)
        }
    }

    func write(_ data: Data) throws {
        try queue.sync {
            guard let handle = fileHandle else {
                throw WAVWriterError.notStarted
            }

            try handle.seek(toOffset: UInt64(Self.headerSize) + UInt64(_bytesWritten))
            try handle.write(contentsOf: data)
            _bytesWritten += Int64(data.count)

            let now = Date()
            if now.timeIntervalSince(lastHeaderUpdate) >= headerUpdateInterval {
                try updateHeaderInPlace(handle: handle)
                lastHeaderUpdate = now
            }
        }
    }

    func stop() throws {
        try queue.sync {
            guard let handle = fileHandle else {
                throw WAVWriterError.notStarted
            }

            try updateHeaderInPlace(handle: handle)

            try handle.close()
            fileHandle = nil
        }
    }

    var path: String? {
        queue.sync { filePath }
    }

    // MARK: - WAV Header

    static func buildHeader(dataSize: Int64, sampleRate: Int, channels: Int, bitsPerSample: Int) -> Data {
        var header = Data(count: 44)
        let byteRate = sampleRate * channels * (bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let fileSize = Int64(36) + dataSize

        header.withUnsafeMutableBytes { buffer in
            // header is 44 bytes; baseAddress is non-nil
            // swiftlint:disable:next force_unwrapping
            let ptr = buffer.baseAddress!

            ptr.storeBytes(of: UInt8(0x52), toByteOffset: 0, as: UInt8.self)
            ptr.storeBytes(of: UInt8(0x49), toByteOffset: 1, as: UInt8.self)
            ptr.storeBytes(of: UInt8(0x46), toByteOffset: 2, as: UInt8.self)
            ptr.storeBytes(of: UInt8(0x46), toByteOffset: 3, as: UInt8.self)

            let chunkSize = UInt32(truncatingIfNeeded: fileSize)
            ptr.storeBytes(of: chunkSize.littleEndian, toByteOffset: 4, as: UInt32.self)

            ptr.storeBytes(of: UInt8(0x57), toByteOffset: 8, as: UInt8.self)
            ptr.storeBytes(of: UInt8(0x41), toByteOffset: 9, as: UInt8.self)
            ptr.storeBytes(of: UInt8(0x56), toByteOffset: 10, as: UInt8.self)
            ptr.storeBytes(of: UInt8(0x45), toByteOffset: 11, as: UInt8.self)

            ptr.storeBytes(of: UInt8(0x66), toByteOffset: 12, as: UInt8.self)
            ptr.storeBytes(of: UInt8(0x6D), toByteOffset: 13, as: UInt8.self)
            ptr.storeBytes(of: UInt8(0x74), toByteOffset: 14, as: UInt8.self)
            ptr.storeBytes(of: UInt8(0x20), toByteOffset: 15, as: UInt8.self)

            ptr.storeBytes(of: UInt32(16).littleEndian, toByteOffset: 16, as: UInt32.self)

            ptr.storeBytes(of: UInt16(1).littleEndian, toByteOffset: 20, as: UInt16.self)

            ptr.storeBytes(of: UInt16(channels).littleEndian, toByteOffset: 22, as: UInt16.self)

            ptr.storeBytes(of: UInt32(sampleRate).littleEndian, toByteOffset: 24, as: UInt32.self)

            ptr.storeBytes(of: UInt32(byteRate).littleEndian, toByteOffset: 28, as: UInt32.self)

            ptr.storeBytes(of: UInt16(blockAlign).littleEndian, toByteOffset: 32, as: UInt16.self)

            ptr.storeBytes(of: UInt16(bitsPerSample).littleEndian, toByteOffset: 34, as: UInt16.self)

            ptr.storeBytes(of: UInt8(0x64), toByteOffset: 36, as: UInt8.self)
            ptr.storeBytes(of: UInt8(0x61), toByteOffset: 37, as: UInt8.self)
            ptr.storeBytes(of: UInt8(0x74), toByteOffset: 38, as: UInt8.self)
            ptr.storeBytes(of: UInt8(0x61), toByteOffset: 39, as: UInt8.self)

            let dataChunkSize = UInt32(truncatingIfNeeded: dataSize)
            ptr.storeBytes(of: dataChunkSize.littleEndian, toByteOffset: 40, as: UInt32.self)
        }

        return header
    }

    // MARK: - Private

    private func updateHeaderInPlace(handle: FileHandle) throws {
        let header = Self.buildHeader(
            dataSize: _bytesWritten,
            sampleRate: sampleRate,
            channels: channels,
            bitsPerSample: bitsPerSample
        )
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: header)
    }
}

// MARK: - Errors

enum WAVWriterError: Error, CustomStringConvertible {
    case alreadyStarted
    case notStarted
    case cannotCreateFile(String)

    var description: String {
        switch self {
        case .alreadyStarted:
            return "WAVWriter is already started"
        case .notStarted:
            return "WAVWriter has not been started"
        case .cannotCreateFile(let path):
            return "Cannot create file at \(path)"
        }
    }
}
