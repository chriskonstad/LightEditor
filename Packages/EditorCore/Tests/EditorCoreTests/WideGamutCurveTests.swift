import CoreImage
import Foundation
import Testing
@testable import EditorCore

/// The tone curve must not clip Display P3 colors that sRGB can't hold.
@Suite struct WideGamutCurveTests {
    static let p3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    static let mildCurve: [CurvePoint] = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.25, y: 0.22), CurvePoint(x: 0.75, y: 0.78), CurvePoint(x: 1, y: 1)]

    func p3Solid(_ r: Double, _ g: Double, _ b: Double) -> CIImage {
        CIImage(color: CIColor(red: r, green: g, blue: b, alpha: 1, colorSpace: Self.p3)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
    }

    @Test(arguments: [(1.0, 0.0, 0.0), (0.0, 1.0, 0.0), (0.0, 0.7, 0.7), (0.8, 0.0, 0.9)])
    func curveKeepsP3Colors(color: (Double, Double, Double)) {
        let base = p3Solid(color.0, color.1, color.2)
        let before = pixel(base)
        let after = pixel(graded(base) { $0.set(.toneCurve, .curve(Self.mildCurve), at: testClock.now()) })
        print("P3 \(color): base \(before) -> curved \(after); chroma \(chroma(before)) -> \(chroma(after))")
        #expect(min(before.x, before.y, before.z) < -0.01, "test color should be outside sRGB")
        #expect(chroma(after) > chroma(before) * 0.9)
        #expect(abs(oklabHue(after) - oklabHue(before)) < 4)
    }

    /// A curve that fades white to 0.95 still caps highlights above 1 (no HDR yet).
    @Test func fadedWhitePointStillCapsHighlights() {
        let fade = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 0.95)]
        let after = pixel(graded(solid(2, 2, 2)) { $0.set(.toneCurve, .curve(fade), at: testClock.now()) })
        #expect(after.x < 0.9)
    }

    /// Display P3 and sRGB share their transfer curve and white point, so grays are
    /// curved exactly as before the curve moved to P3.
    @Test(arguments: [0.002, 0.05, 0.18, 0.5, 0.9])
    func graysMatchAnSRGBCurve(level: Double) {
        let curve = CurvePoint.self
        let points = [curve.init(x: 0, y: 0.05), curve.init(x: 0.5, y: 0.6), curve.init(x: 1, y: 0.95)]
        let samples = ToneCurveSampler.sample(points, count: 256)
        let encoded = level <= 0.0031308 ? level * 12.92 : 1.055 * pow(level, 1 / 2.4) - 0.055
        let position = encoded * 255, i = min(Int(position), 254), t = position - Double(i)
        let y = Double(samples[i]) * (1 - t) + Double(samples[i + 1]) * t
        let expected = y <= 0.04045 ? y / 12.92 : pow((y + 0.055) / 1.055, 2.4)
        let p = pixel(graded(solid(level, level, level)) { $0.set(.toneCurve, .curve(points), at: testClock.now()) })
        #expect(abs(Double(p.x) - expected) < 2e-3)
        #expect(abs(p.x - p.y) < 1e-4 && abs(p.y - p.z) < 1e-4)
    }
}
