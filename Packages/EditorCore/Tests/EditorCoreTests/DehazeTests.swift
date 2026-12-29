import CoreImage
import Foundation
import Testing
@testable import EditorCore

/// Dehaze (`Dehaze`): it clears haze where there is some, leaves clear, dark parts of
/// the photo alone and never takes a channel below black. The old one turned 5 to 9%
/// of a photo black at +25.
@Suite struct DehazeTests {
    /// A scene through haze: a bright sky on top; below, a dark, detailed foreground on
    /// the left and the same scene far away, half airlight, on the right.
    static func hazyScene(size: Int = 512) -> CIImage {
        let airlight: SIMD3<Float> = [0.80, 0.84, 0.90]
        var row = [SIMD4<Float>](repeating: .zero, count: size * size)
        for y in 0..<size {
            for x in 0..<size {
                let checker: SIMD3<Float> = ((x / 8 + y / 8) % 2 == 0) ? [0.02, 0.03, 0.02] : [0.20, 0.14, 0.08]
                var c: SIMD3<Float>
                if y < size / 3 {
                    c = airlight
                } else if x < size / 2 {
                    c = checker
                } else {
                    c = checker * 0.5 + airlight * 0.5
                }
                row[y * size + x] = SIMD4(c, 1)
            }
        }
        return CIImage(bitmapData: row.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: size * 16,
                       size: CGSize(width: size, height: size), format: .RGBAf, colorSpace: linearSRGB)
    }

    private func dehazed(_ image: CIImage, _ amount: Double) -> CIImage {
        graded(image) { $0.setScalar(.dehaze, amount, at: testClock.now()) }
    }

    /// Mean and spread of luminance over a rect (bitmap rows from the top).
    private func stats(_ image: CIImage, _ rect: CGRect) -> (mean: Double, spread: Double, min: Double) {
        let values = pixels(image, rect: rect).map { Double(0.2126 * $0.x + 0.7152 * $0.y + 0.0722 * $0.z) }
        let mean = values.reduce(0, +) / Double(values.count)
        let spread = (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)).squareRoot()
        return (mean, spread, values.min() ?? 0)
    }

    @Test func clearsHazeWhereThereIsSome() {
        let scene = Self.hazyScene()
        // Core Image's y runs up: the foreground is the bottom of the image.
        let far = CGRect(x: 300, y: 40, width: 150, height: 200), near = CGRect(x: 40, y: 40, width: 150, height: 200)
        let before = (far: stats(scene, far), near: stats(scene, near))
        let after = dehazed(scene, 60)
        let farAfter = stats(after, far), nearAfter = stats(after, near)
        #expect(farAfter.spread > before.far.spread * 1.4, "far contrast \(before.far.spread) → \(farAfter.spread)")
        #expect(farAfter.mean < before.far.mean - 0.05, "far haze \(before.far.mean) → \(farAfter.mean)")
        #expect(abs(nearAfter.mean - before.near.mean) < 0.01, "the clear foreground \(before.near.mean) → \(nearAfter.mean)")
        #expect(farAfter.min > 0.0, "nothing goes below black: \(farAfter.min)")
    }

    @Test func addsAVeil() {
        let scene = Self.hazyScene()
        let near = CGRect(x: 40, y: 40, width: 150, height: 200)
        let before = stats(scene, near), after = stats(dehazed(scene, -80), near)
        #expect(after.mean > before.mean + 0.05 && after.spread < before.spread, "veil: \(before) → \(after)")
        // With nothing bright to measure, the veil is still light.
        let dark = pixel(dehazed(solid(0.1, 0.1, 0.1, size: 64), -80), x: 32, y: 32)
        #expect(dark.x > 0.15, "a dark photo lifts toward a light veil: \(dark.x)")
    }

    /// On a real photo at +25, almost nothing visible turns black.
    @Test func keepsShadows() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../Fixtures/DSCF2763.jpg")
        let photo = try #require(CIImage(contentsOf: url))
        let small = photo.transformed(by: CGAffineTransform(scaleX: 900 / photo.extent.width, y: 900 / photo.extent.width))
        let base = small.transformed(by: CGAffineTransform(translationX: -small.extent.minX, y: -small.extent.minY)).cropped(to: small.extent.integral)
        let before = pixels(base), after = pixels(dehazed(base, 25))
        var visible = 0, black = 0
        for (b, a) in zip(before, after) where 0.2126 * b.x + 0.7152 * b.y + 0.0722 * b.z > 0.01 {
            visible += 1
            if 0.2126 * a.x + 0.7152 * a.y + 0.0722 * a.z < 0.002 { black += 1 }
        }
        #expect(Double(black) / Double(visible) < 0.005, "\(black) of \(visible) visible pixels turn black")
    }

    /// A preview and a full-size export with its presence guide come out alike.
    @Test func previewMatchesExport() {
        let full = Self.hazyScene(size: 2048)
        let preview = full.transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25))
        var recipe = Recipe()
        recipe.setScalar(.dehaze, 50, at: testClock.now())
        var exportInputs = GradeInputs(defaults: .generic)
        exportInputs.presenceGuide = full.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: 0.5, kCIInputAspectRatioKey: 1])
        let export = GradeGraph.apply(recipe, to: full, inputs: exportInputs)
        let shown = GradeGraph.apply(recipe, to: preview, inputs: GradeInputs(defaults: .generic))
        for (rect, name) in [(CGRect(x: 1200, y: 160, width: 600, height: 800), "far"), (CGRect(x: 100, y: 1500, width: 800, height: 300), "sky")] {
            let a = stats(export, rect).mean
            let b = stats(shown, rect.applying(CGAffineTransform(scaleX: 0.25, y: 0.25))).mean
            #expect(abs(a - b) < 0.01, "\(name): export \(a), preview \(b)")
        }
    }
}
