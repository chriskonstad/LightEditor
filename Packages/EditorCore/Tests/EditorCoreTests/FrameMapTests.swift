import CoreImage
import Foundation
import Testing
@testable import EditorCore

/// Points follow the pixels: the map says where the renderer really puts them.
@Suite struct FrameMapTests {
    static let size = CGSize(width: 600, height: 400)
    static let quad = PerspectiveQuad(topLeft: NormalizedPoint(x: 0.25, y: 0.2), topRight: NormalizedPoint(x: 0.75, y: 0.25),
                                      bottomRight: NormalizedPoint(x: 0.85, y: 0.8), bottomLeft: NormalizedPoint(x: 0.15, y: 0.75))

    enum Edit: String, CaseIterable {
        case none, crop, straighten, cropAndStraighten, keystone, stretch, corners, cornersUncropped, barrel, pincushion, everything
        case turned, turnedEverything

        var recipe: Recipe {
            var recipe = Recipe()
            let stamp = testClock.now()
            func crop(_ geometry: CropGeometry) { recipe.set(.crop, .crop(geometry), at: stamp) }
            let rect = NormalizedRect(x: 0.2, y: 0.15, width: 0.6, height: 0.65)
            switch self {
            case .none: break
            case .crop: crop(CropGeometry(rect: rect))
            case .straighten: crop(CropGeometry(angle: 7))
            case .cropAndStraighten: crop(CropGeometry(rect: rect, angle: -12))
            case .keystone:
                recipe.setScalar(.perspectiveVertical, 60, at: stamp)
                recipe.setScalar(.perspectiveHorizontal, -35, at: stamp)
            case .stretch:
                recipe.setScalar(.perspectiveStretchHorizontal, 40, at: stamp)
                recipe.setScalar(.perspectiveStretchVertical, -30, at: stamp)
            case .corners: recipe.set(.perspectiveCorners, .quad(FrameMapTests.quad), at: stamp)
            case .cornersUncropped:
                var quad = FrameMapTests.quad
                quad.crop = false
                recipe.set(.perspectiveCorners, .quad(quad), at: stamp)
            case .barrel: recipe.setScalar(.lensDistortion, 100, at: stamp)
            case .pincushion: recipe.setScalar(.lensDistortion, -100, at: stamp)
            case .everything:
                var quad = FrameMapTests.quad
                quad.crop = false
                recipe.set(.perspectiveCorners, .quad(quad), at: stamp)
                recipe.setScalar(.lensDistortion, 60, at: stamp)
                recipe.setScalar(.perspectiveVertical, 30, at: stamp)
                recipe.setScalar(.perspectiveStretchHorizontal, 20, at: stamp)
                crop(CropGeometry(rect: NormalizedRect(x: 0.1, y: 0.05, width: 0.85, height: 0.9), angle: 5))
            case .turned: crop(CropGeometry(quarterTurns: 1))
            case .turnedEverything:
                var quad = FrameMapTests.quad
                quad.crop = false
                recipe.set(.perspectiveCorners, .quad(quad), at: stamp)
                recipe.setScalar(.lensDistortion, 60, at: stamp)
                recipe.setScalar(.perspectiveVertical, 30, at: stamp)
                recipe.setScalar(.perspectiveStretchHorizontal, 20, at: stamp)
                crop(CropGeometry(rect: NormalizedRect(x: 0.1, y: 0.05, width: 0.85, height: 0.9), angle: 5, quarterTurns: 3))
            }
            return recipe
        }
    }

