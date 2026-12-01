// swiftlint:disable force_unwrapping
import CoreAudio
import Foundation
@testable import Stenografista
import Testing

// MARK: - AudioFormatConverter Tests

@Suite("AudioFormatConverter")
struct AudioFormatConverterTests {
    // MARK: - Float32 → Int16

    @Test func float32ToInt16_basicConversion() {
        let samples: [Float32] = [0.0, 0.5, -0.5, 1.0, -1.0]
        let result = withInterleavedFloat32Buffer(samples, channels: 1) { abl in
            AudioFormatConverter.convertFloat32ToInt16(
                audioBufferList: abl, numSamples: samples.count,
                srcChannels: 1, dstChannels: 1, isInterleaved: true
            )
        }

        let int16s = dataToInt16Array(result)
        #expect(int16s.count == 5)
        #expect(int16s[0] == 0)
        #expect(int16s[1] == Int16(0.5 * Float32(Int16.max)))
        #expect(int16s[2] == Int16(-0.5 * Float32(Int16.max)))
        #expect(int16s[3] == Int16.max)
        #expect(int16s[4] == -Int16.max)
    }

    @Test func float32ToInt16_clipping() {
        let samples: [Float32] = [2.0, -3.0, 1.5]
        let result = withInterleavedFloat32Buffer(samples, channels: 1) { abl in
            AudioFormatConverter.convertFloat32ToInt16(
                audioBufferList: abl, numSamples: samples.count,
                srcChannels: 1, dstChannels: 1, isInterleaved: true
            )
        }

        let int16s = dataToInt16Array(result)
        #expect(int16s.count == 3)
        #expect(int16s[0] == Int16.max)
        #expect(int16s[1] == -Int16.max)
        #expect(int16s[2] == Int16.max)
    }

    @Test func float32ToInt16_stereoDownmixToMono() {
        let samples: [Float32] = [0.4, 0.6, -0.2, 0.2]
        let result = withInterleavedFloat32Buffer(samples, channels: 2) { abl in
            AudioFormatConverter.convertFloat32ToInt16(
                audioBufferList: abl, numSamples: 2,
                srcChannels: 2, dstChannels: 1, isInterleaved: true
            )
        }

        let int16s = dataToInt16Array(result)
        #expect(int16s.count == 2)
        #expect(int16s[0] == Int16(0.5 * Float32(Int16.max)))
        #expect(int16s[1] == 0)
    }

    @Test func float32ToInt16_emptyBuffer() {
        let samples: [Float32] = []
        let result = withInterleavedFloat32Buffer(samples, channels: 1) { abl in
            AudioFormatConverter.convertFloat32ToInt16(
                audioBufferList: abl, numSamples: 0,
                srcChannels: 1, dstChannels: 1, isInterleaved: true
            )
        }
        #expect(result.isEmpty)
    }

    // MARK: - Int24 → Int16

    @Test func int24ToInt16_packed3Byte() {
        var bytes: [UInt8] = [
            0x00, 0xFF, 0x7F,
            0x00, 0x01, 0x00,
            0x00, 0x00, 0x00
        ]
        let byteCount = bytes.count

        let result = bytes.withUnsafeMutableBytes { rawBuf in
            withUnsafeMutableAudioBufferList(rawBuf.baseAddress!, byteCount: byteCount, channels: 1) { abl in
                AudioFormatConverter.convertInt24ToInt16(
                    audioBufferList: abl, numSamples: 3,
                    srcChannels: 1, dstChannels: 1,
                    isInterleaved: true, bytesPerSrcSample: 3
                )
            }
        }

        let int16s = dataToInt16Array(result)
        #expect(int16s.count == 3)
        #expect(int16s[0] == Int16.max)
        #expect(int16s[1] == 1)
        #expect(int16s[2] == 0)
    }

