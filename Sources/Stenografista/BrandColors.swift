import AppKit

enum BrandColors {
    static let accent = NSColor(red: 1.0, green: 0.31, blue: 0.545, alpha: 1.0)
    static let accentHover = NSColor(red: 1.0, green: 0.42, blue: 0.616, alpha: 1.0)
    static let recording = accent
    static let green = NSColor(red: 0.19, green: 0.82, blue: 0.35, alpha: 1.0)

    static let speakerPalette: [String] = ["#5B8DEF", "#3FAE6A", "#A879E6", "#2AA3B8", "#86A23A", "#7C8AA0"]
    static let speakerPaletteNames = ["Blue", "Green", "Purple", "Teal", "Olive", "Slate"]

    static func speakerColor(_ hex: String?, index: Int) -> NSColor {
        let palette = speakerPalette
        guard let hex, let color = NSColor.fromHex(hex) else {
            return NSColor.fromHex(palette[abs(index) % palette.count]) ?? .secondaryLabelColor
        }
        guard isNearAccent(color) || isOrange(color) else { return color }
        let seed = hex.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return NSColor.fromHex(palette[seed % palette.count]) ?? color
    }

    static func isOrange(_ color: NSColor) -> Bool {
        guard let rgb = color.usingColorSpace(.sRGB) else { return false }
        let hue = rgb.hueComponent
        return hue > 0.03 && hue <= 0.16 && rgb.saturationComponent >= 0.35 && rgb.brightnessComponent >= 0.4
    }

    static func isNearAccent(_ color: NSColor) -> Bool {
        guard let rgb = color.usingColorSpace(.sRGB) else { return false }
        let hue = rgb.hueComponent
        return (hue >= 0.8 || hue <= 0.03) && rgb.saturationComponent >= 0.2 && rgb.brightnessComponent >= 0.5
    }
}

extension NSColor {
    static func fromHex(_ hex: String) -> NSColor? {
        let cleaned = hex.trimmingCharacters(in: .init(charactersIn: "#"))
        guard cleaned.count == 6,
              let value = UInt64(cleaned, radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        return NSColor(red: r, green: g, blue: b, alpha: 1.0)
    }

    var hexString: String {
        guard let rgb = usingColorSpace(.sRGB) else { return "#000000" }
        let r = Int(rgb.redComponent * 255)
        let g = Int(rgb.greenComponent * 255)
        let b = Int(rgb.blueComponent * 255)
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

enum BrandMark {
    static let image: NSImage? = {
        guard let url = Bundle.main.url(forResource: "brand-mark@2x", withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 128, height: 128)
        return image
    }()
}

extension NSAlert {
    static func branded() -> NSAlert {
        let alert = NSAlert()
        if let mark = BrandMark.image { alert.icon = mark }
        return alert
    }
}
