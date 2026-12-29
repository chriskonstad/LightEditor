import CoreImage
import Foundation
import Testing
@testable import EditorCore

/// Bloom and halation (`Glow`).
@Suite struct GlowTests {
    /// A dark frame with a bright square in the middle.
    static func lamp(size: CGFloat = 400, lamp: CGFloat = 40, dark: Double = 0.02, light: (Double, Double, Double) = (1, 1, 1)) -> CIImage {
        let frame = CGRect(x: 0, y: 0, width: size, height: size)
        let square = CGRect(x: (size - lamp) / 2, y: (size - lamp) / 2, width: lamp, height: lamp)
        return solid(light.0, light.1, light.2, size: size).cropped(to: square)
            .composited(over: solid(dark, dark, dark, size: size))
            .cropped(to: frame)
    }

    func render(_ base: CIImage, _ values: [ParamKey: Double], guide: CIImage? = nil) -> CIImage {
        var recipe = Recipe()
        for (key, value) in values { recipe.setScalar(key, value, at: testClock.now()) }
        var inputs = GradeInputs(defaults: .generic)
        inputs.presenceGuide = guide
        return GradeGraph.apply(recipe, to: base, inputs: inputs)
    }

    func mean(_ image: CIImage) -> SIMD4<Float> {
        let values = pixels(image)
        return values.reduce(.zero, +) / Float(values.count)
    }

    @Test func offUnlessAnAmountIsSet() {
        var recipe = Recipe()
        recipe.setScalar(.bloomSize, 80, at: testClock.now())
        recipe.setScalar(.halationSize, 80, at: testClock.now())
        recipe.setScalar(.bloomThreshold, 10, at: testClock.now())
        #expect(!Glow.isActive(recipe))
        recipe.setScalar(.halationAmount, 1, at: testClock.now())
        #expect(Glow.isActive(recipe))
    }

    /// A flat field has nothing to glow into: bloom gives back what scatters out, and
    /// halation lands only around light. This also checks that the highlight
    /// expansion and compression are exact inverses, past white too. Past white the
    /// glow carries light nine times brighter than white through the chain's half-
    /// float levels, which Core Image rounds toward zero: within 0.5% there.
    @Test(arguments: [0.02, 0.3, 0.55, 0.8, 1.0, 1.4])
    func flatAreasAreUnchanged(value: Double) {
        let base = solid(value, value * 0.9, value * 0.7, size: 64)
        let output = pixel(render(base, [.bloomAmount: 100, .bloomThreshold: 0, .halationAmount: 100]), x: 32, y: 32)
        let tolerance = Float(value > 1 ? 5e-3 * value : 2e-3)
        #expect(abs(output.x - Float(value)) < tolerance)
        #expect(abs(output.y - Float(value * 0.9)) < tolerance)
        #expect(abs(output.z - Float(value * 0.7)) < tolerance)
    }

    @Test func halationIsARedOrangeHaloAroundLight() {
        let base = Self.lamp()
        let output = render(base, [.halationAmount: 60])
        let near = pixel(output, x: 225, y: 200)   // 5 px outside the light
        #expect(near.x > 0.1, "a clear halo next to the light")
        #expect(near.x > near.y * 1.5 && near.y > near.z, "red, then green, then blue: \(near)")
        let far = pixel(output, x: 2, y: 2)
        #expect(abs(far.x - 0.02) < 0.01, "it fades away from the light")
        #expect(pixel(output, x: 200, y: 200).x > 0.99 && pixel(output, x: 200, y: 200).z > 0.97, "the light stays white")
    }

    @Test func halationReachesFurtherWithSize() {
        let base = Self.lamp()
        // 20 px out: three fall-off lengths of the large halo, twenty of the small one.
        let small = pixel(render(base, [.halationAmount: 60, .halationSize: 20]), x: 240, y: 200).x
        let large = pixel(render(base, [.halationAmount: 60, .halationSize: 90]), x: 240, y: 200).x
        #expect(large > small + 0.05)
    }

