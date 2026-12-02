import AppKit

enum BrandColors {
    static let accent = NSColor(red: 0.839, green: 0.141, blue: 0.416, alpha: 1.0)
    static let accentHover = NSColor(red: 0.761, green: 0.094, blue: 0.357, alpha: 1.0)
    static let green = NSColor(red: 0.19, green: 0.82, blue: 0.35, alpha: 1.0)

    static let speakerPalette: [String] = [
        "#8FBDD3",
        "#B8A9C9",
        "#F4B183",
        "#A8D5BA",
        "#D4A5A5",
        "#87CEEB",
        "#D2B48C",
        "#98D8C8",
        "#C3B1E1",
        "#F0C987"
    ]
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
