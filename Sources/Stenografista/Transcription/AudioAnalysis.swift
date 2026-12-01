import Foundation

public enum AudioAnalysis {
    public struct Stats {
        public let rms: Float
        public let peak: Float
    }

    public static func audioStats(_ samples: [Float]) -> Stats {
        guard !samples.isEmpty else { return Stats(rms: 0, peak: 0) }
        var sumSquares: Float = 0
        var peak: Float = 0
        for s in samples {
            sumSquares += s * s
            let abs = s < 0 ? -s : s
            if abs > peak { peak = abs }
        }
        let rms = (sumSquares / Float(samples.count)).squareRoot()
        return Stats(rms: rms, peak: peak)
    }

    public static func hasAudio(_ samples: [Float], rmsThreshold: Float = 1e-3, peakThreshold: Float = 0.01) -> Bool {
        guard !samples.isEmpty else { return false }
        let stats = audioStats(samples)
        return stats.rms > rmsThreshold || stats.peak > peakThreshold
    }

    public static func rmsEnergy(_ samples: [Float], sampleRate: Int, startTime: Double, endTime: Double) -> Float {
        let startIdx = max(0, Int(startTime * Double(sampleRate)))
        let endIdx = min(samples.count, Int(endTime * Double(sampleRate)))
        guard endIdx > startIdx else { return 0 }
        var sumSquares: Float = 0
        for i in startIdx..<endIdx {
            sumSquares += samples[i] * samples[i]
        }
        return (sumSquares / Float(endIdx - startIdx)).squareRoot()
    }
}
