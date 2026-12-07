import CoreImage
import Foundation
import Testing
@testable import EditorCore

/// Four-corner perspective: four points on the photo become a rectangle.
@Suite struct PerspectiveCornersTests {
    @Test func storesFourPointsCompactly() throws {
        let quad = PerspectiveQuad(topLeft: NormalizedPoint(x: 0.1, y: 0.2), topRight: NormalizedPoint(x: 0.9, y: 0.1),
                                   bottomRight: NormalizedPoint(x: 0.95, y: 0.9), bottomLeft: NormalizedPoint(x: 0.05, y: 0.85))
        var recipe = Recipe()
        recipe.set(.perspectiveCorners, .quad(quad), at: testClock.now())
        let data = try RecipeCodec.encode(recipe)
        #expect(try RecipeCodec.decode(data) == recipe)
        #expect(String(decoding: data, as: UTF8.self).contains(#""crop.perspective.corners":{"quad":[[0.1,0.2],[0.9,0.1],[0.95,0.9],[0.05,0.85]]}"#))
        #expect(ParamCatalog.spec(for: .perspectiveCorners)?.group == .crop)
    }

    @Test func rejectsTwistedOrTinyShapes() {
        #expect(PerspectiveQuad.inset(0.1).isValid)
        // Corners out of order: a bow tie.
        let twisted = PerspectiveQuad(topLeft: NormalizedPoint(x: 0.1, y: 0.1), topRight: NormalizedPoint(x: 0.9, y: 0.9),
                                      bottomRight: NormalizedPoint(x: 0.9, y: 0.1), bottomLeft: NormalizedPoint(x: 0.1, y: 0.9))
        #expect(!twisted.isValid)
        #expect(!PerspectiveQuad.inset(0.48).isValid)
        // An invalid quad leaves the photo alone.
        let image = solid(0.5, 0.5, 0.5, size: 100)
        #expect(GradeGraph.corners(image, twisted).extent == image.extent)
    }

