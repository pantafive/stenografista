import AppKit
@testable import Stenografista
import Testing

@Suite("Speaker palette")
struct SpeakerPaletteTests {
    @Test func paletteHasNoOrangeOrPink() throws {
        for hex in BrandColors.speakerPalette {
            let color = try #require(NSColor.fromHex(hex))
            #expect(!BrandColors.isOrange(color), "\(hex)")
            #expect(!BrandColors.isNearAccent(color), "\(hex)")
        }
        #expect(BrandColors.speakerPaletteNames.count == BrandColors.speakerPalette.count)
    }

    private func same(_ color: NSColor, _ hex: String) -> Bool {
        guard let lhs = color.usingColorSpace(.sRGB), let rhs = NSColor.fromHex(hex)?.usingColorSpace(.sRGB) else { return false }
        return abs(lhs.redComponent - rhs.redComponent) < 0.01 && abs(lhs.greenComponent - rhs.greenComponent) < 0.01
            && abs(lhs.blueComponent - rhs.blueComponent) < 0.01
    }

    @Test func storedOrangeColoursAreRedrawnFromThePalette() {
        for hex in ["#E0782F", "#C9932C"] {
            let shown = BrandColors.speakerColor(hex, index: 0)
            #expect(BrandColors.speakerPalette.contains { same(shown, $0) }, "\(hex)")
        }
        #expect(same(BrandColors.speakerColor("#5B8DEF", index: 3), "#5B8DEF"))
    }
}
