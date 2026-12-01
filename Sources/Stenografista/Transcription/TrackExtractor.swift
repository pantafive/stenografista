import AVFoundation

public struct TrackExtractor: TrackExtracting {
    public init() { /* no-op */ }

    public func audioTrackCount(from path: String) async throws -> Int {
        let url = URL(fileURLWithPath: path)
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.load(.tracks)
        return tracks.filter { $0.mediaType == .audio }.count
    }

    public func extractTrack(at trackIndex: Int, from path: String, targetSampleRate: Float64) async throws -> [Float] {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))

        let track: AVAssetTrack
        let formats: [CMFormatDescription]
        do {
            let audioTracks = try await asset.load(.tracks).filter { $0.mediaType == .audio }
            guard trackIndex < audioTracks.count else {
                throw TrackExtractorError.trackNotFound(index: trackIndex, available: audioTracks.count)
            }
            track = audioTracks[trackIndex]
            formats = try await track.load(.formatDescriptions)
        } catch let error as TrackExtractorError {
            throw error
        } catch {
            throw TrackExtractorError.cannotCreateReader(error)
        }
        guard let format = formats.first else { throw TrackExtractorError.unknownSampleRate }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw TrackExtractorError.cannotCreateReader(error)
        }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw TrackExtractorError.cannotAddOutput
        }
        reader.add(output)
        guard reader.startReading() else {
            throw TrackExtractorError.readFailed(reader.error)
        }

        let decoder = try TrackDecoder(output: output, format: format)
        let samples: [Float]
        if decoder.sampleRate == targetSampleRate {
            var all = [Float]()
            while let chunk = try decoder.next() { all.append(contentsOf: chunk) }
            samples = all
        } else {
            samples = try Self.resample(decoder, to: targetSampleRate)
        }

        if reader.status == .failed {
            throw TrackExtractorError.readFailed(reader.error)
        }
        return samples
    }

    private static func resample(_ source: TrackDecoder, to targetRate: Double) throws -> [Float] {
        guard let inFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: source.sampleRate, channels: 1,
                                           interleaved: false),
              let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: targetRate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
            throw TrackExtractorError.cannotCreateConverter
        }
        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue

        var sourceError: Error?
        let inputBlock: AVAudioConverterInputBlock = { _, status in
            let chunk: [Float]?
            do {
                chunk = try source.next()
            } catch {
                sourceError = error
                chunk = nil
            }
            guard let chunk,
                  let buffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(chunk.count)),
                  let channel = buffer.floatChannelData?[0] else {
                status.pointee = .endOfStream
                return nil
            }
            buffer.frameLength = AVAudioFrameCount(chunk.count)
            chunk.withUnsafeBufferPointer { src in
                if let base = src.baseAddress { channel.update(from: base, count: src.count) }
            }
            status.pointee = .haveData
            return buffer
        }

        let capacity: AVAudioFrameCount = 16384
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else {
            throw TrackExtractorError.cannotCreateConverter
        }
        var samples = [Float]()
        while true {
            outBuffer.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: outBuffer, error: &error, withInputFrom: inputBlock)
            if let sourceError { throw sourceError }
            if status == .error { throw TrackExtractorError.conversionFailed(error) }
            if let channel = outBuffer.floatChannelData?[0], outBuffer.frameLength > 0 {
                samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(outBuffer.frameLength)))
            }
            if status == .endOfStream { break }
        }
        return samples
    }
}

final class TrackDecoder {
    let sampleRate: Double

    private static let heldFrames = 65536
    private static let decodeFrames: AVAudioFrameCount = 8192
    private static let stereoGain = Float(0.5).squareRoot()

    private let output: AVAssetReaderTrackOutput
    private let fileFormat: AVAudioFormat
    private let isPCM: Bool
    private let channelCount: Int
    private let converter: AVAudioConverter
    private let decoded: AVAudioPCMBuffer
    private var startTrimLeft = 0
    private var endTrim = 0
    private var held: [Float] = []
    private var inputDone = false
    private var decodingDone = false

