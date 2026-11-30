import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import EditorCore

/// "Match camera JPEG": fitting this app's controls to a camera's JPEG.
@Suite(.serialized) struct CameraMatchTests {
    /// A coarser grid than the app's 320 px keeps these fits quick in debug builds.
    static let grid = 128

    /// A stand-in decode with every hue across the frame and light to dark down it,
    /// scene-linear like a RAW decode.
    static func syntheticBase(width: Int = 480, height: Int = 320) -> CIImage {
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let value = 0.08 + 0.9 * Double(y) / Double(height - 1)
                let saturation = 0.15 + 0.75 * Double((x / 40) % 3) / 2
                let rgb = ColorMath.hsvToRGB(hue: Double(x) / Double(width) * 360, saturation: saturation, value: value)
                let i = (y * width + x) * 4
                pixels[i] = Float(ColorMath.srgbToLinear(rgb.r))
                pixels[i + 1] = Float(ColorMath.srgbToLinear(rgb.g))
                pixels[i + 2] = Float(ColorMath.srgbToLinear(rgb.b))
            }
        }
        let data = pixels.withUnsafeBytes { Data($0) }
        return CIImage(bitmapData: data, bytesPerRow: width * 16, size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: nil)
    }

    /// What a camera might have made of `base`: a look the fit has to find.
    static let cameraLook: [ParamKey: ParamValue] = [
        .contrast: .scalar(25), .shadows: .scalar(-20), .saturation: .scalar(-25), .exposure: .scalar(0.3),
        .gradeWheel(.shadows): FilmSimulations.wheel(190, 0.2),
    ]

    static func render(_ params: [ParamKey: ParamValue], base: CIImage) throws -> CGImage {
        var recipe = Recipe()
        for (key, value) in params { recipe.set(key, value, at: testClock.now()) }
        return try #require(ThumbnailRenderer.render(recipe, base: base, inputs: GradeInputs(defaults: .generic), longEdge: 480))
    }

    @Test func findsALookFromTheCameraJPEG() throws {
        let base = Self.syntheticBase()
        let camera = try Self.render(Self.cameraLook, base: base)
        let result = try CameraMatch.fit(recipe: Recipe(), base: base, reference: camera, start: nil, inputs: GradeInputs(defaults: .generic), gridLongEdge: Self.grid)
        print("CAMERAMATCH synthetic: \(result.startError) → \(result.error) in \(result.renders) renders")
        #expect(result.startError > 4)
        #expect(result.error < 1.5)
        #expect(result.error < result.startError * 0.3)
        #expect(result.preset.groups == CameraMatch.groups)
        #expect(!result.preset.isBuiltIn)
        // The fit lands near the look it was made with.
        let contrast = result.preset.params[.contrast]?.scalarValue ?? 0
        let saturation = result.preset.params[.saturation]?.scalarValue ?? 0
        #expect(contrast > 5)
        #expect(saturation < -10)
    }

    @Test func startsFromTheCameraLookAndCostsNothingWhenItAlreadyMatches() throws {
        let base = Self.syntheticBase()
        let camera = try Self.render(Self.cameraLook, base: base)
        let start = Preset(name: "Shot as", groups: [.light, .color, .grade, .effects], params: Self.cameraLook)
        let result = try CameraMatch.fit(recipe: Recipe(), base: base, reference: camera, start: start, inputs: GradeInputs(defaults: .generic), gridLongEdge: Self.grid)
        #expect(result.startError < 0.5)
        #expect(result.error <= result.startError + 1e-6)
        // Every move costs something, so a look that already matches stays close.
        #expect(abs((result.preset.params[.contrast]?.scalarValue ?? 0) - 25) <= 8)
        #expect(abs((result.preset.params[.saturation]?.scalarValue ?? 0) + 25) <= 8)
        #expect(result.preset.id != start.id)
    }

    /// The camera's JPEG is the whole frame, so crop and borders don't take part,
    /// and the match never touches them, white balance aside.
    @Test func ignoresCropAndBorderAndKeepsThem() throws {
        let base = Self.syntheticBase()
        let camera = try Self.render(Self.cameraLook, base: base)
        var recipe = Recipe()
        var crop = CropGeometry()
        crop.rect = NormalizedRect(x: 0, y: 0, width: 0.3, height: 0.4)
        recipe.set(.crop, .crop(crop), at: testClock.now())
        recipe.set(.borderWidth, .scalar(8), at: testClock.now())
        recipe.set(.vignetteAmount, .scalar(-40), at: testClock.now())
        recipe.set(.temperature, .scalar(3000), at: testClock.now())

        let start = Preset(name: "Shot as", groups: [.light, .color, .grade, .effects], params: Self.cameraLook)
        let result = try CameraMatch.fit(recipe: recipe, base: base, reference: camera, start: start, inputs: GradeInputs(defaults: .generic), gridLongEdge: Self.grid)
        // Vignette and white balance reset, and crop and the border don't render, so the start matches.
        #expect(result.startError < 0.5)
        let matched = recipe.applying(result.preset, amount: 1, defaults: .generic, stamp: testClock.now())
        #expect(matched[.crop] == .crop(crop))
        #expect(matched[.borderWidth] == .scalar(8))
        #expect(matched[.vignetteAmount] == nil)
        #expect(matched[.temperature] == nil)
    }

    @Test func stopsWhenCancelled() async throws {
        let base = Self.syntheticBase()
        let camera = try Self.render(Self.cameraLook, base: base)
        let inputs = GradeInputs(defaults: .generic)
        let task = Task.detached { () async throws -> CameraMatch.Result in
            try CameraMatch.fit(recipe: Recipe(), base: base, reference: camera, start: nil, inputs: inputs, gridLongEdge: Self.grid)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func blocksTheCameraClippedDontCount() throws {
        let width = 64, height = 32
        var white = [UInt8](repeating: 255, count: width * height * 4)
        var gray = [UInt8](repeating: 128, count: width * height * 4)
        // The left half is clipped in the camera's JPEG and grey in ours.
        for y in 0..<height {
            for x in width / 2..<width {
                let i = (y * width + x) * 4
                white[i] = 90; white[i + 1] = 120; white[i + 2] = 60
                gray[i] = 90; gray[i + 1] = 120; gray[i + 2] = 60
            }
        }
        let camera = LabGrid(sRGB: white, width: width, height: height)
        let ours = LabGrid(sRGB: gray, width: width, height: height)
        #expect(camera.clipped.filter { $0 }.count == 16)
        #expect(camera.blockError(against: ours) < 1e-9)
        #expect(ours.blockError(against: camera) > 10)
    }

    /// The Fixtures: matching each camera's JPEG beats its built-in look.
    @Test(.enabled(if: !DecodeTests.fixtureFiles.isEmpty))
    func matchesFixtureCameraJPEGs() async throws {
        let decoder = RawDecoder(cache: DecodeCache(directory: nil))
        for url in DecodeTests.fixtureFiles where ["arw", "raf"].contains(url.pathExtension.lowercased()) {
            let camera = try #require(CameraMatch.cameraJPEG(url), "\(url.lastPathComponent) has no camera JPEG")
            let source = PhotoSource(url: url)
            let info = try await decoder.info(for: source)
            let base = try await decoder.decode(source, rawStage: RawStageParams(), longEdge: 640).image
            let clock = ContinuousClock()
            let started = clock.now
            let result = try CameraMatch.fit(recipe: Recipe(), base: base, reference: camera, start: info.cameraLook,
                                             inputs: GradeInputs(defaults: info.defaults))
            let seconds = Double((clock.now - started).components.attoseconds) / 1e18 + Double((clock.now - started).components.seconds)
            print(String(format: "CAMERAMATCH %@ (camera JPEG %d×%d, start %@): block ΔE2000 %.2f → %.2f, %d renders, %.2f s",
                         url.lastPathComponent, camera.width, camera.height, info.cameraLook?.name ?? "none",
                         result.startError, result.error, result.renders, seconds))
            #expect(result.error < result.startError)
            #expect(result.error < 3)
        }
    }
}
