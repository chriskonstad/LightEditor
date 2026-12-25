import CoreImage
import Foundation
import Testing
@testable import EditorCore

/// The Rotate button: an edit turned a quarter turn renders as the old one turned,
/// crop, straighten and perspective included, and the turn is stored with the crop.
@Suite struct QuarterTurnTests {
    static let size = CGSize(width: 120, height: 80)

    /// A picture with no symmetry: a gradient across, another down, and a dot off center.
    static let picture: CIImage = {
        let extent = CGRect(origin: .zero, size: size)
        let across = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: size.width, y: 0),
            "inputColor0": CIColor(red: 0, green: 0, blue: 0), "inputColor1": CIColor(red: 1, green: 0, blue: 0),
        ])!.outputImage!
        let down = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0, y: size.height),
            "inputColor0": CIColor(red: 0, green: 0, blue: 0), "inputColor1": CIColor(red: 0, green: 1, blue: 0),
        ])!.outputImage!
        let dot = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: 30, y: 55), "inputRadius0": 3, "inputRadius1": 9,
            "inputColor0": CIColor(red: 0, green: 0, blue: 1), "inputColor1": CIColor(red: 0, green: 0, blue: 0),
        ])!.outputImage!
        return across.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: down])
            .applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: dot])
            .cropped(to: extent)
    }()

    static func recipe(_ values: [ParamKey: ParamValue?]) -> Recipe {
        var recipe = Recipe()
        let stamp = testClock.now()
        for (key, value) in values { recipe.set(key, value, at: stamp) }
        return recipe
    }

    static func turned(_ recipe: Recipe, clockwise: Bool = false) -> Recipe {
        var turned = recipe
        let stamp = testClock.now()
        for (key, value) in QuarterTurn.turning(recipe, clockwise: clockwise) { turned.set(key, value, at: stamp) }
        return turned
    }

    enum Edit: String, CaseIterable {
        case none, crop, cropAndStraighten, keystone, stretch, cropStretchAndKeystone

        var recipe: Recipe {
            // Crop edges land on whole pixels both ways up, so rounding can't differ.
            let rect = NormalizedRect(x: 0.25, y: 0.125, width: 0.5, height: 0.75)
            switch self {
            case .none: return Recipe()
            case .crop: return QuarterTurnTests.recipe([.crop: .crop(CropGeometry(rect: rect, aspect: AspectRatio(1, 1)))])
            case .cropAndStraighten: return QuarterTurnTests.recipe([.crop: .crop(CropGeometry(rect: rect, angle: 6))])
            case .keystone: return QuarterTurnTests.recipe([.perspectiveVertical: .scalar(40), .perspectiveHorizontal: .scalar(-25)])
            case .stretch: return QuarterTurnTests.recipe([.perspectiveStretchHorizontal: .scalar(100)])
            case .cropStretchAndKeystone:
                return QuarterTurnTests.recipe([
                    .crop: .crop(CropGeometry(rect: rect, angle: -4)), .perspectiveStretchVertical: .scalar(-100),
                    .perspectiveVertical: .scalar(-30),
                ])
            }
        }
    }

    /// Each pixel of the turned render is the old render's pixel, turned.
    @Test(arguments: Edit.allCases, [false, true])
    func rendersTheOldEditTurned(_ edit: Edit, clockwise: Bool) throws {
        let before = GradeGraph.geometry(Self.picture, edit.recipe)
        let after = GradeGraph.geometry(Self.picture, Self.turned(edit.recipe, clockwise: clockwise))
        let w = Int(before.extent.width), h = Int(before.extent.height)
        try #require(after.extent.size == CGSize(width: h, height: w), "\(edit): \(before.extent.size) turned is \(after.extent.size)")
        let old = pixels(before), new = pixels(after)
        var worst: Float = 0
        for row in 0..<h {
            for column in 0..<w {
                // Counter-clockwise, the old top right becomes the top left.
                let (turnedColumn, turnedRow) = clockwise ? (h - 1 - row, column) : (row, w - 1 - column)
                let a = old[row * w + column], b = new[turnedRow * h + turnedColumn]
                worst = max(worst, abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z))
            }
        }
        // Keystone resamples, so allow its interpolation; the rest is exact.
        let tolerance: Float = [.keystone, .cropStretchAndKeystone].contains(edit) ? 0.03 : 1e-3
        #expect(worst < tolerance, "\(edit): off by \(worst)")
    }

    /// Four-corner correction turns with the photo: the result has the same shape, turned.
    @Test func fourCornersTurnWithThePhoto() throws {
        let quad = PerspectiveQuad(topLeft: NormalizedPoint(x: 0.2, y: 0.15), topRight: NormalizedPoint(x: 0.8, y: 0.25),
                                   bottomRight: NormalizedPoint(x: 0.85, y: 0.8), bottomLeft: NormalizedPoint(x: 0.1, y: 0.7), crop: false)
        let recipe = Self.recipe([.perspectiveCorners: .quad(quad)])
        let before = GradeGraph.geometry(Self.picture, recipe).extent.size
        let after = GradeGraph.geometry(Self.picture, Self.turned(recipe)).extent.size
        #expect(abs(after.width - before.height) <= 1 && abs(after.height - before.width) <= 1, "\(before) turned is \(after)")
        // And the corners editor shows the same quad on the turned photo.
        guard case .quad(let turned)? = Self.turned(recipe)[.perspectiveCorners] else { Issue.record("no corners"); return }
        #expect(abs(turned.topLeft.x - 0.25) < 1e-9 && abs(turned.topLeft.y - 0.2) < 1e-9, "the old top right is now the top left")
        #expect(turned.crop == false)
    }

    @Test func fourTurnsComeBackToTheEdit() {
        let recipe = Edit.cropStretchAndKeystone.recipe
        var turned = recipe
        for _ in 0..<4 { turned = Self.turned(turned) }
        for key in [ParamKey.crop, .perspectiveVertical, .perspectiveHorizontal, .perspectiveStretchHorizontal, .perspectiveStretchVertical] {
            #expect(turned[key] == recipe[key], "\(key)")
        }
        #expect(Self.turned(Self.turned(recipe), clockwise: true)[.crop] == recipe[.crop], "turning back undoes a turn")
        // Turning an unedited photo all the way round leaves no crop behind.
        var plain = Recipe()
        for _ in 0..<4 { plain = Self.turned(plain) }
        #expect(plain[.crop] == nil)
    }

    @Test func turnSwapsTheCropAspectAndKeepsTheStraighten() throws {
        let recipe = Self.recipe([.crop: .crop(CropGeometry(rect: .full, angle: 3, aspect: AspectRatio(3, 2),
                                                             auto: AutoStraighten(method: .horizon, detected: 3)))])
        guard case .crop(let geometry)? = Self.turned(recipe)[.crop] else { Issue.record("no crop"); return }
        #expect(geometry.quarterTurns == 1)
        #expect(geometry.aspect == AspectRatio(2, 3))
        #expect(geometry.angle == 3 && geometry.auto == AutoStraighten(method: .horizon, detected: 3))
        guard case .crop(let back)? = Self.turned(recipe, clockwise: true)[.crop] else { Issue.record("no crop"); return }
        #expect(back.quarterTurns == 3)
    }

    @Test func storedWithTheCropOnlyWhenTurned() throws {
        let turned = Self.turned(Recipe())
        let data = try RecipeCodec.encode(turned)
        #expect(String(decoding: data, as: UTF8.self).contains("\"turns\":1"))
        #expect(try RecipeCodec.decode(data)[.crop] == turned[.crop])
        // Unturned crops encode exactly as before, so older versions read them the same.
        let plain = try RecipeCodec.encode(Edit.crop.recipe)
        #expect(!String(decoding: plain, as: UTF8.self).contains("turns"))
        // Out-of-range turns from elsewhere wrap round.
        let odd = try JSONDecoder().decode(ParamValue.self, from: Data(#"{"crop":{"x":0,"y":0,"width":1,"height":1},"angle":0,"turns":-1}"#.utf8))
        #expect(odd == .crop(CropGeometry(quarterTurns: 3)))
    }

    @Test func exportsComeOutTheTurnedSize() {
        let native = CGSize(width: 6000, height: 4000)
        #expect(Exporter.croppedSize(Self.turned(Recipe()), native: native) == CGSize(width: 4000, height: 6000))
        let cropped = Self.turned(Self.recipe([.crop: .crop(CropGeometry(rect: NormalizedRect(x: 0, y: 0, width: 0.5, height: 1)))]))
        #expect(Exporter.croppedSize(cropped, native: native) == CGSize(width: 4000, height: 3000))
    }

    /// A recipe with every kind of local edit that's placed on the photo: radial, linear
    /// and brush masks, a luminance range, heal and clone spots, plus a post-crop
    /// vignette, on top of a crop and straighten.
    static var locallyEdited: Recipe {
        var recipe = Edit.cropAndStraighten.recipe
        let stamp = testClock.now()
        recipe.setMask(MaskLayer(name: "Radial", order: 1, components: [
            MaskComponent(shape: .radial(center: NormalizedPoint(x: 0.6, y: 0.4), radiusX: 0.2, radiusY: 0.25, angle: 20, feather: 0.4)),
        ], adjustments: [.exposure: 1]), at: stamp)
        recipe.setMask(MaskLayer(name: "Linear", order: 2, components: [
            MaskComponent(shape: .linear(start: NormalizedPoint(x: 0.3, y: 0.2), end: NormalizedPoint(x: 0.45, y: 0.7))),
        ], adjustments: [.exposure: -0.8, .saturation: 40]), at: stamp)
        recipe.setMask(MaskLayer(name: "Brush", order: 3, components: [
            MaskComponent(shape: .brush(strokes: [BrushStroke(points: [NormalizedPoint(x: 0.35, y: 0.6), NormalizedPoint(x: 0.7, y: 0.55)], radius: 0.06, feather: 0.3)])),
            MaskComponent(operation: .intersect, shape: .luminance(low: 0.05, high: 0.9, feather: 0.1)),
        ], adjustments: [.temperature: 25]), at: stamp)
        recipe.setRetouch(RetouchSpot(order: 1, kind: .clone, strokes: [BrushStroke(points: [NormalizedPoint(x: 0.4, y: 0.45)], radius: 0.06, feather: 0.2)],
                                      sourceOffset: NormalizedPoint(x: -0.15, y: 0.1)), at: stamp)
        recipe.setRetouch(RetouchSpot(order: 2, kind: .heal, strokes: [BrushStroke(points: [NormalizedPoint(x: 0.25, y: 0.5)], radius: 0.05, feather: 0.2)],
                                      sourceOffset: NormalizedPoint(x: 0.1, y: -0.05)), at: stamp)
        recipe.setScalar(.vignetteAmount, -40, at: stamp)
        return recipe
    }

    /// Masks, brush strokes and retouch spots live on the original, so turning moves
    /// them with the photo: the turned render is the old one turned, pixel for pixel.
    @Test(arguments: [false, true])
    func masksAndRetouchTurnWithThePhoto(clockwise: Bool) throws {
        let inputs = GradeInputs(defaults: .generic)
        let recipe = Self.locallyEdited
        try #require(recipe.masks.count == 3 && recipe.retouches.count == 2)
        let before = GradeGraph.apply(recipe, to: Self.picture, inputs: inputs)
        let after = GradeGraph.apply(Self.turned(recipe, clockwise: clockwise), to: Self.picture, inputs: inputs)
        let w = Int(before.extent.width), h = Int(before.extent.height)
        try #require(after.extent.size == CGSize(width: h, height: w))
        let old = pixels(before), new = pixels(after)
        var worst: Float = 0
        for row in 0..<h {
            for column in 0..<w {
                let (turnedColumn, turnedRow) = clockwise ? (h - 1 - row, column) : (row, w - 1 - column)
                let a = old[row * w + column], b = new[turnedRow * h + turnedColumn]
                worst = max(worst, abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z))
            }
        }
        #expect(worst < 2e-3, "off by \(worst)")
        // And the masks did something, so the comparison means something.
        var plain = recipe
        for mask in recipe.masks { plain.removeMask(mask.id, at: testClock.now()) }
        let unmasked = pixels(GradeGraph.apply(plain, to: Self.picture, inputs: inputs))
        #expect(zip(old, unmasked).contains { abs($0.x - $1.x) > 0.05 })
    }

    /// The tools that draw on the photo find masks and spots where they show after a
    /// turn, and a new gradient still starts upright in the middle of what's on screen.
    @Test(arguments: [1, 2, 3])
    func toolsFollowTheTurn(turns: Int) throws {
        var recipe = Self.locallyEdited
        for _ in 0..<turns { recipe = Self.turned(recipe) }
        let map = FrameMap(recipe, size: Self.size)
        // Every point of the original goes to the screen and back.
        for x in stride(from: 0.1, through: 0.9, by: 0.2) {
            for y in stride(from: 0.1, through: 0.9, by: 0.2) {
                guard let shown = map.shown(NormalizedPoint(x: x, y: y)), let back = map.original(shown) else { continue }
                #expect(abs(back.x - x) < 1e-6 && abs(back.y - y) < 1e-6)
            }
        }
        let linear = MaskShape.linear(start: NormalizedPoint(x: 0.5, y: 0.1), end: NormalizedPoint(x: 0.5, y: 0.5))
        guard case .linear(let start, let end) = map.placing(linear) else { Issue.record("not linear"); return }
        let a = try #require(map.shown(start)), b = try #require(map.shown(end))
        #expect(abs(a.x - 0.5) < 1e-6 && abs(a.y - 0.1) < 1e-6 && abs(b.x - 0.5) < 1e-6 && abs(b.y - 0.5) < 1e-6)
        let radial = MaskShape.radial(center: NormalizedPoint(x: 0.5, y: 0.5), radiusX: 0.25, radiusY: 0.25, angle: 0, feather: 0.5)
        guard case .radial(let c, let rx, let ry, let angle, _) = map.placing(radial) else { Issue.record("not radial"); return }
        let frame = CGRect(x: 0, y: 0, width: 300, height: 300 * map.shownSize.height / map.shownSize.width)
        let box = PhotoProjection(map: map, frame: frame).ellipse(center: c, radiusX: rx, radiusY: ry, angle: angle).boundingBoxOfPath
        #expect(abs(box.width - frame.width / 2) < 1 && abs(box.height - frame.height / 2) < 1, "\(turns) turns: \(box) in \(frame)")
    }

    /// Masks and retouch spots stay on the same part of the photo after a turn.
    @Test func masksStayOnThePhoto() throws {
        let recipe = Edit.cropAndStraighten.recipe
        let point = NormalizedPoint(x: 0.6, y: 0.4)
        let before = try #require(FrameMap(recipe, size: Self.size).shown(point))
        let after = try #require(FrameMap(Self.turned(recipe), size: Self.size).shown(point))
        #expect(abs(after.x - before.y) < 1e-6 && abs(after.y - (1 - before.x)) < 1e-6, "\(before) turned is \(after)")
    }
}
