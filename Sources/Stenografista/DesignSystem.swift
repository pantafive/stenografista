import AppKit

// MARK: - Design System

enum Typography {
    static let rowPrimary = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let rowSecondary = NSFont.systemFont(ofSize: 12)
    static let sectionHeader = NSFont.systemFont(ofSize: 11, weight: .semibold)
    static let panelTitle = NSFont.systemFont(ofSize: 15, weight: .semibold)
    static let caption = NSFont.systemFont(ofSize: 12)
    static let footer = NSFont.systemFont(ofSize: 11)
    static let badge = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let badgeCompact = NSFont.systemFont(ofSize: 10, weight: .bold)
    static let control = NSFont.systemFont(ofSize: 13)
    static let controlStrong = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static func personName(host: Bool) -> NSFont { .systemFont(ofSize: 13, weight: host ? .semibold : .regular) }
    static let disclosure = NSFont.systemFont(ofSize: 13)
}

enum Spacing {
    static let micro: CGFloat = 2
    static let xsmall: CGFloat = 4
    static let small: CGFloat = 8
    static let medium: CGFloat = 12
    static let large: CGFloat = 16
    static let xlarge: CGFloat = 20
    static let xxlarge: CGFloat = 24
}

enum Metrics {
    static let windowDefault = NSSize(width: 1200, height: 760)
    static let windowMin = NSSize(width: 960, height: 520)
    static let listWidth: CGFloat = 536
    static let listMinWidth: CGFloat = 400
    static let inspectorWidth: CGFloat = 270
    static let rowItem: CGFloat = 60
    static let rowHeader: CGFloat = 26
    static let audioPlayerHeight: CGFloat = 44
    static let speakerBarHeight: CGFloat = 32
    static let badgeHeight: CGFloat = 18
    static let badgeRadius: CGFloat = 4
    static let speakerDot: CGFloat = 12
}

enum Palette {
    static let window = dynamic(light: NSColor.white, dark: gray(0x1E, 0x1E, 0x20))
    static let separator = dynamic(light: NSColor(white: 0, alpha: 0.09), dark: NSColor(white: 1, alpha: 0.1))
    static let fill = dynamic(light: NSColor(white: 0, alpha: 0.05), dark: NSColor(white: 1, alpha: 0.07))
    static let fill2 = dynamic(light: NSColor(white: 0, alpha: 0.08), dark: NSColor(white: 1, alpha: 0.11))
    static let group = dynamic(light: NSColor(white: 0, alpha: 0.018), dark: NSColor(white: 1, alpha: 0.03))
    static let borderStrong = dynamic(light: gray(0x8A, 0x82, 0x88), dark: gray(0x6F, 0x68, 0x70))
    static let glassEdge = dynamic(light: NSColor(white: 0, alpha: 0.1), dark: NSColor(white: 1, alpha: 0.12))
    static let accent = dynamic(light: BrandColors.accent, dark: BrandColors.accentHover)

    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }

    private static func gray(_ red: Int, _ green: Int, _ blue: Int, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: alpha)
    }
}
