import Darwin
import MLX

public enum MLXMemoryLimits {
    public static let cacheLimitBytes = 1_073_741_824

    public static func apply() { _ = applied }

    public static var current: (cache: Int, memory: Int) { (Memory.cacheLimit, Memory.memoryLimit) }

    private static let applied: Void = {
        var memsize: UInt64 = 0
        var len = MemoryLayout<UInt64>.size
        sysctlbyname("hw.memsize", &memsize, &len, nil, 0)
        let memoryLimit = max(2 * cacheLimitBytes, Int(memsize / 2))
        Memory.cacheLimit = cacheLimitBytes
        Memory.memoryLimit = memoryLimit
        Log.info("MLX limits set: cache=\(cacheLimitBytes / 1_048_576) MB, memory=\(memoryLimit / 1_048_576) MB",
                 tag: "MLX")
    }()
}