    /// A bright area next to a dark one: the halo falls on the dark side, and the
    /// bright side keeps its color instead of turning pink.
    @Test func halationLeavesBrightAreasTheirColor() {
        let base = edgeImage(width: 400, height: 40, dark: 0.02, bright: 0.9)
        let output = render(base, [.halationAmount: 100])
        let bright = pixel(output, x: 210, y: 20)
        #expect(abs(bright.x - bright.z) < 0.01, "bright side stays neutral: \(bright)")
        let dark = pixel(output, x: 195, y: 20)   // two fall-off lengths out
        #expect(dark.x > 0.1 && dark.x > dark.z * 2, "a red halo on the dark side: \(dark)")
    }

    /// A blue light hardly reaches the film's base, so it hardly halates.
    @Test func blueLightBarelyHalates() {
        let white = pixel(render(Self.lamp(), [.halationAmount: 60]), x: 225, y: 200).x
        let blue = pixel(render(Self.lamp(light: (0.1, 0.2, 1)), [.halationAmount: 60]), x: 225, y: 200).x
        #expect(blue - 0.02 < (white - 0.02) * 0.3)
    }

    @Test func bloomMovesLightRatherThanAddingIt() {
        // Below the highlight knee nothing is expanded, so light is conserved exactly.
        let base = Self.lamp(dark: 0.05, light: (0.45, 0.4, 0.35))
        let output = render(base, [.bloomAmount: 100, .bloomThreshold: 0])
        let before = mean(base), after = mean(output)
        for channel in 0..<3 {
            #expect(abs(after[channel] - before[channel]) < before[channel] * 0.01, "channel \(channel): \(before) → \(after)")
        }
        // The square spans 180...220.
        #expect(pixel(output, x: 222, y: 200).x > 0.06, "light spreads into the dark around it")
        #expect(pixel(output, x: 200, y: 200).x < 0.45, "and leaves the bright square")
    }

    @Test func bloomTakesTheLightsColorAndKeepsItBright() {
        let output = render(Self.lamp(light: (1, 0.3, 0.1)), [.bloomAmount: 80])
        let glow = pixel(output, x: 222, y: 200)
        #expect(glow.x > 0.06 && glow.x > glow.y * 1.5 && glow.y > glow.z)
        let center = pixel(output, x: 200, y: 200)
        #expect(center.x > 0.98, "a clipped light stays clipped: \(center)")
    }

    @Test func thresholdKeepsMidtonesFromBlooming() {
        let base = Self.lamp(light: (0.2, 0.2, 0.2))
        let high = pixel(render(base, [.bloomAmount: 100, .bloomThreshold: 100]), x: 222, y: 200).x
        let low = pixel(render(base, [.bloomAmount: 100, .bloomThreshold: 0]), x: 222, y: 200).x
        #expect(abs(high - 0.02) < 2e-3)
        #expect(low > 0.025)
    }

    /// Radii are fractions of the frame, so a preview and a full-size export match.
    @Test func previewAndFullSizeMatch() {
        let values: [ParamKey: Double] = [.bloomAmount: 60, .halationAmount: 60]
        let small = render(Self.lamp(size: 400, lamp: 40), values)
        let large = render(Self.lamp(size: 1200, lamp: 120), values)
            .transformed(by: CGAffineTransform(scaleX: 1.0 / 3, y: 1.0 / 3))
        for x in [222.0, 235, 260, 300] {
            let a = pixel(small, x: x, y: 200), b = pixel(large, x: x, y: 200)
            #expect(abs(a.x - b.x) < 0.02 && abs(a.y - b.y) < 0.02, "at \(x): \(a) vs \(b)")
        }
    }

    /// Past `Glow.maxSourceLongEdge` the blurs come from the graded presence guide,
    /// as for zoomed-in tiles and full-size exports, and look the same.
    @Test func guideMatchesBlurringThePhoto() {
        let size: CGFloat = 3600
        let base = Self.lamp(size: size, lamp: 360)
        let guide = base.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
        let values: [ParamKey: Double] = [.bloomAmount: 60, .halationAmount: 60, .exposure: -0.3]
        let direct = render(base, values)
        let guided = render(base, values, guide: guide)
        for x in [1990.0, 2050, 2200, 2600] {
            let a = pixel(direct, x: x, y: size / 2), b = pixel(guided, x: x, y: size / 2)
            #expect(abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01, "at \(x): \(a) vs \(b)")
        }
    }

