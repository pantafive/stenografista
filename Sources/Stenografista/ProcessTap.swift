import CoreAudio
import Foundation

struct TapBuffer {
    let samples: [Float32]
    let channels: Int
    let sampleRate: Double

    var hasSound: Bool { samples.contains { abs($0) >= 1e-7 } }
}

protocol AudioTap: AnyObject {
    func open(
        _ scope: TapScope, excluding excluded: [AudioObjectID],
        deliver: @escaping (TapBuffer) -> Void, died: @escaping () -> Void
    ) throws
    func rewrite(to scope: TapScope, excluding excluded: [AudioObjectID]) -> OSStatus
    func close()
}

struct TapHardware {
    var makeTap: () -> AudioTap
    var processes: () -> [AudioProcessEntry]
    var isAnythingPlaying: (_ excluded: [AudioObjectID]) -> Bool
    var now: () -> TimeInterval
    var checkInterval: TimeInterval

    @available(macOS 14.2, *)
    static let system = Self(
        makeTap: { ProcessTap() },
        processes: AudioProcessQuery.audioProcesses,
        isAnythingPlaying: AudioProcessQuery.anyProcessPlayingAudio(except:),
        now: { ProcessInfo.processInfo.systemUptime },
        checkInterval: 0.5
    )
}

@available(macOS 14.2, *)
final class ProcessTap: AudioTap {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var retained: Unmanaged<ProcessTap>?
    private var sampleRate: Double = 48000.0
    private var channels: Int = 2
    private var deliver: (TapBuffer) -> Void = { _ in /* no-op */ }
    private let aliveQueue = DispatchQueue(label: "com.pantafive.stenografista.tap-alive")
    private var isClosed = false

    func open(
        _ scope: TapScope, excluding excluded: [AudioObjectID],
        deliver: @escaping (TapBuffer) -> Void, died: @escaping () -> Void
    ) throws {
        self.deliver = deliver
        do {
            try openTap(scope, excluding: excluded)
        } catch {
            close()
            throw error
        }
        reportDeath(died)
    }

    private func openTap(_ scope: TapScope, excluding excluded: [AudioObjectID]) throws {
        let description = Self.describe(scope, excluding: excluded)
        let tapStatus = AudioHardwareCreateProcessTap(description, &tapID)
        guard tapStatus == noErr else { throw CoreAudioTapError.createTapFailed(tapStatus) }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "Stenografista Tap",
            kAudioAggregateDeviceUIDKey as String: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceTapAutoStartKey as String: true,
            kAudioAggregateDeviceTapListKey as String: [
                [
                    kAudioSubTapUIDKey as String: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey as String: true
                ]
            ]
        ]
        let aggregateStatus = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard aggregateStatus == noErr else { throw CoreAudioTapError.createAggregateDeviceFailed(aggregateStatus) }
        readFormat()

        let retained = Unmanaged.passRetained(self)
        self.retained = retained
        let procStatus = AudioDeviceCreateIOProcID(aggregateID, ioProcCallback, retained.toOpaque(), &ioProcID)
        guard procStatus == noErr else { throw CoreAudioTapError.createIOProcFailed(procStatus) }
        let startStatus = AudioDeviceStart(aggregateID, ioProcID)
        guard startStatus == noErr else { throw CoreAudioTapError.startFailed(startStatus) }
    }

    private func readFormat() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyVirtualFormat,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        let status = AudioObjectGetPropertyData(aggregateID, &address, 0, nil, &size, &format)
        guard status == noErr else {
            Log.info("Could not read stream format (\(status)), using defaults: \(sampleRate)Hz \(channels)ch", tag: "CoreAudioTap")
            return
        }
        if format.mSampleRate > 0 { sampleRate = format.mSampleRate }
        if format.mChannelsPerFrame > 0 { channels = Int(format.mChannelsPerFrame) }
    }

    func rewrite(to scope: TapScope, excluding excluded: [AudioObjectID]) -> OSStatus {
        var description = Self.describe(scope, excluding: excluded)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyDescription,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        return withUnsafeMutablePointer(to: &description) { pointer in
            AudioObjectSetPropertyData(tapID, &address, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), pointer)
        }
    }

    func close() {
        aliveQueue.sync { isClosed = true }
        if let ioProcID {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil
        if aggregateID != AudioObjectID(kAudioObjectUnknown) { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != AudioObjectID(kAudioObjectUnknown) { AudioHardwareDestroyProcessTap(tapID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        retained?.release()
        retained = nil
    }

    private func reportDeath(_ died: @escaping () -> Void) {
        let device = aggregateID
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(device, &address, aliveQueue) { [weak self] _, _ in
            guard let self, !self.isClosed else { return }
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsAlive,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var isAlive: UInt32 = 1
            var size = UInt32(MemoryLayout<UInt32>.size)
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, &isAlive)
            if isAlive == 0 { died() }
        }
    }

    fileprivate func handleIOProc(_ input: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var samples: [Float32] = []
        samples.reserveCapacity(buffers.reduce(0) { $0 + Int($1.mDataByteSize) } / MemoryLayout<Float32>.size)
        for buffer in buffers {
            guard let data = buffer.mData else { continue }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float32>.size
            samples.append(contentsOf: UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float32.self), count: count))
        }
        guard !samples.isEmpty else { return }
        deliver(TapBuffer(samples: samples, channels: channels, sampleRate: sampleRate))
    }

    private static func describe(_ scope: TapScope, excluding excluded: [AudioObjectID]) -> CATapDescription {
        let description: CATapDescription
        switch scope {
        case .global:
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        case .apps(let objects):
            description = CATapDescription(stereoMixdownOfProcesses: objects)
        }
        description.name = "Stenografista"
        return description
    }
}

@available(macOS 14.2, *)
private let ioProcCallback: AudioDeviceIOProc = { _, _, input, _, _, _, clientData -> OSStatus in
    guard let clientData else { return noErr }
    Unmanaged<ProcessTap>.fromOpaque(clientData).takeUnretainedValue().handleIOProc(input)
    return noErr
}
