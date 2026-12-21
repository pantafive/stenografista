import AppKit
@testable import Stenografista
import Testing

private let gib: UInt64 = 1 << 30

private func memory(physical: UInt64 = 32 * gib, available: UInt64,
                    pressure: MemoryPressureGuard.PressureLevel? = .normal) -> ModelRecommendation.Memory {
    ModelRecommendation.Memory(physical: physical, available: available, pressure: pressure)
}

@Test func speechRecommendsGigaAMForItsLanguageWhenItFits() {
    let result = ModelRecommendation.speech(language: "ru", memory: memory(available: 12 * gib))
    #expect(result.modelID == STTModel.gigaam.rawValue)
    #expect(result.menuTitle == "Recommended: GigaAM Multilingual v2")
    #expect(result.detail == "Recommended for Russian: GigaAM Multilingual v2, needs 6.4 GB, 12.0 GB free now.")
}

@Test func speechKeepsHeadroomAboveTheAdmissionThreshold() {
    let threshold = MemoryPressureGuard.transcriptionMinimumBytes(for: .gigaam)
    let result = ModelRecommendation.speech(language: "ru", memory: memory(available: threshold + gib / 2))
    #expect(result.modelID == STTModel.whisperLargeTurbo.rawValue)
}

@Test func speechSkipsModelsTheMacCannotRun() {
    let result = ModelRecommendation.speech(language: "ru", memory: memory(physical: 8 * gib, available: 8 * gib))
    #expect(result.modelID == STTModel.whisperLargeTurbo.rawValue)
}

@Test func speechRecommendsWhisperForLanguagesOutsideGigaAMAndAutoDetect() {
    for language in ["ja", nil] as [String?] {
        let result = ModelRecommendation.speech(language: language, memory: memory(available: 20 * gib))
        #expect(result.modelID == STTModel.whisperLargeTurbo.rawValue)
    }
    let auto = ModelRecommendation.speech(language: nil, memory: memory(available: 20 * gib))
    #expect(auto.detail.hasPrefix("Recommended: Whisper Large Turbo,"))
}

@Test func speechShowsWhenNoModelFits() {
    let result = ModelRecommendation.speech(language: "en", memory: memory(available: gib + gib / 2))
    #expect(result.modelID == nil)
    #expect(result.menuTitle == ModelRecommendation.noFitTitle)
    #expect(result.detail == "No model fits now: 1.5 GB free, the smallest needs 2.3 GB.")
}

@Test func noModelFitsUnderMemoryPressure() {
    let result = ModelRecommendation.summary(memory: memory(available: 30 * gib, pressure: .warn))
    #expect(result.modelID == nil)
    #expect(result.detail == "No model fits now: memory pressure is high.")
}

@Test func summaryRecommendsTheLargestGemmaThatFits() {
    #expect(ModelRecommendation.summary(memory: memory(available: 12 * gib)).modelID == "mlx-community/gemma-4-12B-it-4bit")
    let small = ModelRecommendation.summary(memory: memory(available: 7 * gib))
    #expect(small.modelID == Config.defaultSummaryModel)
    #expect(small.detail == "Recommended: Gemma 4 E4B, needs 6.2 GB, 7.0 GB free now.")
    #expect(ModelRecommendation.summary(memory: memory(available: 5 * gib)).modelID == nil)
}

@MainActor @Test func markShowsTheRecommendationOnceAtTheEndOfThePicker() {
    let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    popup.addItems(withTitles: ["A", "B"])
    ModelRecommendation(modelID: "a", menuTitle: "Recommended: A", detail: "").mark(popup)
    ModelRecommendation(modelID: nil, menuTitle: ModelRecommendation.noFitTitle, detail: "").mark(popup)
    #expect(popup.itemTitles == ["A", "B", "", ModelRecommendation.noFitTitle])
    #expect(popup.lastItem?.isEnabled == false)
    #expect(popup.itemArray[2].isSeparatorItem)
}
