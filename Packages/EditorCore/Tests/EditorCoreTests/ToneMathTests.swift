import CoreImage
import Foundation
import Testing
@testable import EditorCore

/// The Light sliders' tone stage (`Kernels.toneSource`): brighter tones stay brighter at
/// any setting, Highlights brings back what a RAW holds past white, and lifting the
/// darkest tones doesn't multiply their color noise without limit.
@Suite struct ToneMathTests {
    /// Gray pixels whose `Y^(1/2.2)` runs from 0 to `top`, through the tone stage.
    private func ramp(_ light: [ParamKey: Double], count: Int = 400, top: Double = 1.3) -> (input: [Double], output: [Double]) {
        let v = (0..<count).map { Double($0) / Double(count - 1) * top }
        let row = v.map { value -> SIMD4<Float> in
            let y = Float(pow(value, 2.2))
            return SIMD4(y, y, y, 1)
        }
        let bounds = CGRect(x: 0, y: 0, width: count, height: 1)
        let image = CIImage(bitmapData: row.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: count * 16,
                            size: bounds.size, format: .RGBAf, colorSpace: linearSRGB)
        var recipe = Recipe()
        for (key, value) in light { recipe.setScalar(key, value, at: testClock.now()) }
        let out = pixels(GradeGraph.tone(image, recipe), rect: bounds)
        return (v, out.map { pow(Double(max($0.x, 0)), 1 / 2.2) })
    }

    static let extremes: [[ParamKey: Double]] = {
        var cases: [[ParamKey: Double]] = []
        let keys: [ParamKey] = [.contrast, .highlights, .shadows, .whites, .blacks]
        for key in keys { for value in [-100.0, 100] { cases.append([key: value]) } }
        // The pairs that used to reverse, and all at once.
        cases.append([.highlights: 100, .whites: -100])
        cases.append([.shadows: -100, .blacks: 100])
        cases.append([.contrast: 100, .highlights: -100, .shadows: -100, .whites: 100, .blacks: -100])
        cases.append([.contrast: -100, .highlights: 100, .shadows: 100, .whites: -100, .blacks: 100])
        return cases
    }()

    /// Shadows −100 used to turn linear 0.029 darker than 0.0014.
    @Test(arguments: extremes) func brighterTonesStayBrighter(_ light: [ParamKey: Double]) {
        let (input, output) = ramp(light)
        for i in 1..<output.count where output[i] > 1e-3 && output[i - 1] < 1.0 {
            #expect(output[i] >= output[i - 1] - 1e-4, "\(light) reverses at v \(input[i]): \(output[i - 1]) → \(output[i])")
        }
    }

    /// `AutoTone.toneMap` is the kernel's math, so Auto predicts what it will see.
    @Test func autoUsesTheKernelsMath() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<12 {
            var light: [ParamKey: Double] = [:]
            for key in [ParamKey.contrast, .highlights, .shadows, .whites, .blacks] {
                light[key] = Double(Int.random(in: -100...100, using: &generator))
            }
            let (input, output) = ramp(light, count: 120)
            for (v, out) in zip(input, output) {
                let cpu = AutoTone.toneOutput(v, light)
                #expect(abs(cpu - out) < 2e-3, "\(light) at v \(v): kernel \(out), AutoTone \(cpu)")
            }
        }
    }

    /// What the RAW holds past white comes into view: at −100 everything up to 1.3
    /// (in `Y^(1/2.2)`) lands below white and in order.
    @Test func highlightsBringBackWhatsPastWhite() {
        let (input, output) = ramp([.highlights: -100])
        let past = zip(input, output).filter { $0.0 >= 1.0 }
        #expect(past.allSatisfy { $0.1 < 0.95 }, "past white still clips: \(past.map(\.1).max() ?? 0)")
        #expect((past.last?.1 ?? 0) - (past.first?.1 ?? 0) > 0.08, "what's past white keeps its detail")
    }

    /// A little Highlights keeps white white, as camera looks and presets need, and
    /// leaves what's past white there.
    @Test func aLittleHighlightsKeepsWhiteWhite() {
        let (input, output) = ramp([.highlights: -20])
        let white = output[input.firstIndex { $0 >= 1.0 }!]
        #expect(white > 0.985, "white at Highlights −20: \(white)")
        let middle = output[input.firstIndex { $0 >= 0.75 }!]
        #expect(middle < 0.75 - 0.035, "the band's peak still darkens: \(middle)")
    }

    /// Lifting near-black with Blacks multiplied its color with it: on a Fujifilm RAW,
    /// deep-shadow chroma grew 36 times at +50. Past 4 times, the light comes in gray.
    @Test func liftingBlacksKeepsColorNoiseDown() {
        let dark = solid(0.004, 0.002, 0.003)
        let after = pixel(graded(dark) { $0.setScalar(.blacks, 100, at: testClock.now()) })
        let luma = SIMD3<Float>(0.2126, 0.7152, 0.0722)
        func split(_ p: SIMD4<Float>) -> (y: Float, color: Float) {
            let rgb = SIMD3(p.x, p.y, p.z), y = (rgb * luma).sum()
            let color = rgb - SIMD3(repeating: y)
            return (y, (color * color).sum().squareRoot())
        }
        let (y0, c0) = split(pixel(dark)), (y1, c1) = split(after)
        #expect(y1 / y0 > 8, "blacks lift this far: \(y1 / y0)×")
        #expect(c1 / c0 < 4.05, "color grew \(c1 / c0)×")
    }
}