    /// A white trapezoid on black (a "facade" shot from below) straightens into a
    /// rectangle that fills the output.
    @Test func turnsTheQuadIntoARectangle() {
        let size = 400.0
        // Narrower at the top: x 120...280 at the top, 40...360 at the bottom (CI y is up).
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 40, y: 40)); path.addLine(to: CGPoint(x: 360, y: 40))
        path.addLine(to: CGPoint(x: 280, y: 360)); path.addLine(to: CGPoint(x: 120, y: 360)); path.closeSubpath()
        let context = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                                space: RenderContext.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); context.addPath(path); context.fillPath()
        let image = CIImage(cgImage: context.makeImage()!)
        // The same corners, normalized from the top left.
        let quad = PerspectiveQuad(topLeft: NormalizedPoint(x: 120 / size, y: 40 / size), topRight: NormalizedPoint(x: 280 / size, y: 40 / size),
                                   bottomRight: NormalizedPoint(x: 360 / size, y: 360 / size), bottomLeft: NormalizedPoint(x: 40 / size, y: 360 / size))
        let corrected = GradeGraph.corners(image, quad)
        let e = corrected.extent
        #expect(e.origin == .zero)
        #expect(e.width > 100 && e.height > 100, "\(e)")
        // White everywhere inside, including the corners that were black triangles before.
        for (x, y) in [(0.08, 0.08), (0.92, 0.08), (0.08, 0.92), (0.92, 0.92), (0.5, 0.5)] {
            #expect(pixel(corrected, x: e.width * x, y: e.height * y).x > 0.9, "(\(x), \(y))")
        }
    }

    @Test func runsBeforeCropAndKeystone() throws {
        var recipe = Recipe()
        recipe.set(.perspectiveCorners, .quad(.inset(0.25)), at: testClock.now())
        let out = GradeGraph.geometry(solid(0.5, 0.5, 0.5, size: 400), recipe)
        // The middle half of the frame, stretched to its own size: about 200 × 200.
        #expect(abs(out.extent.width - 200) < 4 && abs(out.extent.height - 200) < 4, "\(out.extent)")
    }

    @Test func uncroppedFourCornersKeepsSurroundingPhotoUntilUserCrops() throws {
        let quad = PerspectiveQuad(
            topLeft: NormalizedPoint(x: 0.25, y: 0.2),
            topRight: NormalizedPoint(x: 0.75, y: 0.2),
            bottomRight: NormalizedPoint(x: 0.85, y: 0.8),
            bottomLeft: NormalizedPoint(x: 0.15, y: 0.8),
            crop: false
        )
        var recipe = Recipe()
        recipe.set(.perspectiveCorners, .quad(quad), at: testClock.now())
        let encoded = try RecipeCodec.encode(recipe)
        #expect(String(decoding: encoded, as: UTF8.self).contains(#""uncropped":true"#))
        #expect(try RecipeCodec.decode(encoded) == recipe)

        let base = solid(0.5, 0.5, 0.5, size: 400)
        let uncropped = GradeGraph.geometry(base, recipe)
        let cropped = GradeGraph.corners(base, PerspectiveQuad(
            topLeft: quad.topLeft, topRight: quad.topRight, bottomRight: quad.bottomRight, bottomLeft: quad.bottomLeft, crop: true
        ))
        // Uncropped keeps the whole warped photo around the quad, so it is significantly larger than the cropped quad.
        #expect(uncropped.extent.origin == .zero)
        #expect(uncropped.extent.width > cropped.extent.width * 1.4, "uncropped \(uncropped.extent) vs cropped \(cropped.extent)")
        #expect(uncropped.extent.height > cropped.extent.height * 1.3, "uncropped \(uncropped.extent) vs cropped \(cropped.extent)")

        // Explicitly cutting in Crop/Rotate crops the uncropped perspective result.
        recipe.set(.crop, .crop(CropGeometry(rect: NormalizedRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))), at: testClock.now())
        let userCropped = GradeGraph.geometry(base, recipe)
        #expect(abs(userCropped.extent.width - uncropped.extent.width * 0.5) <= 2)
        #expect(abs(userCropped.extent.height - uncropped.extent.height * 0.5) <= 2)
    }

    @Test func uncroppedExtremeQuadStaysSafelyBounded() {
        let extreme = PerspectiveQuad(
            topLeft: NormalizedPoint(x: 0.45, y: 0.1),
            topRight: NormalizedPoint(x: 0.55, y: 0.1),
            bottomRight: NormalizedPoint(x: 0.98, y: 0.9),
            bottomLeft: NormalizedPoint(x: 0.02, y: 0.9),
            crop: false
        )
        let base = solid(0.5, 0.5, 0.5, size: 400)
        let out = GradeGraph.corners(base, extreme)
        #expect(out.extent.width.isFinite && out.extent.height.isFinite)
        #expect(out.extent.width >= 1 && out.extent.width <= 1200)
        #expect(out.extent.height >= 1 && out.extent.height <= 1200)
    }

    @Test func horizontalAndVerticalStretchApplyAfterPerspective() throws {
        let base = solid(0.5, 0.5, 0.5, size: 400)
        var recipe = Recipe()
        recipe.setScalar(.perspectiveVertical, 20, at: testClock.now())
        recipe.setScalar(.perspectiveStretchHorizontal, 100, at: testClock.now())
        recipe.setScalar(.perspectiveStretchVertical, -100, at: testClock.now())
        let stretched = GradeGraph.geometry(base, recipe)
        // +100 horizontal = 2× width (800), -100 vertical = 0.5× height (200).
        #expect(stretched.extent == CGRect(x: 0, y: 0, width: 800, height: 200))
        #expect(ParamCatalog.spec(for: .perspectiveStretchHorizontal)?.group == .crop)
        #expect(ParamCatalog.spec(for: .perspectiveStretchVertical)?.group == .crop)
        let roundTripped = try RecipeCodec.decode(RecipeCodec.encode(recipe))
        #expect(roundTripped == recipe)
    }
}
