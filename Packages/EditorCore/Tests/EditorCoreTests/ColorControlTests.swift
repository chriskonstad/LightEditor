import CoreImage
import Foundation
import Testing
@testable import EditorCore

/// Vibrance, the HSL mixer's chroma gates and a mask's Temperature, against what other
/// editors do (the December 2026 editing audit).
@Suite struct ColorControlTests {
    /// Gamma-encoded sRGB test colors, as linear sRGB.
    static let colors: [(name: String, rgb: (Double, Double, Double))] = [
        ("deep blue", (20, 40, 160)), ("red", (220, 30, 30)), ("foliage", (60, 90, 40)), ("sky", (120, 170, 230)),
        ("muted green", (110, 125, 95)), ("skin", (224, 172, 138)), ("tan skin", (198, 134, 100)), ("teal", (40, 150, 150)),
    ].map { ($0.0, (ColorMath.srgbToLinear($0.1.0 / 255), ColorMath.srgbToLinear($0.1.1 / 255), ColorMath.srgbToLinear($0.1.2 / 255))) }

    private func lab(_ p: SIMD4<Float>) -> (L: Double, a: Double, b: Double) {
        ColorMath.linearToOklab(Double(p.x), Double(p.y), Double(p.z))
    }

    private func vibrance(_ amount: Double, _ rgb: (Double, Double, Double)) -> SIMD4<Float> {
        pixel(graded(solid(rgb.0, rgb.1, rgb.2)) { $0.setScalar(.vibrance, amount, at: testClock.now()) })
    }

    /// Vibrance keeps each color's lightness and hue; CIVibrance made deep blue 2.15
    /// times as bright at −100.
    @Test(arguments: [-100.0, -50, 50, 100]) func vibranceKeepsLightnessAndHue(_ amount: Double) {
        for (name, rgb) in Self.colors {
            let before = pixel(solid(rgb.0, rgb.1, rgb.2)), after = vibrance(amount, rgb)
            #expect(abs(lab(after).L - lab(before).L) < 0.004, "\(name) at \(amount): L \(lab(before).L) → \(lab(after).L)")
            var turn = abs(oklabHue(after) - oklabHue(before))
            turn = min(turn, 360 - turn)
            #expect(turn < 1.5, "\(name) at \(amount) turns \(turn)°")
        }
    }

    /// Lowering Vibrance takes muted colors toward gray first and leaves vivid ones the
    /// most; CIVibrance did the reverse (deep blue kept 21%, skin 89%).
    @Test func lowerVibranceSparesVividColors() {
        func kept(_ name: String) -> Double {
            let rgb = Self.colors.first { $0.name == name }!.rgb
            return chroma(vibrance(-100, rgb)) / chroma(pixel(solid(rgb.0, rgb.1, rgb.2)))
        }
        #expect(kept("deep blue") > 0.55 && kept("red") > 0.55, "vivid: blue \(kept("deep blue")), red \(kept("red"))")
        #expect(kept("muted green") < 0.3 && kept("skin") < 0.4, "muted: green \(kept("muted green")), skin \(kept("skin"))")
        #expect(kept("muted green") < kept("sky") && kept("sky") < kept("deep blue"))
    }

    /// Raising it adds most to muted colors, little to vivid ones and to skin, and stops
    /// where a color would leave P3.
    @Test func higherVibranceFavorsMutedColorsAndSparesSkin() {
        func gain(_ name: String) -> Double {
            let rgb = Self.colors.first { $0.name == name }!.rgb
            return chroma(vibrance(100, rgb)) / chroma(pixel(solid(rgb.0, rgb.1, rgb.2)))
        }
        #expect(gain("muted green") > 1.8, "muted green \(gain("muted green"))")
        #expect(gain("red") < 1.1 && gain("deep blue") < 1.15, "vivid: red \(gain("red")), blue \(gain("deep blue"))")
        #expect(gain("skin") < 1.35 && gain("tan skin") < 1.35, "skin \(gain("skin")), tan \(gain("tan skin"))")
        // +50 is halfway: CIVibrance stopped once a channel reached zero, so +50 and +100 looked alike.
        let rgb = Self.colors.first { $0.name == "foliage" }!.rgb
        let half = chroma(vibrance(50, rgb)), full = chroma(vibrance(100, rgb))
        #expect(full > half * 1.15, "foliage: +50 \(half), +100 \(full)")
        for (name, rgb) in Self.colors {
            let c = vibrance(100, rgb)
            let p3 = [0.8224621 * c.x + 0.1775380 * c.y, 0.0331941 * c.x + 0.9668058 * c.y, 0.0170827 * c.x + 0.0723974 * c.y + 0.9105199 * c.z]
            #expect(p3.min()! > -1e-3 && p3.max()! < 1 + 1e-3, "\(name) leaves P3: \(p3)")
        }
    }

    /// A pale color selects its band: band Saturation −100 used to leave half the
    /// chroma of a pale sky, and Luminance barely moved muted colors.
    @Test func hslSelectsPaleColors() {
        // A pale sky blue, Oklab chroma about 0.025.
        let pale = ColorMath.oklabToLinear(0.75, -0.007, -0.024)
        let base = solid(pale.r, pale.g, pale.b)
        let gray = chroma(pixel(graded(base) { $0.setScalar(.hsl(.blue, .saturation), -100, at: testClock.now()) }))
        #expect(gray < 0.002, "pale blue keeps chroma \(gray) at blue Saturation −100")
        let darker = lab(pixel(graded(base) { $0.setScalar(.hsl(.blue, .luminance), -100, at: testClock.now()) })).L
        #expect(0.75 - darker > 0.35 * 0.75 * 0.5, "pale blue at blue Luminance −100: L \(darker)")
        // Gray stays put.
        let neutral = pixel(graded(solid(0.2, 0.2, 0.2)) {
            for band in HueBand.allCases { $0.setScalar(.hsl(band, .luminance), 100, at: testClock.now()) }
        })
        #expect(abs(neutral.y - 0.2) < 1e-3)
    }

    /// A mask's Temperature warms as much as it cools: it was 30 K a step, so on gray
    /// +100 moved Oklab b by +2.5 and −100 by −9.0.
    @Test func maskTemperatureIsEvenBothWays() {
        let gray = solid(0.2, 0.2, 0.2)
        func shift(_ value: Double) -> Double {
            lab(pixel(MaskRenderer.applyLocal([.localTemperature: value], to: gray))).b - lab(pixel(gray)).b
        }
        for value in [25.0, 50, 100] {
            let warm = shift(value), cool = -shift(-value)
            #expect(warm > 0 && cool > 0)
            #expect(max(warm, cool) / min(warm, cool) < 1.5, "±\(value): warms \(warm), cools \(cool)")
        }
        #expect(abs(MaskRenderer.localTemperature(100, neutral: 6500) - 12_682) < 10)
        #expect(abs(MaskRenderer.localTemperature(-100, neutral: 6500) - 4370) < 10)
    }
}