    /// A preview smaller than the copy an export takes its glow from glows as the export
    /// does once given that copy (`GradeInputs.glowGuide`): its own pixels average a small
    /// light with the dark around it, so 2-pixel lights glowed a twentieth as much.
    @Test(arguments: [ParamKey.bloomAmount, .halationAmount]) func smallPreviewGlowsLikeTheExport(_ glow: ParamKey) {
        let size = 2560, step = 64
        var pixels = [SIMD4<Float>](repeating: SIMD4(0.01, 0.01, 0.01, 1), count: size * size)
        for y in stride(from: step / 2, to: size, by: step) {
            for x in stride(from: step / 2, to: size, by: step) {
                for dy in 0..<2 { for dx in 0..<2 { pixels[(y + dy) * size + x + dx] = SIMD4(1, 0.95, 0.85, 1) } }
            }
        }
        let full = CIImage(bitmapData: pixels.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: size * 16,
                           size: CGSize(width: size, height: size), format: .RGBAf, colorSpace: linearSRGB)
        let half = full.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: 0.5, kCIInputAspectRatioKey: 1])
        var recipe = Recipe()
        recipe.setScalar(glow, 80, at: testClock.now())
        if glow == .bloomAmount { recipe.setScalar(.bloomThreshold, 50, at: testClock.now()) }
        /// The light between the lamps, where only the glow reaches.
        func between(_ image: CIImage, scale: Int) -> Float {
            let values = EditorCoreTests.pixels(image)
            let side = size / scale, s = step / scale
            var sum: Float = 0, count = 0
            for y in 0..<side { for x in 0..<side {
                let (u, v) = ((x * scale) % step, (y * scale) % step)
                guard abs(u - step / 2) > 6, abs(v - step / 2) > 6, abs(u - step / 2) < step / 2 - 2 || s < 0 else { continue }
                sum += values[y * side + x].x - 0.01
                count += 1
            } }
            return sum / Float(count)
        }
        let export = GradeGraph.apply(recipe, to: full, inputs: GradeInputs(defaults: .generic))
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: 0.5, kCIInputAspectRatioKey: 1])
        var inputs = GradeInputs(defaults: .generic)
        let alone = GradeGraph.apply(recipe, to: half, inputs: inputs)
        inputs.glowGuide = full
        let guided = GradeGraph.apply(recipe, to: half, inputs: inputs)
        let target = between(export.cropped(to: half.extent), scale: 2)
        let a = between(alone, scale: 2), b = between(guided, scale: 2)
        #expect(target > 1e-4)
        #expect(abs(b / target - 1) < 0.15, "\(glow.rawValue): export \(target), preview with the guide \(b), without \(a)")
    }

    /// Every step of a glow's chain keeps all of a light's energy, wherever it falls,
    /// or a small light would glow or not depending on where it fell. At 2048 the
    /// light the chain starts from is half the size, at 1024 full size.
    @Test(arguments: [(0, 0, 1024), (3, 5, 1024), (0, 0, 2048), (1, 0, 2048), (3, 5, 2048), (6, 2, 2048)])
    func chainKeepsASmallLightsLight(dx: Int, dy: Int, size: Int) {
        let size = CGFloat(size)
        let dot = solid(1, 1, 1, size: 1).transformed(by: CGAffineTransform(translationX: size / 2 - 12 + CGFloat(dx), y: size / 2 - 12 + CGFloat(dy)))
        let base = dot.composited(over: solid(0, 0, 0, size: size)).cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
        let light = Glow.Light(of: base, bloomThreshold: 0, halationThreshold: Glow.halationThreshold)
        #expect(light.factor == (size >= Glow.Light.halfSizeFrom ? 2 : 1))
        let chain = Glow.Chain(width: 40, levelsBelow: 4, levelsAbove: 0, source: CGSize(width: size, height: size), minStep: light.factor)
        #expect(chain.step != chain.step.rounded(), "a step that isn't a whole number of pixels: \(chain.step)")
        // Some of the light on every level.
        var weights = chain.noWeights
        for level in 1...chain.sizes.count { chain.add(1 / Double(chain.sizes.count), at: level, to: &weights, channels: [0]) }
        let glow = chain.glow(of: light, halation: false, weights: weights)
        #expect(glow.light.extent.size == chain.sizes[0] && glow.pixel == chain.step)
        let kept = pixels(glow.light).reduce(Float(0)) { $0 + $1.x } * Float(glow.pixel * glow.pixel)
        let expected = Float(0.5 + 0.12 * (exp(0.5 / 0.12) - 1))   // white, expanded
        #expect(abs(kept / expected - 1) < 0.005, "kept \(kept) of \(expected)")
    }

    /// Each chain is sized so the width asked for falls right on a level, for every
    /// size from a thumbnail's to the widest glow's, with two levels below it unless
    /// that would make its first level finer than the light it starts from.
    @Test(arguments: [0.6, 1.5, 4, 9.5, 20, 41, 90, 250], [1.0, 2.0])
    func chainLandsTheWidthOnALevel(width: Double, minStep: Double) {
        let chain = Glow.Chain(width: width, levelsBelow: 2, levelsAbove: 2, source: CGSize(width: 2560, height: 1707), minStep: minStep)
        #expect(chain.sizes.count == chain.anchor + 2 && chain.step >= minStep && chain.step <= 4.5)
        if width / Glow.Chain.levelSigma(1) >= minStep {
            #expect(abs(Glow.Chain.levelSigma(chain.anchor) * chain.step / width - 1) < 1e-9)
            #expect(chain.anchor >= 3 || width / Glow.Chain.levelSigma(chain.anchor + 1) < minStep, "anchor \(chain.anchor) for \(width)")
        }
        // A first step of 2–4 pixels, unless the finer blurs need a finer first level.
        #expect(chain.anchor > 3 ? (1.9...4.3).contains(chain.step) : chain.step <= 4.3, "step \(chain.step) for \(width)")
    }

    /// The glow around a small light is round, not square: as bright along the
    /// diagonals as along the axes, at the preview's size.
    @Test func glowIsRound() {
        let size: CGFloat = 2560, c: CGFloat = 1280
        let dot = solid(40, 40, 40, size: 3).transformed(by: CGAffineTransform(translationX: c - 1, y: c - 1))
        let base = dot.composited(over: solid(0.01, 0.01, 0.01, size: size)).cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
        for values: [ParamKey: Double] in [[.bloomAmount: 100, .bloomThreshold: 0], [.halationAmount: 100]] {
            let output = render(base, values)
            // The glow at whole pixels along the diagonal, and along the axis at the
            // same distance, between two pixels.
            func glow(_ dx: CGFloat, _ dy: CGFloat) -> Float { pixel(output, x: c + 0.5 + dx, y: c + 0.5 + dy).x - 0.01 }
            for d: CGFloat in [6, 11, 23, 45] {
                let r = d * 2.squareRoot()
                let t = Float(r - r.rounded(.down))
                let axis = glow(r.rounded(.down), 0) * (1 - t) + glow(r.rounded(.down) + 1, 0) * t
                let diagonal = glow(d, d)
                #expect(abs(diagonal / axis - 1) < 0.1, "\(values.keys.map(\.rawValue)) at \(Int(r)) px: axis \(axis), diagonal \(diagonal)")
            }
        }
    }

    @Test func clearStaysClear() {
        let frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        let base = Self.lamp(size: 100, lamp: 20).composited(over: CIImage(color: .clear).cropped(to: frame))
        var recipe = Recipe()
        recipe.setScalar(.bloomAmount, 100, at: testClock.now())
        recipe.setScalar(.halationAmount, 100, at: testClock.now())
        let output = Glow.apply(recipe, to: base)
        #expect(pixel(output, x: 150, y: 150).w == 0)
    }

    @Test func slidersAreEffects() {
        for key in [ParamKey.bloomAmount, .bloomSize, .bloomThreshold, .halationAmount, .halationSize] {
            let spec = ParamCatalog.spec(for: key)
            #expect(spec?.group == .effects && spec?.stage == .grade && spec?.range == 0...100, "\(key)")
        }
        #expect(ParamCatalog.spec(for: .bloomAmount)?.fixedDefault == 0)
        #expect(ParamCatalog.spec(for: .halationAmount)?.fixedDefault == 0)
    }

    /// The glows' weights carry all the light that glows.
    @Test func glowWeightsSumToOne() {
        #expect(abs(Glow.halationWeights.reduce(0, +) - 1) < 1e-9)
        #expect(Glow.halationWeights.count == Glow.halationLevels.count)
        #expect(abs(Glow.bloomWeights.reduce(0, +) - 1) < 1e-9)
    }
}
