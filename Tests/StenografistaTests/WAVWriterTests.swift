// swiftlint:disable force_unwrapping
import Foundation
@testable import Stenografista
import Testing

// MARK: - WAV Header Tests

@Test func wavHeaderHasCorrectMagicBytes() {
    let header = WAVWriter.buildHeader(dataSize: 0, sampleRate: 48000, channels: 1, bitsPerSample: 16)
    #expect(header.count == 44)

    #expect(header[0] == 0x52)
    #expect(header[1] == 0x49)
    #expect(header[2] == 0x46)
    #expect(header[3] == 0x46)

    #expect(header[8] == 0x57)
    #expect(header[9] == 0x41)
    #expect(header[10] == 0x56)
    #expect(header[11] == 0x45)

    #expect(header[12] == 0x66)
    #expect(header[13] == 0x6D)
    #expect(header[14] == 0x74)
    #expect(header[15] == 0x20)

    #expect(header[36] == 0x64)
    #expect(header[37] == 0x61)
    #expect(header[38] == 0x74)
    #expect(header[39] == 0x61)
}

@Test func wavHeaderHasCorrectFormatFields() {
    let header = WAVWriter.buildHeader(dataSize: 1000, sampleRate: 48000, channels: 1, bitsPerSample: 16)

    header.withUnsafeBytes { buffer in
        let ptr = buffer.baseAddress!

        let fmtSize = ptr.load(fromByteOffset: 16, as: UInt32.self)
        #expect(UInt32(littleEndian: fmtSize) == 16)

        let audioFormat = ptr.load(fromByteOffset: 20, as: UInt16.self)
        #expect(UInt16(littleEndian: audioFormat) == 1)

        let numChannels = ptr.load(fromByteOffset: 22, as: UInt16.self)
        #expect(UInt16(littleEndian: numChannels) == 1)

        let sampleRate = ptr.load(fromByteOffset: 24, as: UInt32.self)
        #expect(UInt32(littleEndian: sampleRate) == 48000)

        let byteRate = ptr.load(fromByteOffset: 28, as: UInt32.self)
        #expect(UInt32(littleEndian: byteRate) == 96000)

        let blockAlign = ptr.load(fromByteOffset: 32, as: UInt16.self)
        #expect(UInt16(littleEndian: blockAlign) == 2)

        let bitsPerSample = ptr.load(fromByteOffset: 34, as: UInt16.self)
        #expect(UInt16(littleEndian: bitsPerSample) == 16)
    }
}

@Test func wavHeaderChunkSizesAreCorrect() {
    let dataSize: Int64 = 1000
    let header = WAVWriter.buildHeader(dataSize: dataSize, sampleRate: 48000, channels: 1, bitsPerSample: 16)

    header.withUnsafeBytes { buffer in
        let ptr = buffer.baseAddress!

        let riffSize = ptr.load(fromByteOffset: 4, as: UInt32.self)
        #expect(UInt32(littleEndian: riffSize) == UInt32(36 + dataSize))

        let dataChunkSize = ptr.load(fromByteOffset: 40, as: UInt32.self)
        #expect(UInt32(littleEndian: dataChunkSize) == UInt32(dataSize))
    }
}

@Test func wavHeaderStereo44100() {
    let header = WAVWriter.buildHeader(dataSize: 0, sampleRate: 44100, channels: 2, bitsPerSample: 16)

    header.withUnsafeBytes { buffer in
        let ptr = buffer.baseAddress!

        let numChannels = ptr.load(fromByteOffset: 22, as: UInt16.self)
        #expect(UInt16(littleEndian: numChannels) == 2)

        let sampleRate = ptr.load(fromByteOffset: 24, as: UInt32.self)
        #expect(UInt32(littleEndian: sampleRate) == 44100)

        let byteRate = ptr.load(fromByteOffset: 28, as: UInt32.self)
        #expect(UInt32(littleEndian: byteRate) == 176400)

        let blockAlign = ptr.load(fromByteOffset: 32, as: UInt16.self)
        #expect(UInt16(littleEndian: blockAlign) == 4)
    }
}

