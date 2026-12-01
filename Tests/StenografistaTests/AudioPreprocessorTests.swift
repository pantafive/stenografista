import Accelerate
import Foundation
@testable import Stenografista
import Testing

// MARK: - AudioPreprocessor Tests (high-pass filter only)

@Suite("AudioPreprocessor")
struct AudioPreprocessorTests {
    // MARK: - Helpers

    private func makeSine(hz: Float, sampleRate: Float, count: Int, amplitude: Float = 1.0) -> [Float] {
        (0..<count).map { n in
            amplitude * sin(2.0 * .pi * hz * Float(n) / sampleRate)
        }
    }

    private func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSq: Float = 0
        vDSP_svesq(samples, 1, &sumSq, vDSP_Length(samples.count))
        return sqrt(sumSq / Float(samples.count))
    }

    // MARK: - High-pass filter: passthrough above cutoff

    @Test func highPass_1kHz_passesThrough() {
        let sampleRate: Float = 48000
        let totalSamples = Int(sampleRate * 0.3)
        let settleCount = Int(sampleRate * 0.05)

        let amplitude: Float = 0.5
        var samples = makeSine(hz: 1000, sampleRate: sampleRate, count: totalSamples, amplitude: amplitude)
        let inputRms = rms(Array(samples[settleCount...]))

        let preprocessor = AudioPreprocessor(sampleRate: Double(sampleRate))
        preprocessor.process(&samples)

        let outputRms = rms(Array(samples[settleCount...]))
        let ratioDb = 20.0 * log10(outputRms / inputRms)

        #expect(abs(ratioDb) < 1.0, "1kHz signal attenuated by \(ratioDb) dB — should pass through within 1 dB")
    }

    // MARK: - High-pass filter: attenuates below cutoff

    @Test func highPass_40Hz_attenuated() {
        let sampleRate: Float = 48000
        let totalSamples = Int(sampleRate * 0.5)
        let settleCount = Int(sampleRate * 0.05)

        let amplitude: Float = 0.5
        var samples = makeSine(hz: 40, sampleRate: sampleRate, count: totalSamples, amplitude: amplitude)
        let inputRms = rms(Array(samples[settleCount...]))

        let preprocessor = AudioPreprocessor(sampleRate: Double(sampleRate))
        preprocessor.process(&samples)

        let outputRms = rms(Array(samples[settleCount...]))
        let attenuationDb = 20.0 * log10(inputRms / outputRms)

        #expect(attenuationDb > 6.0, "40Hz should be attenuated by >6 dB, got \(attenuationDb) dB")
    }

    // MARK: - Stability across frequencies

    @Test func stability_noNaN_noBlow() {
        let sampleRate: Float = 48000
        let totalSamples = Int(sampleRate * 0.3)

        for hz: Float in [20, 40, 60, 80, 100, 200, 500, 1000, 4000, 8000, 16000] {
            var samples = makeSine(hz: hz, sampleRate: sampleRate, count: totalSamples, amplitude: 0.9)
            let preprocessor = AudioPreprocessor(sampleRate: Double(sampleRate))
            preprocessor.process(&samples)

            let hasNaN = samples.contains(where: { $0.isNaN || $0.isInfinite })
            #expect(!hasNaN, "Preprocessor produced NaN/Inf for \(hz) Hz input")

            let peak = samples.map(abs).max() ?? 0
            #expect(peak < 1.1, "Output exceeded safe range for \(hz) Hz: peak=\(peak)")
        }
    }

    // MARK: - Edge cases

    @Test func process_emptyBuffer_nocrash() {
        let preprocessor = AudioPreprocessor(sampleRate: 48000)
        var samples: [Float] = []
        preprocessor.process(&samples)
        #expect(samples.isEmpty)
    }

    @Test func process_singleSample_nocrash() {
        let preprocessor = AudioPreprocessor(sampleRate: 48000)
        var samples: [Float] = [0.5]
        preprocessor.process(&samples)
        #expect(samples.count == 1)
        #expect(!samples[0].isNaN)
    }

    // MARK: - Continuity across multiple calls

    @Test func chunkVsFullBlock_identical() {
        let sampleRate: Float = 48000
        let totalSamples = Int(sampleRate * 0.25)
        let chunkSize = 4096

        let input = makeSine(hz: 440, sampleRate: sampleRate, count: totalSamples, amplitude: 0.4)

        let chunkedPreprocessor = AudioPreprocessor(sampleRate: Double(sampleRate))
        var chunkedOutput: [Float] = []
        var pos = 0
        while pos < totalSamples {
            let end = min(pos + chunkSize, totalSamples)
            var chunk = Array(input[pos..<end])
            chunkedPreprocessor.process(&chunk)
            chunkedOutput.append(contentsOf: chunk)
            pos = end
        }

        let fullPreprocessor = AudioPreprocessor(sampleRate: Double(sampleRate))
        var fullOutput = input
        fullPreprocessor.process(&fullOutput)

        #expect(chunkedOutput.count == fullOutput.count)
        for i in 0..<fullOutput.count {
            let diff = abs(chunkedOutput[i] - fullOutput[i])
            #expect(diff < 1e-5, "Sample \(i) differs: chunked=\(chunkedOutput[i]) full=\(fullOutput[i])")
        }
    }
}
