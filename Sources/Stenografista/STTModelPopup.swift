import AppKit

enum STTModelPopup {
    /// Leaves models this Mac cannot run in the menu, disabled, with the reason in the title.
    static func disableUnsupported(in popup: NSPopUpButton,
                                   physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) {
        popup.autoenablesItems = false
        for item in popup.itemArray {
            guard let raw = item.representedObject as? String, let model = STTModel(rawValue: raw) else { continue }
            let runs = model.runs(onPhysicalMemory: physicalMemory)
            item.isEnabled = runs
            if !runs { item.title = "\(model.displayName) — needs 16 GB of memory" }
        }
    }
}
