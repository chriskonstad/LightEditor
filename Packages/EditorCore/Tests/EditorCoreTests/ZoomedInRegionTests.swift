import CoreImage
import Testing
@testable import EditorCore

/// Zoomed in on a big photo, the preview grades the full-resolution frame and draws a
/// screen's worth of it. Every stage must read about what's on screen: one that reads
/// the whole frame makes Core Image render all of it at full resolution for every
/// frame, which ended the app on an iPhone (two masks with Dehaze on a 61 MP photo).
@Suite struct ZoomedInRegionTests {
    /// An A7R V frame, and the 2560 px decode that stands in as the presence guide.
    static let frame = CGRect(x: 0, y: 0, width: 6336, height: 9504)
    static let base = CIImage(color: CIColor(red: 0.4, green: 0.35, blue: 0.3)).cropped(to: frame)
    static let guide = CIImage(color: CIColor(red: 0.4, green: 0.35, blue: 0.3)).cropped(to: CGRect(x: 0, y: 0, width: 1707, height: 2560))
    /// An iPhone screen at 100%, in the middle of the frame.
    static let screen = CGRect(x: 2565, y: 3441, width: 1206, height: 2622)
    static let stamp = HLCStamp(millis: 1, node: "test")

    static func inputs() -> GradeInputs {
        var inputs = GradeInputs(defaults: PhotoDefaults())
        inputs.presenceGuide = guide
        return inputs
    }

    /// How much of the frame the screen reads, as a multiple of the screen's own area.
    static func readFactor(_ recipe: Recipe) -> Double {
        let graded = GradeGraph.apply(recipe, to: base, inputs: inputs())
        let read = graded.regionOfInterest(for: base, in: screen).intersection(frame)
        return Double(read.width * read.height) / Double(screen.width * screen.height)
    }

    static func twoLinearMasks(_ adjustments: [ParamKey: Double]) -> Recipe {
        var recipe = Recipe()
        for (index, (from, to)) in [(0.0, 0.5), (1.0, 0.6)].enumerated() {
            let shape = MaskShape.linear(start: NormalizedPoint(x: 0.5, y: from), end: NormalizedPoint(x: 0.5, y: to))
            recipe.setMask(MaskLayer(name: "Linear \(index)", order: Double(index + 1), components: [MaskComponent(shape: shape)],
                                     adjustments: adjustments), at: stamp)
        }
        return recipe
    }

    static func spots(_ kind: RetouchSpot.Kind, at points: [NormalizedPoint]) -> Recipe {
        var recipe = Recipe()
        for (index, point) in points.enumerated() {
            recipe.setRetouch(RetouchSpot(order: Double(index + 1), kind: kind,
                                          strokes: [BrushStroke(points: [point], radius: 0.02, feather: 0.35)],
                                          sourceOffset: NormalizedPoint(x: 0.05, y: 0.02)), at: stamp)
        }
        return recipe
    }

    @Test(arguments: [ParamKey.clarity, .dehaze])
    func maskedPresenceReadsOnlyTheScreen(_ key: ParamKey) {
        let factor = Self.readFactor(Self.twoLinearMasks([.exposure: -0.5, key: 20]))
        #expect(factor < 1.2, "a mask's \(key.rawValue) reads \(factor)× the screen")
    }

    /// Full-size saves decode the guide for a mask's clarity or dehaze too, else they
    /// blur and measure the haze at full resolution.
    @Test func savesDecodeTheGuideForMaskedPresence() {
        #expect(!Exporter.usesPresenceGuide(Self.twoLinearMasks([.exposure: -0.5, .texture: 20])))
        #expect(Exporter.usesPresenceGuide(Self.twoLinearMasks([.exposure: -0.5, .clarity: 20])))
        #expect(Exporter.usesPresenceGuide(Self.twoLinearMasks([.dehaze: -10])))
    }

    @Test func globalPresenceReadsOnlyTheScreen() {
        var recipe = Recipe()
        recipe.setScalar(.clarity, 20, at: Self.stamp)
        recipe.setScalar(.dehaze, 20, at: Self.stamp)
        #expect(Self.readFactor(recipe) < 1.2)
    }

