import CoreImage
import Testing
@testable import EditorCore

/// Every preview frame reads about what it shows, whatever the edit: the memory a
/// frame takes grows with the pixels it reads. An edit with every stage on is drawn
/// the way the canvas draws it, at Fit from the preview decode and zoomed in on a
/// 61 MP frame, and the pixels Core Image reads from the source are counted
/// (`regionOfInterest`). Masked dehaze, heal spots and zooming out to Fit once read
/// 15× to 27× what they showed and ended the app on an iPhone; a new stage that reads
/// far beyond its output fails here first.
@Suite struct PreviewReadTests {
    static let stamp = HLCStamp(millis: 1, node: "test")
    /// An iPhone 16 Pro's canvas, in pixels.
    static let drawable = CGSize(width: 1206, height: 2622)

    /// Every grade and finishing setting on (at 30% of its range), curves and color
    /// wheels, four kinds of mask with local clarity and dehaze, three heal spots and a
    /// clone in the middle, a straightened crop and a border.
    static func everything() -> Recipe {
        var recipe = Recipe()
        for spec in ParamCatalog.all where spec.stage == .grade || spec.stage == .finishing {
            switch spec.kind {
            case .scalar(let range, let fixed):
                let start = fixed ?? (range.lowerBound + range.upperBound) / 2
                recipe.setScalar(spec.key, start + (range.upperBound - start) * 0.3, at: stamp)
            case .point:
                recipe.set(spec.key, .point(x: 0.2, y: -0.1), at: stamp)
            case .curve:
                recipe.set(spec.key, .curve([CurvePoint(x: 0, y: 0.05), CurvePoint(x: 0.5, y: 0.6), CurvePoint(x: 1, y: 0.95)]), at: stamp)
            default:
                break
            }
        }
        recipe.set(.crop, .crop(CropGeometry(rect: NormalizedRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9), angle: 2)), at: stamp)
        let shapes: [MaskShape] = [
            .linear(start: NormalizedPoint(x: 0.5, y: 0), end: NormalizedPoint(x: 0.5, y: 0.5)),
            .radial(center: NormalizedPoint(x: 0.5, y: 0.5), radiusX: 0.3, radiusY: 0.2, angle: 0, feather: 0.5),
            .brush(strokes: [BrushStroke(points: [NormalizedPoint(x: 0.4, y: 0.5), NormalizedPoint(x: 0.6, y: 0.5)], radius: 0.05, feather: 0.5)]),
            .luminance(low: 0.2, high: 0.8, feather: 0.2),
        ]
        for (index, shape) in shapes.enumerated() {
            recipe.setMask(MaskLayer(name: "Mask \(index)", order: Double(index + 1), components: [MaskComponent(shape: shape)],
                                     adjustments: [.exposure: -0.3, .clarity: 20, .dehaze: 15, .texture: 10]), at: stamp)
        }
        for index in 0..<4 {
            recipe.setRetouch(RetouchSpot(order: Double(index + 1), kind: index == 3 ? .clone : .heal,
                                          strokes: [BrushStroke(points: [NormalizedPoint(x: 0.45 + 0.04 * Double(index), y: 0.5)], radius: 0.02, feather: 0.35)],
                                          sourceOffset: NormalizedPoint(x: 0.05, y: 0.02)), at: stamp)
        }
        return recipe
    }

    static func flat(_ size: CGSize) -> CIImage {
        CIImage(color: CIColor(red: 0.4, green: 0.35, blue: 0.3)).cropped(to: CGRect(origin: .zero, size: size))
    }

    /// Source pixels read for each canvas pixel drawn, drawing `source` graded with
    /// `recipe` at `scale` (Fit when nil), centered.
    static func readFactor(_ recipe: Recipe, source: CIImage, guide: CIImage?, scale: CGFloat?) -> Double {
        var inputs = GradeInputs(defaults: PhotoDefaults())
        inputs.presenceGuide = guide
        let graded = GradeGraph.apply(recipe, to: source, inputs: inputs)
        let size = graded.extent.size
        let s = scale ?? PreviewRenderer.fitScale(for: size, drawableSize: drawable)
        let placed = CGSize(width: size.width * s, height: size.height * s)
        let rect = CGRect(x: (drawable.width - placed.width) / 2, y: (drawable.height - placed.height) / 2, width: placed.width, height: placed.height)
        let frame = PreviewRenderer.frame(image: graded, before: nil, split: nil, in: rect, drawableSize: drawable,
                                          background: CIColor(red: 0.1, green: 0.1, blue: 0.1))
        let bounds = CGRect(origin: .zero, size: drawable)
        let read = frame.regionOfInterest(for: source, in: bounds).intersection(source.extent)
        let shown = rect.intersection(bounds)
        guard !read.isNull, !shown.isEmpty else { return 0 }
        return Double(read.width * read.height) / Double(shown.width * shown.height)
    }

    /// At Fit, the 2560 px decode with the 1280 px copy as its guide, as the canvas
    /// grades it once a slider settles.
    @Test func atFit() {
        let factor = Self.readFactor(Self.everything(), source: Self.flat(CGSize(width: 1707, height: 2560)),
                                     guide: Self.flat(CGSize(width: 853, height: 1280)), scale: nil)
        #expect(factor < 4, "a frame at Fit reads \(factor)× the pixels it shows")
    }

    /// Zoomed in on a 61 MP frame (100% and 50%), with the 2560 px decode as the guide.
    @Test(arguments: [1.0, 0.5])
    func zoomedIn(_ scale: Double) {
        let factor = Self.readFactor(Self.everything(), source: Self.flat(CGSize(width: 6336, height: 9504)),
                                     guide: Self.flat(CGSize(width: 1707, height: 2560)), scale: scale)
        // At 50% a frame reads 4 source pixels for each it shows, by design.
        let allowed = 4 / (scale * scale)
        #expect(factor < allowed, "zoomed to \(Int(scale * 100))%, a frame reads \(factor)× the pixels it shows")
    }
}