    init(output: AVAssetReaderTrackOutput, format: CMFormatDescription) throws {
        let fileFormat = AVAudioFormat(cmAudioFormatDescription: format)
        guard fileFormat.sampleRate > 0, fileFormat.channelCount > 0 else { throw TrackExtractorError.unknownSampleRate }
        guard let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: fileFormat.sampleRate,
                                      channels: fileFormat.channelCount, interleaved: false),
              let converter = AVAudioConverter(from: fileFormat, to: pcm),
              let decoded = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: Self.decodeFrames) else {
            throw TrackExtractorError.cannotCreateConverter
        }
        var cookieSize = 0
        if let cookie = CMAudioFormatDescriptionGetMagicCookie(format, sizeOut: &cookieSize), cookieSize > 0 {
            converter.magicCookie = Data(bytes: cookie, count: cookieSize)
        }
        self.output = output
        self.fileFormat = fileFormat
        self.isPCM = fileFormat.streamDescription.pointee.mFormatID == kAudioFormatLinearPCM
        self.channelCount = Int(fileFormat.channelCount)
        self.converter = converter
        self.decoded = decoded
        self.sampleRate = fileFormat.sampleRate
    }

    func next() throws -> [Float]? {
        while !decodingDone {
            decoded.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: decoded, error: &error) { [unowned self] _, status in
                self.nextPackets(status)
            }
            if status == .error { throw TrackExtractorError.decodeFailed(error) }
            appendMono(decoded)
            if status == .endOfStream || (inputDone && decoded.frameLength == 0) {
                decodingDone = true
                held.removeLast(min(endTrim, held.count))
                break
            }
            if held.count > Self.heldFrames {
                let ready = held.count - Self.heldFrames
                let chunk = Array(held[..<ready])
                held.removeFirst(ready)
                return chunk
            }
        }
        guard !held.isEmpty else { return nil }
        defer { held = [] }
        return held
    }

    private func nextPackets(_ status: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        guard !inputDone, let sampleBuffer = output.copyNextSampleBuffer() else {
            inputDone = true
            status.pointee = .endOfStream
            return nil
        }
        startTrimLeft += frames(sampleBuffer, kCMSampleBufferAttachmentKey_TrimDurationAtStart)
        endTrim += frames(sampleBuffer, kCMSampleBufferAttachmentKey_TrimDurationAtEnd)
        let count = CMSampleBufferGetNumSamples(sampleBuffer)
        guard count > 0, let buffer = isPCM ? pcmBuffer(sampleBuffer, frames: count) : packetBuffer(sampleBuffer, packets: count) else {
            status.pointee = .noDataNow
            return nil
        }
        status.pointee = .haveData
        return buffer
    }

    private func packetBuffer(_ sampleBuffer: CMSampleBuffer, packets: Int) -> AVAudioBuffer? {
        guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        let buffer = AVAudioCompressedBuffer(format: fileFormat, packetCapacity: AVAudioPacketCount(packets),
                                             maximumPacketSize: max(length, 1))
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: buffer.data) == kCMBlockBufferNoErr
        else { return nil }
        var descriptions: UnsafePointer<AudioStreamPacketDescription>?
        var descriptionsSize = 0
        CMSampleBufferGetAudioStreamPacketDescriptionsPtr(sampleBuffer, packetDescriptionsPointerOut: &descriptions,
                                                          sizeOut: &descriptionsSize)
        if let descriptions, let target = buffer.packetDescriptions {
            target.update(from: descriptions, count: min(packets, descriptionsSize / MemoryLayout<AudioStreamPacketDescription>.size))
        }
        buffer.packetCount = AVAudioPacketCount(packets)
        buffer.byteLength = UInt32(length)
        return buffer
    }

    private func pcmBuffer(_ sampleBuffer: CMSampleBuffer, frames: Int) -> AVAudioBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: fileFormat, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames),
                                                                   into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }

    private func frames(_ sampleBuffer: CMSampleBuffer, _ key: CFString) -> Int {
        guard let value = CMGetAttachment(sampleBuffer, key: key, attachmentModeOut: nil),
              CFGetTypeID(value) == CFDictionaryGetTypeID() else { return 0 }
        let time = CMTimeMakeFromDictionary(unsafeDowncast(value, to: CFDictionary.self))
        guard time.isValid else { return 0 }
        return Int(CMTimeConvertScale(time, timescale: Int32(sampleRate), method: .roundHalfAwayFromZero).value)
    }

    private func appendMono(_ buffer: AVAudioPCMBuffer) {
        let count = Int(buffer.frameLength)
        guard count > 0, let channels = buffer.floatChannelData else { return }
        let skip = min(startTrimLeft, count)
        startTrimLeft -= skip
        guard skip < count else { return }
        held.reserveCapacity(held.count + count - skip)
        switch channelCount {
        case 1:
            held.append(contentsOf: UnsafeBufferPointer(start: channels[0] + skip, count: count - skip))
        case 2:
            let left = channels[0], right = channels[1]
            for i in skip..<count { held.append((left[i] + right[i]) * Self.stereoGain) }
        default:
            let gain = 1 / Float(channelCount).squareRoot()
            for i in skip..<count {
                var sum: Float = 0
                for c in 0..<channelCount { sum += channels[c][i] }
                held.append(sum * gain)
            }
        }
    }
}

// MARK: - Errors

public enum TrackExtractorError: Error, CustomStringConvertible {
    case trackNotFound(index: Int, available: Int)
    case cannotCreateReader(Error)
    case cannotAddOutput
    case readFailed(Error?)
    case unknownSampleRate
    case cannotCreateConverter
    case decodeFailed(Error?)
    case conversionFailed(Error?)

    public var description: String {
        switch self {
        case .trackNotFound(let index, let available):
            return "Track \(index) not found (file has \(available) audio tracks)"
        case .cannotCreateReader(let error):
            return "Cannot create asset reader: \(error)"
        case .cannotAddOutput:
            return "Cannot add track output to asset reader"
        case .readFailed(let error):
            return "Failed to read audio track: \(error?.localizedDescription ?? "unknown error")"
        case .unknownSampleRate:
            return "Audio track has no sample rate in its format description"
        case .cannotCreateConverter:
            return "Cannot create the audio converter"
        case .decodeFailed(let error):
            return "Audio decoding failed: \(error?.localizedDescription ?? "unknown error")"
        case .conversionFailed(let error):
            return "Sample rate conversion failed: \(error?.localizedDescription ?? "unknown error")"
        }
    }
}