    @Test func int24ToInt16_4ByteContainer() {
        var bytes: [UInt8] = [
            0x00, 0x00, 0xFF, 0x7F,
            0x00, 0x00, 0x00, 0x00
        ]
        let byteCount4 = bytes.count

        let result = bytes.withUnsafeMutableBytes { rawBuf in
            withUnsafeMutableAudioBufferList(rawBuf.baseAddress!, byteCount: byteCount4, channels: 1) { abl in
                AudioFormatConverter.convertInt24ToInt16(
                    audioBufferList: abl, numSamples: 2,
                    srcChannels: 1, dstChannels: 1,
                    isInterleaved: true, bytesPerSrcSample: 4
                )
            }
        }

        let int16s = dataToInt16Array(result)
        #expect(int16s.count == 2)
        #expect(int16s[0] == Int16.max)
        #expect(int16s[1] == 0)
    }

    // MARK: - Int32 → Int16

    @Test func int32ToInt16_basicConversion() {
        var samples: [Int32] = [Int32.max, 0, Int32.min]
        let result = samples.withUnsafeMutableBytes { rawBuf in
            withUnsafeMutableAudioBufferList(rawBuf.baseAddress!, byteCount: rawBuf.count, channels: 1) { abl in
                AudioFormatConverter.convertInt32ToInt16(
                    audioBufferList: abl, numSamples: 3,
                    srcChannels: 1, dstChannels: 1, isInterleaved: true
                )
            }
        }

        let int16s = dataToInt16Array(result)
        #expect(int16s.count == 3)
        #expect(int16s[0] == Int16.max)
        #expect(int16s[1] == 0)
        #expect(int16s[2] == Int16.min)
    }

    @Test func int32ToInt16_stereoDownmixToMono() {
        let maxVal = Int32.max
        let minVal = Int32.min
        var samples: [Int32] = [maxVal, minVal]
        let result = samples.withUnsafeMutableBytes { rawBuf in
            withUnsafeMutableAudioBufferList(rawBuf.baseAddress!, byteCount: rawBuf.count, channels: 1) { abl in
                AudioFormatConverter.convertInt32ToInt16(
                    audioBufferList: abl, numSamples: 1,
                    srcChannels: 2, dstChannels: 1, isInterleaved: true
                )
            }
        }

        let int16s = dataToInt16Array(result)
        #expect(int16s.count == 1)
        #expect(int16s[0] == 0)
    }

    // MARK: - Int16 passthrough

    @Test func extractInt16_monoPassthrough() {
        var samples: [Int16] = [100, -200, 32767, -32768, 0]
        let result = samples.withUnsafeMutableBytes { rawBuf in
            withUnsafeMutableAudioBufferList(rawBuf.baseAddress!, byteCount: rawBuf.count, channels: 1) { abl in
                AudioFormatConverter.extractInt16(
                    audioBufferList: abl, numSamples: 5,
                    srcChannels: 1, dstChannels: 1, isInterleaved: true
                )
            }
        }

        let int16s = dataToInt16Array(result)
        #expect(int16s == [100, -200, 32767, -32768, 0])
    }

    @Test func extractInt16_stereoToMonoDownmix() {
        var samples: [Int16] = [100, 200, -100, 100]
        let result = samples.withUnsafeMutableBytes { rawBuf in
            withUnsafeMutableAudioBufferList(rawBuf.baseAddress!, byteCount: rawBuf.count, channels: 1) { abl in
                AudioFormatConverter.extractInt16(
                    audioBufferList: abl, numSamples: 2,
                    srcChannels: 2, dstChannels: 1, isInterleaved: true
                )
            }
        }

        let int16s = dataToInt16Array(result)
        #expect(int16s.count == 2)
        #expect(int16s[0] == 150)
        #expect(int16s[1] == 0)
    }

    // MARK: - readInt24 directly

    @Test func readInt24_packed3ByteSignExtension() {
        var bytes: [UInt8] = [0xFF, 0xFF, 0xFF]
        let result = bytes.withUnsafeMutableBytes { rawBuf in
            let ptr = rawBuf.baseAddress!.assumingMemoryBound(to: UInt8.self)
            return AudioFormatConverter.readInt24(from: ptr, at: 0, bytesPerSample: 3)
        }
        #expect(result == -1)
    }

