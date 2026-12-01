import CoreAudio
import Foundation

enum AudioFormatConverter {
    // MARK: - Float32 → Int16

    static func convertFloat32ToInt16(
        audioBufferList: UnsafeMutableAudioBufferListPointer,
        numSamples: Int,
        srcChannels: Int,
        dstChannels: Int,
        isInterleaved: Bool
    ) -> Data {
        let outputSampleCount = numSamples * dstChannels
        var output = Data(count: outputSampleCount * MemoryLayout<Int16>.size)

        // swiftlint:disable:next closure_body_length - unsafe pointer arithmetic must remain in one scope
        output.withUnsafeMutableBytes { outRaw in
            let outPtr = outRaw.bindMemory(to: Int16.self)

            if isInterleaved {
                guard let bufferData = audioBufferList[0].mData else { return }
                let floatPtr = bufferData.assumingMemoryBound(to: Float32.self)

                for i in 0..<numSamples {
                    if dstChannels == 1, srcChannels > 1 {
                        var sum: Float32 = 0
                        for ch in 0..<srcChannels {
                            sum += floatPtr[i * srcChannels + ch]
                        }
                        let avg = sum / Float32(srcChannels)
                        let clamped = max(-1.0, min(1.0, avg))
                        outPtr[i] = Int16(clamped * Float32(Int16.max))
                    } else {
                        for ch in 0..<dstChannels {
                            let srcCh = ch < srcChannels ? ch : 0
                            let sample = floatPtr[i * srcChannels + srcCh]
                            let clamped = max(-1.0, min(1.0, sample))
                            outPtr[i * dstChannels + ch] = Int16(clamped * Float32(Int16.max))
                        }
                    }
                }
            } else {
                if dstChannels == 1 {
                    for i in 0..<numSamples {
                        var sum: Float32 = 0
                        for ch in 0..<min(srcChannels, audioBufferList.count) {
                            guard let chData = audioBufferList[ch].mData else { continue }
                            let chPtr = chData.assumingMemoryBound(to: Float32.self)
                            sum += chPtr[i]
                        }
                        let avg = sum / Float32(srcChannels)
                        let clamped = max(-1.0, min(1.0, avg))
                        outPtr[i] = Int16(clamped * Float32(Int16.max))
                    }
                } else {
                    for i in 0..<numSamples {
                        for ch in 0..<dstChannels {
                            let srcCh = ch < min(srcChannels, audioBufferList.count) ? ch : 0
                            guard let chData = audioBufferList[srcCh].mData else { continue }
                            let chPtr = chData.assumingMemoryBound(to: Float32.self)
                            let sample = chPtr[i]
                            let clamped = max(-1.0, min(1.0, sample))
                            outPtr[i * dstChannels + ch] = Int16(clamped * Float32(Int16.max))
                        }
                    }
                }
            }
        }

        return output
    }

    // MARK: - Int24 → Int16

