@testable import Stenografista
import Testing

struct MLXMemoryLimitsTests {
    @Test func applyingCapsTheBufferCacheAndSetsASoftCeiling() {
        MLXMemoryLimits.apply()
        #expect(MLXMemoryLimits.current.cache == MLXMemoryLimits.cacheLimitBytes)
        #expect(MLXMemoryLimits.current.memory >= 2 * MLXMemoryLimits.cacheLimitBytes)
    }
}