    @Test func readInt24_packed3BytePositive() {
        var bytes: [UInt8] = [0x00, 0x01, 0x00]
        let result = bytes.withUnsafeMutableBytes { rawBuf in
            let ptr = rawBuf.baseAddress!.assumingMemoryBound(to: UInt8.self)
            return AudioFormatConverter.readInt24(from: ptr, at: 0, bytesPerSample: 3)
        }
        #expect(result == 256)
    }

    @Test func readInt24_packed3ByteMaxPositive() {
        var bytes: [UInt8] = [0xFF, 0xFF, 0x7F]
        let result = bytes.withUnsafeMutableBytes { rawBuf in
            let ptr = rawBuf.baseAddress!.assumingMemoryBound(to: UInt8.self)
            return AudioFormatConverter.readInt24(from: ptr, at: 0, bytesPerSample: 3)
        }
        #expect(result == 8388607)
    }

    // MARK: - AVAudioPCMBuffer Float32 → Int16

    @Test func convertFloat32FromPCMBuffer_monoBasic() {
        var channel0: [Float] = [0.0, 0.5, -0.5, 1.0]
        let result = channel0.withUnsafeMutableBufferPointer { buf in
            var ptr = buf.baseAddress!
            return withUnsafeMutablePointer(to: &ptr) { channelDataPtr in
                AudioFormatConverter.convertFloat32ToInt16(
                    floatChannelData: UnsafePointer(channelDataPtr),
                    frameCount: 4, srcChannels: 1, dstChannels: 1
                )
            }
        }

        let int16s = dataToInt16Array(result)
        #expect(int16s.count == 4)
        #expect(int16s[0] == 0)
        #expect(int16s[1] == Int16(0.5 * Float32(Int16.max)))
        #expect(int16s[2] == Int16(-0.5 * Float32(Int16.max)))
        #expect(int16s[3] == Int16.max)
    }

    @Test func float32ToInt16_singleSample() {
        let samples: [Float32] = [0.25]
        let result = withInterleavedFloat32Buffer(samples, channels: 1) { abl in
            AudioFormatConverter.convertFloat32ToInt16(
                audioBufferList: abl, numSamples: 1,
                srcChannels: 1, dstChannels: 1, isInterleaved: true
            )
        }

        let int16s = dataToInt16Array(result)
        #expect(int16s.count == 1)
        #expect(int16s[0] == Int16(0.25 * Float32(Int16.max)))
    }
}

// MARK: - Test Helpers

private func dataToInt16Array(_ data: Data) -> [Int16] {
    data.withUnsafeBytes { raw in
        Array(raw.bindMemory(to: Int16.self))
    }
}

private func withInterleavedFloat32Buffer<T>(
    _ samples: [Float32], channels: Int, body: (UnsafeMutableAudioBufferListPointer) -> T
) -> T {
    var samples = samples
    return samples.withUnsafeMutableBytes { rawBuf in
        withUnsafeMutableAudioBufferList(rawBuf.baseAddress!, byteCount: rawBuf.count, channels: UInt32(channels)) { abl in
            body(abl)
        }
    }
}

private func withUnsafeMutableAudioBufferList<T>(
    _ pointer: UnsafeMutableRawPointer, byteCount: Int, channels: UInt32 = 1,
    body: (UnsafeMutableAudioBufferListPointer) -> T
) -> T {
    let ablPtr = UnsafeMutablePointer<AudioBufferList>.allocate(capacity: 1)
    defer { ablPtr.deallocate() }

    ablPtr.pointee.mNumberBuffers = 1
    withUnsafeMutablePointer(to: &ablPtr.pointee.mBuffers) { bufPtr in
        bufPtr.pointee.mNumberChannels = channels
        bufPtr.pointee.mDataByteSize = UInt32(byteCount)
        bufPtr.pointee.mData = pointer
    }

    let abl = UnsafeMutableAudioBufferListPointer(ablPtr)
    return body(abl)
}
// swiftlint:enable force_unwrapping
