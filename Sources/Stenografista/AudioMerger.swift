@preconcurrency import AVFoundation
import CoreMedia

public final class AudioMerger {
    private let outputSampleRate: Float64 = 48000.0

    private let chunkFrameCount: Int = 4096

    public init() { /* no-op */ }

    public static func validateM4A(_ path: String) async -> Bool {
        guard FileManager.default.fileExists(atPath: path) else { return false }
        let url = URL(fileURLWithPath: path)
        let asset = AVURLAsset(url: url)
        do {
            let tracks = try await asset.load(.tracks)
            let audioTracks = tracks.filter { $0.mediaType == .audio }
            guard audioTracks.count >= 2 else { return false }

            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: audioTracks[0], outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ])
            guard reader.canAdd(output) else { return false }
            reader.add(output)
            guard reader.startReading() else { return false }
            guard output.copyNextSampleBuffer() != nil else { return false }
            return true
        } catch {
            return false
        }
    }

    public func merge(micPath: String, systemPath: String, outputPath: String) async throws {
        let fm = FileManager.default
        let micExists = fm.fileExists(atPath: micPath)
        let systemExists = fm.fileExists(atPath: systemPath)

        guard micExists || systemExists else {
            throw AudioMergerError.noInputFiles
        }

        let micSamples: [Float32] = micExists ? try readPCMSamples(from: micPath) : []
        let systemSamples: [Float32] = systemExists ? try readPCMSamples(from: systemPath) : []

        let maxLength = max(micSamples.count, systemSamples.count)
        guard maxLength > 0 else {
            throw AudioMergerError.emptyInput
        }

        log("Mic samples: \(micSamples.count), System samples: \(systemSamples.count), Max: \(maxLength)")

        let mixSamples = buildStereoMix(mic: micSamples, system: systemSamples, length: maxLength)

        let micPadded = padToLength(micSamples, length: maxLength)
        let systemPadded = padToLength(systemSamples, length: maxLength)

        let date = MediaRecordingDate.captureDate(mic: URL(fileURLWithPath: micPath), system: URL(fileURLWithPath: systemPath))
        try await writeMultiTrackM4A(
            date: date,
            mixStereo: mixSamples,
            micMono: micPadded,
            systemMono: systemPadded,
            frameCount: maxLength,
            to: outputPath
        )

        if let date {
            try? RecordingMetadataStore.saveSourceDate(date, source: .file, at: PathUtils.metaPath(for: outputPath))
        }
        log("Wrote multi-track M4A: \(outputPath)")
    }

    private func log(_ message: String) { Log.info(message, tag: "AudioMerger") }

    // MARK: - Read PCM samples from WAV via AVFoundation

    private func readPCMSamples(from path: String) throws -> [Float32] {
        let url = URL(fileURLWithPath: path)
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw AudioMergerError.cannotReadFile(path, error)
        }

        let inputFormat = file.processingFormat
        let inputFrameCount = AVAudioFrameCount(file.length)

        guard inputFrameCount > 0 else {
            return []
        }

        let needsResample = inputFormat.sampleRate != outputSampleRate

        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: outputSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw AudioMergerError.cannotCreateFormat
        }

        if !needsResample, inputFormat.channelCount == 1 {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: inputFrameCount) else {
                throw AudioMergerError.cannotCreateBuffer
            }
            do {
                try file.read(into: buffer)
            } catch {
                throw AudioMergerError.cannotReadFile(path, error)
            }
            return Array(UnsafeBufferPointer(
                // floatChannelData is non-nil for pcmFormatFloat32 format
                // swiftlint:disable:next force_unwrapping
                start: buffer.floatChannelData![0],
                count: Int(buffer.frameLength)
            ))
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw AudioMergerError.cannotCreateConverter
        }

        let ratio = outputSampleRate / inputFormat.sampleRate
        let estimatedOutputFrames = AVAudioFrameCount(Double(inputFrameCount) * ratio)
        let outputCapacity = estimatedOutputFrames + 1024

        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outputCapacity) else {
            throw AudioMergerError.cannotCreateBuffer
        }

        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: inputFrameCount) else {
            throw AudioMergerError.cannotCreateBuffer
        }
        do {
            try file.read(into: inputBuffer)
        } catch {
            throw AudioMergerError.cannotReadFile(path, error)
        }

        var readAllInput = false
        let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
            if readAllInput {
                outStatus.pointee = .endOfStream
                return nil
            }
            readAllInput = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError, withInputFrom: inputBlock)

        if status == .error, let err = conversionError {
            throw AudioMergerError.conversionFailed(err)
        }

        return Array(UnsafeBufferPointer(
            // floatChannelData is non-nil for pcmFormatFloat32 format
            // swiftlint:disable:next force_unwrapping
            start: outputBuffer.floatChannelData![0],
            count: Int(outputBuffer.frameLength)
        ))
    }

    // MARK: - Mix and Pad Helpers

    private func buildStereoMix(mic: [Float32], system: [Float32], length: Int) -> [Float32] {
        var interleaved = [Float32](repeating: 0.0, count: length * 2)
        for i in 0..<length {
            let m: Float32 = i < mic.count ? mic[i] : 0.0
            let s: Float32 = i < system.count ? system[i] : 0.0
            let mixed = clamp(m + s)
            interleaved[i * 2] = mixed
            interleaved[i * 2 + 1] = mixed
        }
        return interleaved
    }

    private func padToLength(_ samples: [Float32], length: Int) -> [Float32] {
        if samples.count == length { return samples }
        if samples.count > length { return Array(samples.prefix(length)) }
        var padded = samples
        padded.append(contentsOf: [Float32](repeating: 0.0, count: length - samples.count))
        return padded
    }

    private func clamp(_ value: Float32) -> Float32 {
        return max(-1.0, min(1.0, value))
    }

    // MARK: - Multi-track M4A Writing with AVAssetWriter

    private func writeMultiTrackM4A(
        date: Date?,
        mixStereo: [Float32],
        micMono: [Float32],
        systemMono: [Float32],
        frameCount: Int,
        to outputPath: String
    ) async throws {
        let outputURL = URL(fileURLWithPath: outputPath)

        let fm = FileManager.default
        if fm.fileExists(atPath: outputPath) {
            try? fm.removeItem(atPath: outputPath)
        }

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .m4a)
        } catch {
            throw AudioMergerError.cannotCreateOutputFile(outputPath, error)
        }

        if let date { writer.metadata = [MediaRecordingDate.tag(date)] }

        let stereoSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000
        ]
        let monoSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000
        ]

        let mixInput = AVAssetWriterInput(mediaType: .audio, outputSettings: stereoSettings)
        let micInput = AVAssetWriterInput(mediaType: .audio, outputSettings: monoSettings)
        let systemInput = AVAssetWriterInput(mediaType: .audio, outputSettings: monoSettings)

        mixInput.expectsMediaDataInRealTime = false
        micInput.expectsMediaDataInRealTime = false
        systemInput.expectsMediaDataInRealTime = false

        guard writer.canAdd(mixInput) else {
            throw AudioMergerError.cannotAddTrack("stereo mix")
        }
        writer.add(mixInput)

        guard writer.canAdd(micInput) else {
            throw AudioMergerError.cannotAddTrack("mic")
        }
        writer.add(micInput)

        guard writer.canAdd(systemInput) else {
            throw AudioMergerError.cannotAddTrack("system")
        }
        writer.add(systemInput)

        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        try writeAllTracksInterleaved(
            mixStereo: mixStereo,
            micMono: micMono,
            systemMono: systemMono,
            frameCount: frameCount,
            mixInput: mixInput,
            micInput: micInput,
            systemInput: systemInput
        )

        mixInput.markAsFinished()
        micInput.markAsFinished()
        systemInput.markAsFinished()

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            nonisolated(unsafe) let w = writer
            w.finishWriting {
                if w.status == .failed {
                    continuation.resume(throwing: AudioMergerError.writeFailed(
                        w.error ?? AudioMergerError.writerFinishedUnexpectedly(status: w.status.rawValue)))
                } else {
                    continuation.resume()
                }
            }
        }

        if writer.status != .completed {
            throw AudioMergerError.writeFailed(
                writer.error ?? AudioMergerError.writerFinishedUnexpectedly(status: writer.status.rawValue))
        }
    }

    // MARK: - Interleaved Multi-Track Writing

    // The lockstep writer needs every track input and reader at once.
    // swiftlint:disable:next function_parameter_count
    private func writeAllTracksInterleaved(
        mixStereo: [Float32],
        micMono: [Float32],
        systemMono: [Float32],
        frameCount: Int,
        mixInput: AVAssetWriterInput,
        micInput: AVAssetWriterInput,
        systemInput: AVAssetWriterInput
    ) throws {
        let stereoFmtDesc = try makeFormatDescription(channels: 2)
        let monoFmtDesc = try makeFormatDescription(channels: 1)

        var offset = 0
        while offset < frameCount {
            let thisChunk = min(chunkFrameCount, frameCount - offset)

            try appendChunk(samples: mixStereo, offset: offset, count: thisChunk,
                            bytesPerFrame: 8, formatDescription: stereoFmtDesc, to: mixInput)
            try appendChunk(samples: micMono, offset: offset, count: thisChunk,
                            bytesPerFrame: 4, formatDescription: monoFmtDesc, to: micInput)
            try appendChunk(samples: systemMono, offset: offset, count: thisChunk,
                            bytesPerFrame: 4, formatDescription: monoFmtDesc, to: systemInput)

            offset += thisChunk
        }
    }

    private func makeFormatDescription(channels: UInt32) throws -> CMAudioFormatDescription {
        let bytesPerFrame = UInt32(channels) * 4
        var asbd = AudioStreamBasicDescription(
            mSampleRate: outputSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: bytesPerFrame,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytesPerFrame,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var desc: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &asbd,
            layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil,
            extensions: nil, formatDescriptionOut: &desc
        )
        guard status == noErr, let result = desc else {
            throw AudioMergerError.cannotCreateFormat
        }
        return result
    }

    private func appendChunk(
        samples: [Float32],
        offset: Int,
        count: Int,
        bytesPerFrame: Int,
        formatDescription: CMAudioFormatDescription,
        to input: AVAssetWriterInput
    ) throws {
        while !input.isReadyForMoreMediaData {
            Thread.sleep(forTimeInterval: 0.001)
        }
        let sb = try createSampleBuffer(
            from: samples, sampleOffset: offset, frameCount: count,
            bytesPerFrame: bytesPerFrame, formatDescription: formatDescription
        )
        guard input.append(sb) else {
            throw AudioMergerError.appendFailed(frame: offset)
        }
    }

    private func createSampleBuffer(
        from samples: [Float32],
        sampleOffset: Int,
        frameCount: Int,
        bytesPerFrame: Int,
        formatDescription: CMAudioFormatDescription
    ) throws -> CMSampleBuffer {
        let floatsPerFrame = bytesPerFrame / MemoryLayout<Float32>.size
        let floatOffset = sampleOffset * floatsPerFrame
        let floatCount = frameCount * floatsPerFrame
        let dataSize = floatCount * MemoryLayout<Float32>.size

        var blockBuffer: CMBlockBuffer?
        var status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: dataSize,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: dataSize,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == kCMBlockBufferNoErr, let block = blockBuffer else {
            throw AudioMergerError.cannotCreateBuffer
        }

        status = CMBlockBufferAssureBlockMemory(block)
        guard status == kCMBlockBufferNoErr else {
            throw AudioMergerError.cannotCreateBuffer
        }

        try samples.withUnsafeBufferPointer { bufferPtr in
            // baseAddress is non-nil for non-empty buffer (samples is non-empty here)
            // swiftlint:disable:next force_unwrapping
            let rawPtr = UnsafeRawPointer(bufferPtr.baseAddress!.advanced(by: floatOffset))
            let replaceStatus = CMBlockBufferReplaceDataBytes(
                with: rawPtr,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: dataSize
            )
            guard replaceStatus == kCMBlockBufferNoErr else {
                throw AudioMergerError.cannotCreateBuffer
            }
        }

        let presentationTime = CMTime(
            value: CMTimeValue(sampleOffset),
            timescale: CMTimeScale(outputSampleRate)
        )
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(outputSampleRate)),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )

        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            dataReady: true,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDescription,
            sampleCount: frameCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr, let sb = sampleBuffer else {
            throw AudioMergerError.cannotCreateBuffer
        }

        return sb
    }
}

