import AppKit

struct ModelRecommendation: Equatable {
    let modelID: String?
    let menuTitle: String
    let detail: String

    static let headroom = 1.25

    static let menuItemID = NSUserInterfaceItemIdentifier("modelRecommendation")
    static let noFitTitle = "No model fits the free memory now"

    static let speechOrder: [STTModel] = [.gigaam, .whisperLargeTurbo]
    static let summaryOrder = ["mlx-community/gemma-4-12B-it-4bit", Config.defaultSummaryModel]

    struct Memory {
        let physical: UInt64
        let available: UInt64
        let pressure: MemoryPressureGuard.PressureLevel?

        static func current() -> Self {
            let physical = ProcessInfo.processInfo.physicalMemory
            let available = min(MemoryPressureGuard.availableMemoryBytes(), physical)
            return Self(physical: physical, available: min(available + ownFootprint(), physical),
                        pressure: MemoryPressureGuard.pressureLevel())
        }

        private static func ownFootprint() -> UInt64 {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
            let result = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            return result == KERN_SUCCESS ? info.phys_footprint : 0
        }
    }

    static func speech(language: String?, memory: Memory) -> Self {
        let models = speechOrder.filter { model in
            model.runs(onPhysicalMemory: memory.physical)
                && (model != .gigaam || language.map(GigaAMMLXSpeechRecognizer.modelLanguages.contains) == true)
        }
        let languageName = SupportedLanguages.all.first { $0.code != nil && $0.code == language }?.name
        return pick(models.map { ($0.rawValue, shortName($0.displayName), MemoryPressureGuard.transcriptionMinimumBytes(for: $0)) },
                    label: languageName.map { "Recommended for \($0)" } ?? "Recommended", memory: memory)
    }

    static func summary(memory: Memory) -> Self {
        let models = summaryOrder.map { id in
            (id, shortName(Config.summaryModelChoices.first { $0.id == id }?.name ?? id),
             MemoryPressureGuard.summarizationMinimumBytes(forModel: id))
        }
        return pick(models, label: "Recommended", memory: memory)
    }

    private static func pick(_ models: [(id: String, name: String, threshold: UInt64)], label: String,
                             memory: Memory) -> Self {
        if let pressure = memory.pressure, pressure != .normal {
            return Self(modelID: nil, menuTitle: noFitTitle, detail: "No model fits now: memory pressure is \(pressure.label).")
        }
        let needs = models.map { UInt64(Double($0.threshold) * headroom) }
        let free = gigabytes(memory.available)
        if let index = needs.firstIndex(where: { memory.available >= $0 }) {
            return Self(modelID: models[index].id, menuTitle: "Recommended: \(models[index].name)",
                        detail: "\(label): \(models[index].name), needs \(gigabytes(needs[index])), \(free) free now.")
        }
        return Self(modelID: nil, menuTitle: noFitTitle,
                    detail: "No model fits now: \(free) free, the smallest needs \(gigabytes(needs.min() ?? 0)).")
    }

    func mark(_ popup: NSPopUpButton) {
        guard let menu = popup.menu else { return }
        popup.autoenablesItems = false
        for item in menu.items where item.identifier == Self.menuItemID { menu.removeItem(item) }
        let item = NSMenuItem(title: menuTitle, action: nil, keyEquivalent: "")
        item.isEnabled = false
        for added in [NSMenuItem.separator(), item] {
            added.identifier = Self.menuItemID
            menu.addItem(added)
        }
    }

    private static func shortName(_ name: String) -> String {
        guard let paren = name.firstIndex(of: "(") else { return name }
        return name[..<paren].trimmingCharacters(in: .whitespaces)
    }

    private static func gigabytes(_ bytes: UInt64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_073_741_824)
    }
}
