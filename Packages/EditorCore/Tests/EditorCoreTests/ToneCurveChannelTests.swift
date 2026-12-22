import CoreImage
import Foundation
import Testing
@testable import EditorCore

/// The Red, Green, Blue and Luma curves, and picking tones for them.
@Suite struct ToneCurveChannelTests {
    static let lift = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.4, y: 0.55), CurvePoint(x: 1, y: 1)]
    static let dip = [CurvePoint(x: 0, y: 0.05), CurvePoint(x: 0.6, y: 0.45), CurvePoint(x: 1, y: 0.95)]

    private func luminance(_ p: SIMD4<Float>) -> Double { 0.2126 * Double(p.x) + 0.7152 * Double(p.y) + 0.0722 * Double(p.z) }
    private func encode(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
    private func decode(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }

    @Test func rgbKeepsItsOriginalKey() {
        #expect(ParamKey.toneCurve(.rgb) == .toneCurve)
        #expect(ParamKey.toneCurve(.red).rawValue == "light.toneCurve.red")
        for channel in ToneCurveChannel.allCases { #expect(ParamCatalog.spec(for: .toneCurve(channel))?.group == .light) }
    }

    /// On a gray, each channel curve changes its own channel and leaves the others.
    @Test(arguments: [ToneCurveChannel.red, .green, .blue])
    func channelCurveChangesOnlyItsChannel(channel: ToneCurveChannel) {
        // P3 channels, which is where the curves run.
        let space = RenderContext.linearP3
        let base = solid(0.2, 0.2, 0.2)
        let after = graded(base) { $0.set(.toneCurve(channel), .curve(Self.lift), at: testClock.now()) }
        let sample = ToneCurveSample.measure(after, around: CGPoint(x: 4, y: 4), side: 4)!
        let values = [sample.red, sample.green, sample.blue]
        let index = [ToneCurveChannel.red, .green, .blue].firstIndex(of: channel)!
        for i in 0..<3 {
            let expected = i == index ? ToneCurveTable(Self.lift).value(at: encode(0.2)) : encode(0.2)
            #expect(abs(values[i] - expected) < 0.004, "\(channel) \(i) in \(space)")
        }
    }

    /// The RGB curve comes first, then the channel's.
    @Test(arguments: [0.02, 0.18, 0.5, 0.85])
    func channelCurveFollowsTheRGBCurve(level: Double) {
        let after = graded(solid(level, level, level)) {
            $0.set(.toneCurve, .curve(Self.dip), at: testClock.now())
            $0.set(.toneCurve(.blue), .curve(Self.lift), at: testClock.now())
        }
        let sample = ToneCurveSample.measure(after, around: CGPoint(x: 4, y: 4), side: 4)!
        let main = ToneCurveTable(Self.dip).value(at: encode(level))
        #expect(abs(sample.red - main) < 0.004)
        #expect(abs(sample.blue - ToneCurveTable(Self.lift).value(at: main)) < 0.004)
    }

    @Test(arguments: [0.002, 0.05, 0.18, 0.5, 0.9])
    func lumaCurveMatchesTheRGBCurveOnGrays(level: Double) {
        let rgb = pixel(graded(solid(level, level, level)) { $0.set(.toneCurve, .curve(Self.dip), at: testClock.now()) })
        let luma = pixel(graded(solid(level, level, level)) { $0.set(.toneCurve(.luma), .curve(Self.dip), at: testClock.now()) })
        #expect(abs(rgb.x - luma.x) < 2e-3)
        #expect(abs(luma.x - luma.y) < 1e-4 && abs(luma.y - luma.z) < 1e-4)
    }

    /// The point of the luma curve: brightness follows the curve, hue and saturation
    /// (the ratios between channels) stay, where the RGB curve shifts them.
    @Test func lumaCurveKeepsHueAndSaturation() {
        let base = solid(0.3, 0.15, 0.08)
        let before = pixel(base)
        let after = pixel(graded(base) { $0.set(.toneCurve(.luma), .curve(Self.lift), at: testClock.now()) })
        let expected = decode(ToneCurveTable(Self.lift).value(at: encode(luminance(before))))
        #expect(abs(luminance(after) - expected) < 2e-3)
        #expect(abs(after.x / after.y - before.x / before.y) < 0.02)
        #expect(abs(after.z / after.y - before.z / before.y) < 0.02)
        let rgb = pixel(graded(base) { $0.set(.toneCurve, .curve(Self.lift), at: testClock.now()) })
        #expect(abs(rgb.x / rgb.y - before.x / before.y) > 0.1, "an RGB curve does change saturation")
    }

    /// A saturated color can't get much brighter: it loses saturation, not its hue or
    /// the brightness asked for, and stays inside P3.
    @Test func lumaCurveFitsBrightColorsIntoP3() {
        let push = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.85), CurvePoint(x: 1, y: 1)]
        let base = solid(0.05, 0.1, 0.9)
        let before = pixel(base)
        let after = pixel(graded(base) { $0.set(.toneCurve(.luma), .curve(push), at: testClock.now()) })
        #expect(max(after.x, after.y, after.z) < 1.05)
        #expect(abs(luminance(after) - decode(ToneCurveTable(push).value(at: encode(luminance(before))))) < 0.01)
        #expect(after.z > after.y && after.y > after.x, "still blue")
    }

    /// Changing only the shadows leaves highlights past white alone.
    @Test func lumaCurveKeepsHighlightsItDoesNotTouch() {
        let shadows = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.2, y: 0.3), CurvePoint(x: 0.6, y: 0.6), CurvePoint(x: 1, y: 1)]
        let base = solid(1.8, 1.3, 0.9)
        let before = pixel(base)
        let after = pixel(graded(base) { $0.set(.toneCurve(.luma), .curve(shadows), at: testClock.now()) })
        for i in 0..<3 { #expect(abs(after[i] - before[i]) < 0.01) }
    }

    /// Dark gradients stay smooth and in order under a strong lift: no banding, no NaN.
    @Test func lumaCurveIsSmoothInTheShadows() {
        let lifted = [CurvePoint(x: 0, y: 0.15), CurvePoint(x: 0.3, y: 0.45), CurvePoint(x: 1, y: 1)]
        var previous: Float = -1
        for step in 0...40 {
            let v = Double(step) / 40 * 0.02
            let p = pixel(graded(solid(v, v * 0.8, v * 0.6)) { $0.set(.toneCurve(.luma), .curve(lifted), at: testClock.now()) })
            #expect(p.x.isFinite && p.y.isFinite && p.z.isFinite)
            #expect(p.y >= previous - 1e-4)
            if step > 1 { #expect(p.y - previous < 0.02) }
            previous = p.y
        }
    }

    // MARK: Picking tones

    /// The tone a pick reports is where the color really enters each curve: a point there
    /// moves exactly that color.
    @Test func pickedToneMatchesTheRender() {
        var recipe = Recipe()
        recipe.setScalar(.exposure, 0.5, at: testClock.now())
        recipe.set(.toneCurve, .curve(Self.dip), at: testClock.now())
        recipe.set(.toneCurve(.green), .curve(Self.lift), at: testClock.now())
        let base = solid(0.3, 0.2, 0.1), inputs = GradeInputs(defaults: .generic)
        let sample = ToneCurveSample.measure(GradeGraph.toneCurveInput(recipe, base: base, inputs: inputs), around: CGPoint(x: 4, y: 4), side: 5)!
        // Everything before luma, rendered, has the brightness luma's input says.
        let rendered = pixel(GradeGraph.apply(recipe, to: base, inputs: inputs))
        #expect(abs(sample.input(to: .luma, in: recipe) - encode(luminance(rendered))) < 0.006)
        let green = ToneCurveSample.measure(GradeGraph.apply(recipe, to: base, inputs: inputs), around: CGPoint(x: 4, y: 4), side: 5)!.green
        #expect(abs(ToneCurveTable(Self.lift).value(at: sample.input(to: .green, in: recipe)) - green) < 0.006)
    }

    @Test func pickingOutsideThePhotoFindsNothing() {
        #expect(ToneCurveSample.measure(solid(0.5, 0.5, 0.5), around: CGPoint(x: 40, y: 4), side: 5) == nil)
        let corner = ToneCurveSample.measure(solid(0.5, 0.5, 0.5), around: CGPoint(x: 0, y: 0), side: 5)
        #expect(abs((corner?.red ?? 0) - encode(0.5)) < 0.01, "at the edge it uses what's inside")
    }

    @Test func aPickReusesANearbyPoint() {
        #expect(ToneCurveEdit.point(forInput: 0.41, in: Self.lift) == 1)
        #expect(ToneCurveEdit.point(forInput: 0.3, in: Self.lift) == nil)
        #expect(ToneCurveEdit.point(forInput: 0.995, in: Self.lift) == 2, "near an end, the end")
    }

    // MARK: Lightroom presets

    @Test func importsLightroomChannelCurves() throws {
        func curve(_ name: String, _ points: [String]) -> String {
            "<crs:\(name)><rdf:Seq>\(points.map { "<rdf:li>\($0)</rdf:li>" }.joined())</rdf:Seq></crs:\(name)>"
        }
        let xmp = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/" crs:Contrast2012="+10">\
        \(curve("ToneCurvePV2012", ["0, 0", "255, 255"]))\
        \(curve("ToneCurvePV2012Red", ["0, 0", "64, 51", "255, 255"]))\
        \(curve("ToneCurvePV2012Green", ["0, 0", "255, 255"]))\
        \(curve("ToneCurvePV2012Blue", ["0, 51", "255, 204"]))\
        </rdf:Description></rdf:RDF></x:xmpmeta>
        """
        let result = try XMPImporter.importPreset(from: Data(xmp.utf8), fallbackName: "x")
        let params = result.preset.params
        #expect(params[.toneCurve] == nil)
        #expect(params[.toneCurve(.green)] == nil, "a straight line is no curve")
        #expect(params[.toneCurve(.blue)] == .curve([CurvePoint(x: 0, y: 0.2), CurvePoint(x: 1, y: 0.8)]))
        guard case .curve(let red)? = params[.toneCurve(.red)] else { Issue.record("no red curve"); return }
        #expect(red.count == 3 && abs(red[1].y - 0.2) < 1e-9)
        #expect(result.unmapped.isEmpty)
    }
}