// MARK: - Errors

public enum AudioMergerError: Error, CustomStringConvertible {
    case noInputFiles
    case emptyInput
    case cannotReadFile(String, Error)
    case cannotCreateFormat
    case cannotCreateBuffer
    case cannotCreateConverter
    case conversionFailed(Error)
    case cannotCreateOutputFile(String, Error)
    case cannotAddTrack(String)
    case writeFailed(Error)
    case appendFailed(frame: Int)
    case writerFinishedUnexpectedly(status: Int)

    public var description: String {
        switch self {
        case .noInputFiles:
            return "No input WAV files exist"
        case .emptyInput:
            return "Both input files are empty"
        case .cannotReadFile(let path, let error):
            return "Cannot read WAV file '\(path)': \(error)"
        case .cannotCreateFormat:
            return "Cannot create audio format"
        case .cannotCreateBuffer:
            return "Cannot create audio buffer"
        case .cannotCreateConverter:
            return "Cannot create audio converter"
        case .conversionFailed(let error):
            return "Audio conversion failed: \(error)"
        case .cannotCreateOutputFile(let path, let error):
            return "Cannot create output file '\(path)': \(error)"
        case .cannotAddTrack(let track):
            return "Cannot add \(track) input to asset writer"
        case .writeFailed(let error):
            return "Failed to write audio: \(error)"
        case .appendFailed(let frame):
            return "Failed to append audio at frame \(frame)"
        case .writerFinishedUnexpectedly(let status):
            return "Asset writer finished with unexpected status: \(status)"
        }
    }
}
