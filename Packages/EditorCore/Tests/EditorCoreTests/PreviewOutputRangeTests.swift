import CoreImage
import Foundation
import MetalKit
import Testing
@testable import EditorCore

/// The editor shows what saving and exporting produce (user report: thumbnails and
/// exports overexposed, though the photo looked fine while editing). Edits can push
/// pixels past white, and 8-bit Display P3 files clip them; the canvas used to draw
/// in extended range, so an EDR screen showed those highlights with full detail.
@Suite struct PreviewOutputRangeTests {
    static let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!

    /// Pixels in extended linear Display P3, the canvas drawable's space.
    static func p3Pixels(_ image: CIImage) -> [SIMD4<Float>] {
        let bounds = image.extent
        var buffer = [SIMD4<Float>](repeating: .zero, count: Int(bounds.width) * Int(bounds.height))
        buffer.withUnsafeMutableBytes { raw in
            RenderContext.shared.render(image, toBitmap: raw.baseAddress!, rowBytes: Int(bounds.width) * 16, bounds: bounds,
                                        format: .RGBAf, colorSpace: linearP3)
        }
        return buffer
    }

    /// The canvas's frame of `image` at 100%, filling the drawable.
    static func frame(_ image: CIImage) -> CIImage {
        let size = image.extent.size
        return PreviewRenderer.frame(image: image, before: nil, split: nil, in: CGRect(origin: .zero, size: size),
                                     drawableSize: size, background: CIColor(red: 0, green: 0, blue: 0))
    }

    static func brightened() -> Recipe {
        var recipe = Recipe(decoder: .none)
        recipe.setScalar(.exposure, 1, at: testClock.now())
        return recipe
    }

    @Test func frameNeverShowsPastWhite() {
        let graded = GradeGraph.apply(Self.brightened(), to: solid(0.7, 0.75, 0.8, size: 32), inputs: GradeInputs(defaults: .generic))
        #expect(Self.p3Pixels(graded).map { max($0.x, $0.y, $0.z) }.max()! > 1.3, "the edit goes past white")
        let shown = Self.p3Pixels(Self.frame(graded)).map { max($0.x, $0.y, $0.z) }.max()!
        #expect(shown <= 1.001)
    }

    /// The limit is P3's, as in the files: a green the sRGB working space can only
    /// hold with a negative red (as Display P3 photos and exports have) stays.
    @Test func frameKeepsWideGamutColors() throws {
        let green = try #require(CIColor(red: 0.1, green: 0.8, blue: 0.1, alpha: 1, colorSpace: Self.linearP3))
        let image = CIImage(color: green).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        #expect(pixels(image)[0].x < 0, "outside sRGB")
        let shown = Self.p3Pixels(Self.frame(image))[0]
        #expect(abs(shown.x - 0.1) < 0.002 && abs(shown.y - 0.8) < 0.002 && abs(shown.z - 0.1) < 0.002)
    }

    /// Edits that stay within white look exactly as before.
    @Test func frameLeavesEditsWithinWhiteAlone() {
        var recipe = Recipe(decoder: .none)
        recipe.setScalar(.exposure, 0.3, at: testClock.now())
        recipe.setScalar(.saturation, 30, at: testClock.now())
        let graded = GradeGraph.apply(recipe, to: solid(0.3, 0.2, 0.1, size: 16), inputs: GradeInputs(defaults: .generic))
        let before = Self.p3Pixels(graded)[0], after = Self.p3Pixels(Self.frame(graded))[0]
        #expect(abs(before.x - after.x) < 1e-3 && abs(before.y - after.y) < 1e-3 && abs(before.z - after.z) < 1e-3)
    }

    /// End to end, like the app: the editor's frame of the cached decode against the
    /// file `Exporter` writes for saves, Photos thumbnails and exports.
    @Test func frameMatchesTheExportedFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // A bright sky-like gradient, from mid gray to near white.
        let size = CGSize(width: 256, height: 128)
        let gradient = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: size.width, y: 0),
            "inputColor0": CIColor(red: 0.35, green: 0.45, blue: 0.6), "inputColor1": CIColor(red: 0.85, green: 0.9, blue: 0.95),
        ])!.outputImage!.cropped(to: CGRect(origin: .zero, size: size))
        let url = directory.appending(path: "sky.png")
        try RenderContext.shared.writePNGRepresentation(of: gradient, to: url, format: .RGBA16, colorSpace: RenderContext.displayP3)
        let source = PhotoSource(url: url, key: "preview-vs-export-\(UUID().uuidString)")

        let decoder = RawDecoder(cache: DecodeCache(directory: nil))
        let recipe = Self.brightened()
        let decoded = try await decoder.decode(source, rawStage: recipe.rawStage, longEdge: Int(size.width))
        let graded = GradeGraph.apply(recipe, to: decoded.image, inputs: GradeInputs(defaults: decoded.info.defaults))
        #expect(graded.extent.size == size)
        let shown = Self.p3Pixels(Self.frame(graded))

        let data = try await Exporter.render(source: source, recipe: recipe, luts: nil, options: ExportOptions(format: .heic, quality: 1), decoder: decoder)
        let exported = Self.p3Pixels(try #require(CIImage(data: data)))
        #expect(exported.count == shown.count)

        var difference: Float = 0
        var clippedInFile = 0
        for (file, screen) in zip(exported, shown) {
            difference += abs(file.x - screen.x) + abs(file.y - screen.y) + abs(file.z - screen.z)
            if max(file.x, file.y, file.z) > 0.99 { clippedInFile += 1 }
        }
        #expect(Double(clippedInFile) / Double(shown.count) > 0.3, "the edit clips much of the file")
        // 8-bit encoding alone differs by about 0.002 a channel.
        #expect(difference / Float(shown.count * 3) < 0.005)
    }

    @Test @MainActor func canvasDoesNotAskForEDR() throws {
        let view = MTKView(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: RenderContext.device)
        PreviewRenderer().attach(to: view)
        let layer = try #require(view.layer as? CAMetalLayer)
        #expect(!layer.wantsExtendedDynamicRangeContent)
    }
}
