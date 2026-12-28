import Foundation

extension Double {
    func rounded3() -> Double {
        (self * 1000).rounded() / 1000
    }
}

public enum TranscriptionUtils {
    public static let minSamplesForSTT: Int = 8000

    public static func isTranscribable(_ samples: [Float]) -> Bool {
        AudioAnalysis.hasAudio(samples) && samples.count >= minSamplesForSTT
    }

    static func isTranscribable(
        _ samples: [Float], sampleRate: Int, quietSpeechDetector vad: VoiceActivityDetector?
    ) async throws -> Bool {
        if isTranscribable(samples) { return true }
        guard let vad, samples.count >= minSamplesForSTT, samples.contains(where: { $0 != 0 }) else { return false }
        do {
            return try await vad.filter(samples: samples, sampleRate: sampleRate).speechRanges != nil
        } catch {
            try Task.checkCancellation()
            Log.info("VAD failed on a quiet track — treating it as silent: \(error)", tag: "TranscriptionUtils")
            return false
        }
    }

    public static func transcribeWithTimeout(
        recognizer: SpeechRecognizer,
        samples: [Float],
        sampleRate: Int,
        speechRanges: [Range<TimeInterval>]? = nil,
        audioDuration: Double,
        label: String
    ) async throws -> [TranscriptionWord] {
        let timeout = max(30.0, audioDuration * 2.0)

        return try await withThrowingTaskGroup(of: [TranscriptionWord].self) { group in
            group.addTask {
                try await recognizer.transcribe(samples, sampleRate: sampleRate, speechRanges: speechRanges)
            }

            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw TranscriberError.sttTimeout(track: label, timeout: timeout)
            }

            // group has 2 tasks; next() returns non-nil until exhausted
            // swiftlint:disable:next force_unwrapping
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    public static func labelWords(
        micWords: [TranscriptionWord],
        systemWords: [TranscriptionWord],
        systemSpeakerLabels: [String]
    ) -> [LabeledWord] {
        var labeled = [LabeledWord]()
        for w in micWords {
            labeled.append(LabeledWord(word: w, speaker: "You"))
        }
        for (i, w) in systemWords.enumerated() {
            let speaker = i < systemSpeakerLabels.count ? systemSpeakerLabels[i] : "Unknown"
            labeled.append(LabeledWord(word: w, speaker: speaker))
        }
        labeled.sort { $0.word.startTime < $1.word.startTime }
        return labeled
    }

    public static func filterEchoOverlap(
        micWords: [TranscriptionWord],
        systemWords: [TranscriptionWord],
        systemSpeakerLabels: [String]
    ) -> (words: [TranscriptionWord], labels: [String]) {
        var filteredWords = [TranscriptionWord]()
        var filteredLabels = [String]()
        var droppedCount = 0

        for (index, word) in systemWords.enumerated() {
            let label = index < systemSpeakerLabels.count ? systemSpeakerLabels[index] : "Unknown"

            guard label == "Unknown" else {
                filteredWords.append(word)
                filteredLabels.append(label)
                continue
            }

            let overlapsWithMic = micWords.contains { micWord in
                word.startTime < micWord.endTime && word.endTime > micWord.startTime
            }

            if overlapsWithMic {
                droppedCount += 1
            } else {
                filteredWords.append(word)
                filteredLabels.append(label)
            }
        }

        if droppedCount > 0 {
            Log.info("Echo overlap filter: dropped \(droppedCount) Unknown system words overlapping mic track", tag: "TranscriptionUtils")
        }

        return (filteredWords, filteredLabels)
    }

    // MARK: - Silence-hallucination filter

    public static let maxNoiseFloor: Float = 0.01

    static let silenceMargin: Float = 0.5

    static let maxDroppedFraction = 0.2

    public static func noiseFloor(
        _ samples: [Float],
        sampleRate: Int,
        frameDuration: Double = 0.1
    ) -> Float {
        guard !samples.isEmpty else { return 0.002 }
        let frameSize = Int(Double(sampleRate) * frameDuration)
        guard frameSize > 0 else { return 0.002 }

        var frameRMSValues = [Float]()
        frameRMSValues.reserveCapacity(samples.count / frameSize + 1)

        var offset = 0
        while offset + frameSize <= samples.count {
            var sumSquares: Float = 0
            for i in offset..<(offset + frameSize) {
                sumSquares += samples[i] * samples[i]
            }
            frameRMSValues.append((sumSquares / Float(frameSize)).squareRoot())
            offset += frameSize
        }

        guard !frameRMSValues.isEmpty else { return 0.002 }
        frameRMSValues.sort()

        let idx = max(0, min(frameRMSValues.count - 1, frameRMSValues.count / 10))
        return min(max(0.001, frameRMSValues[idx]), maxNoiseFloor)
    }

    public static func filterSilenceHallucinations(
        words: [TranscriptionWord],
        samples: [Float],
        sampleRate: Int
    ) -> [TranscriptionWord] {
        guard !words.isEmpty, !samples.isEmpty, sampleRate > 0 else { return words }
        let floorRMS = noiseFloor(samples, sampleRate: sampleRate)
        let dropBelow = floorRMS * silenceMargin

        let silent = words.map { word in
            let startIdx = max(0, Int(word.startTime * Double(sampleRate)))
            let endIdx = min(samples.count, Int(word.endTime * Double(sampleRate)))
            guard endIdx > startIdx else { return false }

            var sumSquares: Float = 0
            for i in startIdx..<endIdx {
                sumSquares += samples[i] * samples[i]
            }
            let rms = (sumSquares / Float(endIdx - startIdx)).squareRoot()
            return rms < dropBelow
        }

        let dropped = silent.count { $0 }
        guard Double(dropped) <= maxDroppedFraction * Double(words.count) else {
            Log.info(
                "Silence filter: \(dropped)/\(words.count) words below the floor "
                    + "(\(String(format: "%.4f", floorRMS))) — the track is quiet, not hallucinating; keeping all",
                tag: "TranscriptionUtils"
            )
            return words
        }
        return words.indices.filter { !silent[$0] }.map { heard in
            let word = words[heard]
            let text = (heard - 1...heard + 1)
                .filter { $0 == heard || isSilentPart($0, ofSentenceAt: heard, in: words, silent: silent) }
                .map { words[$0].text }
                .joined(separator: " ")
            return TranscriptionWord(
                text: text, startTime: word.startTime, endTime: word.endTime,
                confidence: word.confidence, attachment: word.attachment
            )
        }
    }

    private static func isSilentPart(
        _ index: Int, ofSentenceAt heard: Int, in words: [TranscriptionWord], silent: [Bool]
    ) -> Bool {
        guard words.indices.contains(index), silent[index] else { return false }
        let word = words[index], neighbour = words[heard]
        let shifts = 0..<MergedTrackPipeline.longestShiftIntoPause
        if index > heard {
            return shifts.contains(word.startTime - neighbour.endTime)
                && word.endsSentence && !neighbour.endsSentence && !word.startsWithCapital
        }
        guard shifts.contains(neighbour.startTime - word.startTime), !word.endsSentence else { return false }
        if index == 0 || words[index - 1].endsSentence { return word.text.first?.isLowercase != true }
        let previous = words[index - 1]
        let followsMark = previous.text.last?.isPunctuation == true
        let followsAtOnce = word.startTime - previous.endTime < MergedTrackPipeline.longestShiftIntoPause
        return (followsAtOnce || !followsMark) && !silent[index - 1] && !neighbour.startsWithCapital
    }

    public static func collectSpeakers(
        micWords: [TranscriptionWord],
        systemSpeakerLabels: [String]
    ) -> [String] {
        var speakerSet = [String]()
        if !micWords.isEmpty { speakerSet.append("You") }
        for label in systemSpeakerLabels where !speakerSet.contains(label) {
            speakerSet.append(label)
        }
        return speakerSet
    }
}
