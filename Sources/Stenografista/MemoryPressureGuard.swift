import Darwin
import os

public enum MemoryPressureGuard {
    private static let logger = Logger(subsystem: "dev.pantafive.stenografista", category: "MemoryPressureGuard")

    public static let minimumBytes: UInt64 = 1_500_000_000

    public static let transcriptionMinimumBytes: UInt64 = 2_000_000_000

    /// GigaAM Multilingual v2 peaked at 5.4–7.2 GB of process memory on 11–35 minute calls.
    static let gigaAMTranscriptionMinimumBytes: UInt64 = 5_500_000_000

    public static func transcriptionMinimumBytes(for model: STTModel) -> UInt64 {
        model == .gigaam ? gigaAMTranscriptionMinimumBytes : transcriptionMinimumBytes
    }

    public static let summarizationMinimumBytes: UInt64 = 1_500_000_000

    static let summaryModelMinimumBytes: [String: UInt64] = [
        "mlx-community/gemma-4-e4b-it-4bit": 5_300_000_000,
        "mlx-community/gemma-4-12B-it-4bit": 9_000_000_000
    ]

    public static func summarizationMinimumBytes(forModel modelID: String) -> UInt64 {
        max(sizeEstimateBytes(forModel: modelID), summaryModelMinimumBytes[modelID] ?? 0)
    }

    private static func sizeEstimateBytes(forModel modelID: String) -> UInt64 {
        guard let billions = paramBillions(in: modelID), billions > 4 else {
            return summarizationMinimumBytes
        }
        let extraBytes = (billions - 4) * 0.72 * 1_073_741_824
        return summarizationMinimumBytes + UInt64(extraBytes)
    }

    static func paramBillions(in modelID: String) -> Double? {
        let chars = Array(modelID)
        var i = 0
        while i < chars.count {
            guard chars[i].isNumber else { i += 1; continue }
            var j = i
            while j < chars.count, chars[j].isNumber || chars[j] == "." { j += 1 }
            if j < chars.count, chars[j] == "B" || chars[j] == "b", j + 1 == chars.count || !chars[j + 1].isLetter {
                return Double(String(chars[i..<j]))
            }
            i = j
        }
        return nil
    }

    public enum PressureLevel: Int32 {
        case normal = 1
        case warn = 2
        case critical = 4

        var label: String {
            switch self {
            case .normal: "normal"
            case .warn: "high"
            case .critical: "critical"
            }
        }
    }

    public static func availableMemoryMB() -> UInt64? {
        let bytes = availableMemoryBytes()
        guard bytes < UInt64.max else { return nil }
        return bytes / 1_048_576
    }

    public static func pressureLevel() -> PressureLevel? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let result = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        guard result == 0 else { return nil }
        return PressureLevel(rawValue: level)
    }

    static func admits(pressure: PressureLevel?, availableBytes: UInt64, requiredBytes: UInt64) -> Bool {
        if let pressure, pressure != .normal { return false }
        return availableBytes >= requiredBytes
    }

    public struct Admission {
        public let pressure: PressureLevel?
        public let availableBytes: UInt64
        public let requiredBytes: UInt64

        public var admitted: Bool {
            MemoryPressureGuard.admits(pressure: pressure, availableBytes: availableBytes, requiredBytes: requiredBytes)
        }

        public var shortfall: String {
            MemoryPressureGuard.shortfall(pressure: pressure, availableBytes: availableBytes,
                                          requiredBytes: requiredBytes)
        }
    }

    public static func admission(requiredBytes: UInt64) -> Admission {
        Admission(pressure: pressureLevel(), availableBytes: availableMemoryBytes(), requiredBytes: requiredBytes)
    }

    static func shortfall(pressure: PressureLevel?, availableBytes: UInt64, requiredBytes: UInt64) -> String {
        let available = availableBytes == UInt64.max ? "?" : "\(availableBytes / 1_048_576)"
        let counts = "\(available) MB available, \(requiredBytes / 1_048_576) MB needed"
        if let pressure, pressure != .normal {
            return "System memory pressure is \(pressure.label) (\(counts))"
        }
        return "Not enough free memory (\(counts))"
    }

    public static func isSufficient(for label: String, minimumBytes: UInt64? = nil, quiet: Bool = false) -> Bool {
        let level = pressureLevel()
        let threshold = minimumBytes ?? self.minimumBytes
        let available = availableMemoryBytes()
        guard !admits(pressure: level, availableBytes: available, requiredBytes: threshold) else { return true }
        if !quiet {
            if let level, level != .normal {
                logger.warning("VM pressure level \(level.rawValue) (not normal) — skipping \(label)")
            } else {
                let availableMB = available / 1_048_576
                let thresholdMB = threshold / 1_048_576
                logger.warning("Low memory: \(availableMB) MB available, threshold \(thresholdMB) MB — skipping \(label)")
            }
        }
        return false
    }

    static func availableMemoryBytes() -> UInt64 {
        var vmStats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let result = withUnsafeMutablePointer(to: &vmStats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return UInt64.max }
        return reclaimableAdjustedBytes(freePages: UInt64(vmStats.free_count),
                                        purgeablePages: UInt64(vmStats.purgeable_count),
                                        inactivePages: UInt64(vmStats.inactive_count),
                                        pageSize: UInt64(vm_kernel_page_size))
    }

    static func reclaimableAdjustedBytes(freePages: UInt64, purgeablePages: UInt64,
                                         inactivePages: UInt64, pageSize: UInt64) -> UInt64 {
        (freePages + purgeablePages + inactivePages / 2) * pageSize
    }

    public static func memoryBreakdown() -> String {
        var vmStats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        let result = withUnsafeMutablePointer(to: &vmStats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return "memory stats unavailable" }
        let pageSize = UInt64(vm_kernel_page_size)
        let mb: (UInt32) -> UInt64 = { UInt64($0) * pageSize / 1_048_576 }
        let free = mb(vmStats.free_count)
        let purgeable = mb(vmStats.purgeable_count)
        let inactive = mb(vmStats.inactive_count)
        let fileBacked = mb(vmStats.external_page_count)
        var memsize: UInt64 = 0
        var memsizeLen = MemoryLayout<UInt64>.size
        sysctlbyname("hw.memsize", &memsize, &memsizeLen, nil, 0)
        let total = memsize / 1_048_576
        let avail = reclaimableAdjustedBytes(freePages: UInt64(vmStats.free_count),
                                             purgeablePages: UInt64(vmStats.purgeable_count),
                                             inactivePages: UInt64(vmStats.inactive_count),
                                             pageSize: pageSize) / 1_048_576
        let pressure = pressureLevel()?.label ?? "unknown"
        return "avail=\(avail)MB pressure=\(pressure) (free=\(free) purgeable=\(purgeable) " +
               "inactive=\(inactive)MB) fileBacked=\(fileBacked)MB total=\(total)MB"
    }
}