    static func convertInt24ToInt16(
        audioBufferList: UnsafeMutableAudioBufferListPointer,
        numSamples: Int,
        srcChannels: Int,
        dstChannels: Int,
        isInterleaved: Bool,
        bytesPerSrcSample: Int
    ) -> Data {
        let outputSampleCount = numSamples * dstChannels
        var output = Data(count: outputSampleCount * MemoryLayout<Int16>.size)

        // swiftlint:disable:next closure_body_length - unsafe pointer arithmetic must remain in one scope
        output.withUnsafeMutableBytes { outRaw in
            let outPtr = outRaw.bindMemory(to: Int16.self)

            if isInterleaved {
                guard let bufferData = audioBufferList[0].mData else { return }
                let srcBytes = bufferData.assumingMemoryBound(to: UInt8.self)
                let bytesPerFrame = bytesPerSrcSample * srcChannels

                for i in 0..<numSamples {
                    if dstChannels == 1, srcChannels > 1 {
                        var sum: Int32 = 0
                        for ch in 0..<srcChannels {
                            let offset = i * bytesPerFrame + ch * bytesPerSrcSample
                            let sample24 = readInt24(from: srcBytes, at: offset, bytesPerSample: bytesPerSrcSample)
                            sum += sample24
                        }
                        let avg = sum / Int32(srcChannels)
                        outPtr[i] = Int16(clamping: avg >> 8)
                    } else {
                        for ch in 0..<dstChannels {
                            let srcCh = ch < srcChannels ? ch : 0
                            let offset = i * bytesPerFrame + srcCh * bytesPerSrcSample
                            let sample24 = readInt24(from: srcBytes, at: offset, bytesPerSample: bytesPerSrcSample)
                            outPtr[i * dstChannels + ch] = Int16(clamping: sample24 >> 8)
                        }
                    }
                }
            } else {
                if dstChannels == 1 {
                    for i in 0..<numSamples {
                        var sum: Int32 = 0
                        for ch in 0..<min(srcChannels, audioBufferList.count) {
                            guard let chData = audioBufferList[ch].mData else { continue }
                            let srcBytes = chData.assumingMemoryBound(to: UInt8.self)
                            let offset = i * bytesPerSrcSample
                            sum += readInt24(from: srcBytes, at: offset, bytesPerSample: bytesPerSrcSample)
                        }
                        let avg = sum / Int32(srcChannels)
                        outPtr[i] = Int16(clamping: avg >> 8)
                    }
                } else {
                    for i in 0..<numSamples {
                        for ch in 0..<dstChannels {
                            let srcCh = ch < min(srcChannels, audioBufferList.count) ? ch : 0
                            guard let chData = audioBufferList[srcCh].mData else { continue }
                            let srcBytes = chData.assumingMemoryBound(to: UInt8.self)
                            let offset = i * bytesPerSrcSample
                            let sample24 = readInt24(from: srcBytes, at: offset, bytesPerSample: bytesPerSrcSample)
                            outPtr[i * dstChannels + ch] = Int16(clamping: sample24 >> 8)
                        }
                    }
                }
            }
        }

        return output
    }

    static func readInt24(from ptr: UnsafePointer<UInt8>, at offset: Int, bytesPerSample: Int) -> Int32 {
        if bytesPerSample == 3 {
            let b0 = Int32(ptr[offset])
            let b1 = Int32(ptr[offset + 1])
            let b2 = Int32(ptr[offset + 2])
            let raw = b0 | (b1 << 8) | (b2 << 16)
            return (raw << 8) >> 8
        }
        let b0 = Int32(ptr[offset])
        let b1 = Int32(ptr[offset + 1])
        let b2 = Int32(ptr[offset + 2])
        let b3 = Int32(ptr[offset + 3])
        let raw = b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
        return raw >> 8
    }

    // MARK: - Int32 → Int16

    static func convertInt32ToInt16(
        audioBufferList: UnsafeMutableAudioBufferListPointer,
        numSamples: Int,
        srcChannels: Int,
        dstChannels: Int,
        isInterleaved: Bool
    ) -> Data {
        let outputSampleCount = numSamples * dstChannels
        var output = Data(count: outputSampleCount * MemoryLayout<Int16>.size)

        // swiftlint:disable:next closure_body_length - unsafe pointer arithmetic must remain in one scope
        output.withUnsafeMutableBytes { outRaw in
            let outPtr = outRaw.bindMemory(to: Int16.self)

            if isInterleaved {
                guard let bufferData = audioBufferList[0].mData else { return }
                let srcPtr = bufferData.assumingMemoryBound(to: Int32.self)

                for i in 0..<numSamples {
                    if dstChannels == 1, srcChannels > 1 {
                        var sum: Int64 = 0
                        for ch in 0..<srcChannels {
                            sum += Int64(srcPtr[i * srcChannels + ch])
                        }
                        let avg = Int32(sum / Int64(srcChannels))
                        outPtr[i] = Int16(clamping: avg >> 16)
                    } else {
                        for ch in 0..<dstChannels {
                            let srcCh = ch < srcChannels ? ch : 0
                            outPtr[i * dstChannels + ch] = Int16(clamping: srcPtr[i * srcChannels + srcCh] >> 16)
                        }
                    }
                }
            } else {
                for i in 0..<numSamples {
                    if dstChannels == 1 {
                        var sum: Int64 = 0
                        for ch in 0..<min(srcChannels, audioBufferList.count) {
                            guard let chData = audioBufferList[ch].mData else { continue }
                            let chPtr = chData.assumingMemoryBound(to: Int32.self)
                            sum += Int64(chPtr[i])
                        }
                        let avg = Int32(sum / Int64(srcChannels))
                        outPtr[i] = Int16(clamping: avg >> 16)
                    } else {
                        for ch in 0..<dstChannels {
                            let srcCh = ch < min(srcChannels, audioBufferList.count) ? ch : 0
                            guard let chData = audioBufferList[srcCh].mData else { continue }
                            let chPtr = chData.assumingMemoryBound(to: Int32.self)
                            outPtr[i * dstChannels + ch] = Int16(clamping: chPtr[i] >> 16)
                        }
                    }
                }
            }
        }

        return output
    }