// MARK: - WAVWriter File I/O Tests

@Test func wavWriterCreatesValidFile() throws {
    let writer = WAVWriter()
    let tmpDir = NSTemporaryDirectory()
    let path = URL(fileURLWithPath: tmpDir).appendingPathComponent("test_wav_\(UUID().uuidString).wav").path

    try writer.start(at: path, sampleRate: 48000, channels: 1, bitsPerSample: 16)

    let sampleCount = 100
    var samples = [Int16](repeating: 0, count: sampleCount)
    let pcmData = Data(bytes: &samples, count: sampleCount * MemoryLayout<Int16>.size)
    try writer.write(pcmData)
    try writer.stop()

    let fileData = try Data(contentsOf: URL(fileURLWithPath: path))
    let expectedSize = WAVWriter.headerSize + pcmData.count
    #expect(fileData.count == expectedSize)

    fileData.withUnsafeBytes { buffer in
        let ptr = buffer.baseAddress!
        let dataChunkSize = ptr.load(fromByteOffset: 40, as: UInt32.self)
        #expect(UInt32(littleEndian: dataChunkSize) == UInt32(pcmData.count))
    }

    #expect(writer.bytesWritten == Int64(pcmData.count))

    try? FileManager.default.removeItem(atPath: path)
}

@Test func wavWriterBytesWrittenTracksCorrectly() throws {
    let writer = WAVWriter()
    let tmpDir = NSTemporaryDirectory()
    let path = URL(fileURLWithPath: tmpDir).appendingPathComponent("test_wav_\(UUID().uuidString).wav").path

    try writer.start(at: path, sampleRate: 48000, channels: 1, bitsPerSample: 16)

    #expect(writer.bytesWritten == 0)

    let chunk1 = Data(repeating: 0, count: 100)
    try writer.write(chunk1)
    #expect(writer.bytesWritten == 100)

    let chunk2 = Data(repeating: 0, count: 200)
    try writer.write(chunk2)
    #expect(writer.bytesWritten == 300)

    try writer.stop()

    try? FileManager.default.removeItem(atPath: path)
}

@Test func wavWriterFinalHeaderIsValid() throws {
    let writer = WAVWriter()
    let tmpDir = NSTemporaryDirectory()
    let path = URL(fileURLWithPath: tmpDir).appendingPathComponent("test_wav_\(UUID().uuidString).wav").path

    try writer.start(at: path, sampleRate: 48000, channels: 1, bitsPerSample: 16)

    for _ in 0..<10 {
        let chunk = Data(repeating: 42, count: 1000)
        try writer.write(chunk)
    }

    try writer.stop()

    let fileData = try Data(contentsOf: URL(fileURLWithPath: path))
    let totalDataSize: Int64 = 10000

    fileData.withUnsafeBytes { buffer in
        let ptr = buffer.baseAddress!

        let riffSize = UInt32(littleEndian: ptr.load(fromByteOffset: 4, as: UInt32.self))
        #expect(riffSize == UInt32(36 + totalDataSize))

        let dataSize = UInt32(littleEndian: ptr.load(fromByteOffset: 40, as: UInt32.self))
        #expect(dataSize == UInt32(totalDataSize))
    }

    #expect(fileData.count == WAVWriter.headerSize + Int(totalDataSize))

    try? FileManager.default.removeItem(atPath: path)
}

@Test func wavWriterConformsToAudioWriterProtocol() throws {
    let writer: AudioWriter = WAVWriter()
    try writer.start(sampleRate: 48000, channels: 1, bitsPerSample: 16)
    let data = Data(repeating: 0, count: 100)
    try writer.write(data)
    #expect(writer.bytesWritten == 100)
    try writer.stop()
}
// swiftlint:enable force_unwrapping