    /// A soft white dot on black, rendered through the real geometry, lands where the map says.
    @Test(arguments: Edit.allCases, [NormalizedPoint(x: 0.42, y: 0.4), NormalizedPoint(x: 0.6, y: 0.62)])
    func matchesTheRenderer(_ edit: Edit, point: NormalizedPoint) throws {
        let center = CIVector(x: point.x * Self.size.width, y: (1 - point.y) * Self.size.height)
        let dot = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": center, "inputRadius0": 2, "inputRadius1": 6, "inputColor0": CIColor.white, "inputColor1": CIColor.black,
        ])!.outputImage!.cropped(to: CGRect(origin: .zero, size: Self.size))
        let out = GradeGraph.geometry(dot, edit.recipe)
        let map = FrameMap(edit.recipe, size: Self.size)
        #expect(map.shownSize == out.extent.size)

        let width = Int(out.extent.width), px = pixels(out)
        var sum = 0.0, x = 0.0, y = 0.0
        for (index, pixel) in px.enumerated() {
            let v = Double(pixel.x)
            sum += v; x += v * (Double(index % width) + 0.5); y += v * (Double(index / width) + 0.5)
        }
        try #require(sum > 1, "the dot isn't in the frame")
        let shown = try #require(map.shown(point))
        let error = hypot(shown.x * out.extent.width - x / sum, shown.y * out.extent.height - y / sum)
        #expect(error < 1, "\(edit): off by \(error) px")
    }

    @Test(arguments: Edit.allCases)
    func goesBothWays(_ edit: Edit) throws {
        let map = FrameMap(edit.recipe, size: Self.size)
        // Past the edges too: a gradient's handles can sit outside the photo.
        for x in stride(from: -0.2, through: 1.2, by: 0.2) {
            for y in stride(from: -0.2, through: 1.2, by: 0.2) {
                guard let original = map.original(NormalizedPoint(x: x, y: y)), let back = map.shown(original) else { continue }
                #expect(abs(back.x - x) < 1e-6 && abs(back.y - y) < 1e-6, "\(edit) \(x) \(y) → \(back)")
            }
        }
        #expect(map.original(NormalizedPoint(x: 0.5, y: 0.5)) != nil)
        #expect(map.isIdentity == (edit == .none))
    }

    @Test func scaleFollowsTheGeometry() {
        let middle = NormalizedPoint(x: 0.5, y: 0.5)
        #expect(abs(FrameMap(Edit.crop.recipe, size: Self.size).scale(at: middle) - 1) < 1e-6)
        let extent = CGRect(origin: .zero, size: Self.size)
        let t = GradeGraph.straightenTransform(angle: 7, extent: extent)
        #expect(abs(FrameMap(Edit.straighten.recipe, size: Self.size).scale(at: middle) - hypot(t.a, t.b)) < 1e-6)
        let stretched = FrameMap(Edit.stretch.recipe, size: Self.size).scale(at: middle)
        #expect(abs(stretched - pow(2, 0.05)) < 1e-3)
    }

    /// New gradients start in the middle of the crop, upright on screen.
    @Test func newMasksStartInsideTheCrop() throws {
        let linear = MaskShape.linear(start: NormalizedPoint(x: 0.5, y: 0.1), end: NormalizedPoint(x: 0.5, y: 0.5))
        let radial = MaskShape.radial(center: NormalizedPoint(x: 0.5, y: 0.5), radiusX: 0.25, radiusY: 0.25, angle: 0, feather: 0.5)
        let plain = FrameMap(Recipe(), size: Self.size)
        #expect(plain.placing(linear) == linear && plain.placing(radial) == radial)

        let cropped = FrameMap(Edit.crop.recipe, size: Self.size)
        guard case .radial(let center, let rx, let ry, let angle, _) = cropped.placing(radial) else { Issue.record("not radial"); return }
        #expect(abs(center.x - 0.5) < 0.005 && abs(center.y - 0.475) < 0.005)
        #expect(abs(rx - 0.15) < 0.005 && abs(ry - 0.1625) < 0.005 && angle == 0)

        for edit in [Edit.straighten, .cropAndStraighten] {
            let map = FrameMap(edit.recipe, size: Self.size)
            guard case .linear(let start, let end) = map.placing(linear) else { Issue.record("not linear"); return }
            let a = try #require(map.shown(start)), b = try #require(map.shown(end))
            #expect(abs(a.x - 0.5) < 1e-6 && abs(a.y - 0.1) < 1e-6 && abs(b.x - 0.5) < 1e-6 && abs(b.y - 0.5) < 1e-6)
            // The ellipse's outline on screen is as wide and tall as asked, so it's upright.
            guard case .radial(let c, let rx, let ry, let angle, _) = map.placing(radial) else { Issue.record("not radial"); return }
            #expect(angle != 0)
            let frame = CGRect(x: 0, y: 0, width: 300, height: 300 * map.shownSize.height / map.shownSize.width)
            let box = PhotoProjection(map: map, frame: frame).ellipse(center: c, radiusX: rx, radiusY: ry, angle: angle).boundingBoxOfPath
            #expect(abs(box.width - frame.width / 2) < 1 && abs(box.height - frame.height / 2) < 1, "\(edit) \(box) in \(frame)")
        }
    }

    @Test func dragsAndTouchesUseTheShownPhoto() throws {
        var recipe = Recipe()
        recipe.set(.crop, .crop(CropGeometry(rect: NormalizedRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))), at: testClock.now())
        // The middle 300 × 200 px at half size, away from the view's corner.
        let photo = PhotoProjection(map: FrameMap(recipe, size: Self.size), frame: CGRect(x: 10, y: 20, width: 150, height: 100))
        let corner = photo.touched(CGPoint(x: 10, y: 20))
        #expect(abs(corner.x - 0.25) < 1e-6 && abs(corner.y - 0.25) < 1e-6)
        // A touch beside the photo counts at its edge, not on the cropped-off part.
        #expect(photo.touched(CGPoint(x: -50, y: -50)) == corner)
        // 30 points are 60 px of the original.
        let moved = try #require(photo.moved(NormalizedPoint(x: 0.5, y: 0.5), by: CGSize(width: 30, height: -20)))
        #expect(abs(moved.x - 0.6) < 1e-6 && abs(moved.y - 0.4) < 1e-6)
        #expect(abs(photo.originalLongEdge(at: moved) - 300) < 1e-6)
        // Handles outside the crop still have a place.
        let outside = try #require(photo.viewPoint(NormalizedPoint(x: 0, y: 0)))
        #expect(abs(outside.x + 65) < 1e-6 && abs(outside.y + 30) < 1e-6)
    }

    /// Dragging an edge handle of a turned ellipse in a straightened photo resizes that axis only.
    @Test func edgeHandlesMeasureAlongTheEllipse() throws {
        let map = FrameMap(Edit.cropAndStraighten.recipe, size: Self.size)
        let photo = PhotoProjection(map: map, frame: CGRect(x: 0, y: 0, width: 360, height: 260))
        let center = NormalizedPoint(x: 0.5, y: 0.45)
        func handle(_ x: Double, _ y: Double) -> NormalizedPoint {
            PhotoProjection.ellipsePoint(x: x, y: y, center: center, radiusX: 0.2, radiusY: 0.1, angle: 30, size: map.originalSize)
        }
        #expect(abs(photo.radius(ofHandleAt: handle(1, 0), center: center, angle: 30, horizontal: true) - 0.2) < 1e-9)
        #expect(abs(photo.radius(ofHandleAt: handle(0, -1), center: center, angle: 30, horizontal: false) - 0.1) < 1e-9)
        #expect(abs(photo.radius(ofHandleAt: handle(1.5, 0.7), center: center, angle: 30, horizontal: true) - 0.3) < 1e-9)
    }

    /// A mask covers the same part of the photo whatever the crop: cropping, recropping
    /// and uncropping after making it only change what's cut away.
    @Test func masksStayOnThePhotoWhenTheCropChanges() {
        func recipe(_ crop: NormalizedRect?) -> Recipe {
            var recipe = Recipe()
            recipe.setMask(MaskLayer(name: "Radial", order: 1, components: [
                MaskComponent(shape: .radial(center: NormalizedPoint(x: 0.6, y: 0.4), radiusX: 0.2, radiusY: 0.25, angle: 20, feather: 0.4)),
            ], adjustments: [.exposure: 1]), at: testClock.now())
            if let crop { recipe.set(.crop, .crop(CropGeometry(rect: crop)), at: testClock.now()) }
            return recipe
        }
        let base = solid(0.2, 0.2, 0.2, size: 400), inputs = GradeInputs(defaults: .generic)
        let whole = pixels(GradeGraph.apply(recipe(nil), to: base, inputs: inputs))
        for crop in [NormalizedRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5), NormalizedRect(x: 0.5, y: 0, width: 0.5, height: 0.75)] {
            let shown = GradeGraph.apply(recipe(crop), to: base, inputs: inputs)
            let px = pixels(shown), width = Int(shown.extent.width)
            var worst: Float = 0
            // Bitmap rows run top-down, like the crop.
            for row in stride(from: 0, to: Int(shown.extent.height), by: 7) {
                for column in stride(from: 0, to: width, by: 7) {
                    let original = whole[(row + Int(crop.y * 400)) * 400 + column + Int(crop.x * 400)]
                    worst = max(worst, abs(px[row * width + column].x - original.x))
                }
            }
            #expect(worst < 2e-3, "\(crop): the mask moved, off by \(worst)")
        }
    }
}