    // MARK: - Int16 passthrough

    static func extractInt16(
        audioBufferList: UnsafeMutableAudioBufferListPointer,
        numSamples: Int,
        srcChannels: Int,
        dstChannels: Int,
        isInterleaved: Bool
    ) -> Data {
        if isInterleaved, srcChannels == dstChannels {
            guard let bufferData = audioBufferList[0].mData else { return Data() }
            let byteCount = numSamples * srcChannels * MemoryLayout<Int16>.size
            return Data(bytes: bufferData, count: byteCount)
        }

        let outputSampleCount = numSamples * dstChannels
        var output = Data(count: outputSampleCount * MemoryLayout<Int16>.size)

        // swiftlint:disable:next closure_body_length - unsafe pointer arithmetic must remain in one scope
        output.withUnsafeMutableBytes { outRaw in
            let outPtr = outRaw.bindMemory(to: Int16.self)

            if isInterleaved {
                guard let bufferData = audioBufferList[0].mData else { return }
                let srcPtr = bufferData.assumingMemoryBound(to: Int16.self)

                for i in 0..<numSamples {
                    if dstChannels == 1, srcChannels > 1 {
                        var sum: Int32 = 0
                        for ch in 0..<srcChannels {
                            sum += Int32(srcPtr[i * srcChannels + ch])
                        }
                        outPtr[i] = Int16(clamping: sum / Int32(srcChannels))
                    } else {
                        for ch in 0..<dstChannels {
                            let srcCh = ch < srcChannels ? ch : 0
                            outPtr[i * dstChannels + ch] = srcPtr[i * srcChannels + srcCh]
                        }
                    }
                }
            } else {
                for i in 0..<numSamples {
                    if dstChannels == 1 {
                        var sum: Int32 = 0
                        for ch in 0..<min(srcChannels, audioBufferList.count) {
                            guard let chData = audioBufferList[ch].mData else { continue }
                            let chPtr = chData.assumingMemoryBound(to: Int16.self)
                            sum += Int32(chPtr[i])
                        }
                        outPtr[i] = Int16(clamping: sum / Int32(srcChannels))
                    } else {
                        for ch in 0..<dstChannels {
                            let srcCh = ch < min(srcChannels, audioBufferList.count) ? ch : 0
                            guard let chData = audioBufferList[srcCh].mData else { continue }
                            let chPtr = chData.assumingMemoryBound(to: Int16.self)
                            outPtr[i * dstChannels + ch] = chPtr[srcCh < audioBufferList.count ? i : 0]
                        }
                    }
                }
            }
        }

        return output
    }

    // MARK: - AVAudioPCMBuffer Float32 → Int16

    static func convertFloat32ToInt16(
        floatChannelData: UnsafePointer<UnsafeMutablePointer<Float>>,
        frameCount: Int,
        srcChannels: Int,
        dstChannels: Int
    ) -> Data {
        let outputSampleCount = frameCount * dstChannels
        var output = Data(count: outputSampleCount * MemoryLayout<Int16>.size)

        output.withUnsafeMutableBytes { outRaw in
            let outPtr = outRaw.bindMemory(to: Int16.self)

            for i in 0..<frameCount {
                if dstChannels == 1 {
                    var sum: Float32 = 0
                    for ch in 0..<srcChannels {
                        sum += floatChannelData[ch][i]
                    }
                    let avg = sum / Float32(srcChannels)
                    let clamped = max(-1.0, min(1.0, avg))
                    outPtr[i] = Int16(clamped * Float32(Int16.max))
                } else {
                    for ch in 0..<dstChannels {
                        let srcCh = ch < srcChannels ? ch : 0
                        let sample = floatChannelData[srcCh][i]
                        let clamped = max(-1.0, min(1.0, sample))
                        outPtr[i * dstChannels + ch] = Int16(clamped * Float32(Int16.max))
                    }
                }
            }
        }

        return output
    }
}
