import Foundation

public final class AudioPreprocessor {
    private var highPassFilter: BiquadHighPassFilter

    public init(sampleRate: Double) {
        highPassFilter = BiquadHighPassFilter(sampleRate: sampleRate, cutoffHz: 80.0)
    }

    public func process(_ samples: inout [Float]) {
        guard !samples.isEmpty else { return }
        highPassFilter.process(&samples)
    }
}

// MARK: - Biquad High-Pass Filter

private final class BiquadHighPassFilter {
    private let b0, b1, b2, a1, a2: Float

    private var w1: Float = 0
    private var w2: Float = 0

    init(sampleRate: Double, cutoffHz: Double) {
        let k = Float(tan(.pi * cutoffHz / sampleRate))
        let kk = k * k
        let sqrt2k = Float(2.0.squareRoot()) * k
        let norm = 1.0 / (1.0 + sqrt2k + kk)
        b0 =  norm
        b1 = -2.0 * norm
        b2 =  norm
        a1 = 2.0 * (kk - 1.0) * norm
        a2 = (1.0 - sqrt2k + kk) * norm
    }

    func process(_ samples: inout [Float]) {
        var localW1 = w1
        var localW2 = w2

        for i in samples.indices {
            let x = samples[i]
            let w = x - a1 * localW1 - a2 * localW2
            samples[i] = b0 * w + b1 * localW1 + b2 * localW2
            localW2 = localW1
            localW1 = w
        }

        w1 = localW1
        w2 = localW2
    }
}