    /// Spots off screen add nothing to what it reads.
    @Test(arguments: [RetouchSpot.Kind.heal, .clone])
    func spotsOffScreenReadNothingMore(_ kind: RetouchSpot.Kind) {
        let corners = [NormalizedPoint(x: 0.08, y: 0.06), NormalizedPoint(x: 0.9, y: 0.07), NormalizedPoint(x: 0.1, y: 0.92)]
        let graded = GradeGraph.apply(Self.spots(kind, at: corners), to: Self.base, inputs: Self.inputs())
        let read = graded.regionOfInterest(for: Self.base, in: Self.screen)
        #expect(read.insetBy(dx: 1, dy: 1).width <= Self.screen.width && read.insetBy(dx: 1, dy: 1).height <= Self.screen.height,
                "\(kind) spots off screen read \(read)")
    }

    /// Spots on screen read around themselves (a heal blurs about as far as its brush
    /// reaches, and copies from its source), not the whole frame, 19 screens' worth.
    @Test(arguments: [RetouchSpot.Kind.heal, .clone])
    func spotsOnScreenReadAroundThemselves(_ kind: RetouchSpot.Kind) {
        let middle = (0..<3).map { NormalizedPoint(x: 0.45 + 0.05 * Double($0), y: 0.5) }
        let factor = Self.readFactor(Self.spots(kind, at: middle))
        #expect(factor < 4, "\(kind) spots on screen read \(factor)× the screen")
    }

    /// Back at Fit from 100%, the preview needs about a screen's worth of pixels. The
    /// frame last drawn is the full-resolution one, and taking the scale from the zoom
    /// being left asked for all 9504 px, so the first frame at Fit graded the whole
    /// 61 MP photo: 6 GB on an iPhone 16 Pro with bloom, softness and clarity on.
    @Test func fitNeedsAboutTheScreen() throws {
        let drawable = CGSize(width: 1206, height: 2622)
        let zoomedIn = Self.frame.size
        let fit = try #require(PreviewZoom.fit.neededLongEdge(original: 9504, shown: zoomedIn, sourceLongEdge: 9504, drawableSize: drawable))
        #expect(fit <= 2622, "Fit asks for \(fit) px")
        #expect(abs(fit - 1206.0 / 6336 * 9504) < 1)
        #expect(PreviewZoom.actual(scale: 1).neededLongEdge(original: 9504, shown: zoomedIn, sourceLongEdge: 9504, drawableSize: drawable) == 9504)
        #expect(PreviewZoom.fit.neededLongEdge(original: 9504, shown: nil, sourceLongEdge: 2560, drawableSize: drawable) == 2622)
        #expect(PreviewZoom.fit.neededLongEdge(original: 9504, shown: zoomedIn, sourceLongEdge: 9504, drawableSize: .zero) == nil)
    }

    /// The canvas flags frames over `overdrawLimit`: the editor's own size steps stay
    /// well under it, and the full-resolution frame drawn at Fit is far over.
    @Test func overdrawLimitSeparatesTheSizeStepsFromFullResolutionAtFit() {
        let drawable = CGSize(width: 1206, height: 2622)
        func atFit(_ size: CGSize) -> Double {
            let scale = PreviewRenderer.fitScale(for: size, drawableSize: drawable)
            return PreviewRenderer.overdraw(imageSize: size, in: CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
        }
        #expect(atFit(Self.frame.size) > 3 * PreviewRenderer.overdrawLimit)
        #expect(atFit(Self.guide.extent.size) < 4)
        // Full resolution from the zoom where the half level ends (52.5%).
        let pastHalf = CGRect(x: 0, y: 0, width: Self.frame.width * 0.525, height: Self.frame.height * 0.525)
        #expect(PreviewRenderer.overdraw(imageSize: Self.frame.size, in: pastHalf) < 4)
    }

    /// Only frames that read enough to matter count: the whole 2560 px decode graded
    /// for an iPhone SE's canvas does (12×, 4.4 million pixels), the 1280 px copy drawn
    /// while the keyboard squeezes the canvas doesn't (14×, 1.1 million).
    @Test func smallSourcesAreNeverOverdrawn() {
        func atFit(_ size: CGSize, _ drawable: CGSize) -> Double? {
            let scale = PreviewRenderer.fitScale(for: size, drawableSize: drawable)
            let shown = CGSize(width: size.width * scale, height: size.height * scale)
            let rect = CGRect(x: (drawable.width - shown.width) / 2, y: (drawable.height - shown.height) / 2, width: shown.width, height: shown.height)
            return PreviewRenderer.overdrawn(imageSize: size, in: rect, drawableSize: drawable)
        }
        let canvas = CGSize(width: 750, height: 900), squeezed = CGSize(width: 750, height: 228)
        #expect(atFit(CGSize(width: 2560, height: 1707), canvas) != nil)
        #expect(atFit(CGSize(width: 1280, height: 853), squeezed) == nil)
        #expect(atFit(CGSize(width: 640, height: 427), squeezed) == nil)
        #expect(atFit(Self.frame.size, CGSize(width: 1206, height: 2622)) != nil)
        // Zoomed in, only what's on screen is read.
        let zoomed = CGRect(x: -Self.frame.width / 2, y: -Self.frame.height / 2, width: Self.frame.width, height: Self.frame.height)
        #expect(PreviewRenderer.overdrawn(imageSize: Self.frame.size, in: zoomed, drawableSize: CGSize(width: 1206, height: 2622)) == nil)
    }

    /// A spot's area holds every pixel its mask touches.
    @Test func spotAreaHoldsItsMask() throws {
        let extent = CGRect(x: 0, y: 0, width: 600, height: 400)
        let spot = RetouchSpot(order: 1, kind: .heal, strokes: [
            BrushStroke(points: [NormalizedPoint(x: 0.3, y: 0.4), NormalizedPoint(x: 0.5, y: 0.45)], radius: 0.05, feather: 0.5),
        ], sourceOffset: NormalizedPoint(x: 0.1, y: 0))
        let area = RetouchRenderer.area(spot, extent: extent)
        let mask = RetouchRenderer.spotMask(spot, extent: extent)
        var pixels = [UInt8](repeating: 0, count: 600 * 400)
        RenderContext.shared.render(mask, toBitmap: &pixels, rowBytes: 600, bounds: extent, format: .L8, colorSpace: nil)
        // Rows run top down in the bitmap; Core Image's y runs bottom up.
        var outside = 0
        for row in 0..<400 {
            for column in 0..<600 where pixels[row * 600 + column] > 0 {
                if !area.contains(CGPoint(x: Double(column) + 0.5, y: 399.5 - Double(row))) { outside += 1 }
            }
        }
        #expect(outside == 0)
        #expect(area.width < 200 && area.height < 200)
    }
}
