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
    static let windowDefault = NSSize(width: 1200, height: 720)
    static let windowMin = NSSize(width: 780, height: 500)
    static let rowItem: CGFloat = 60
    static let rowHeader: CGFloat = 32
    static let audioPlayerHeight: CGFloat = 44
    static let speakerBarHeight: CGFloat = 32
    static let badgeHeight: CGFloat = 18
    static let badgeRadius: CGFloat = 4
    static let personRow: CGFloat = 44
    static let personHeader: CGFloat = 32
    static let speakerDot: CGFloat = 12
}
