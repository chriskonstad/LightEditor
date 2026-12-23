import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import EditorCore

/// Exhaustive preset, LUT, XMP, and CameraMatch safety tests across built-in
/// presets, Fujifilm film simulations, Sony Creative Looks, Adaptive presets,
/// Amount values, and edge-case / malformed inputs.
@Suite(.serialized) struct PresetSafetyTests {
    private static var allBuiltInPresets: [Preset] {
        BuiltInPresets.all + FilmSimulations.presets + SonyLooks.presets + AdaptivePresets.all
    }

    /// Every built-in preset has a distinct ID so SwiftUI lists and selection state
    /// never collide (regression: AdaptivePresets previously shared SonyLooks' UUID prefix),
    /// while AdaptivePresets' persisted mask/component UUIDs stay unchanged for recipe merges.
    @Test func allBuiltInPresetIDsAreUnique() {
        let presets = Self.allBuiltInPresets
        let unique = Set(presets.map(\.id))
        #expect(unique.count == presets.count, "Duplicate preset IDs found among built-in presets")

        for (index, preset) in AdaptivePresets.all.enumerated() {
            let n = index + 1
            let expectedLayer = UUID(uuidString: String(format: "00000000-0000-0000-0002-%012d", 100 + n))!
            let expectedComponent = UUID(uuidString: String(format: "00000000-0000-0000-0002-%012d", 200 + n))!
            let mask = preset.params.values.compactMap { if case .mask(let layer) = $0 { layer } else { nil } }.first
            #expect(mask?.id == expectedLayer)
            #expect(mask?.components.first?.id == expectedComponent)
        }
    }

    /// Valid preset application behavior must remain unchanged (no over-clamping at >100%
    /// amount and LUT at 0% stays stored with amount 0).
    /// Amount fades a preset's look in, but its saved image size and quality apply as
    /// saved: at 50%, a 24 MP preset used to save 12 MP at half the quality.
    @Test func amountLeavesTheSavedImageSettingsAlone() {
        let preset = Preset(name: "Web", groups: [.light, .photosCopy], params: [
            .exposure: .scalar(1), .photosMaxMegapixels: .scalar(24), .photosQuality: .scalar(0.9),
        ])
        let half = Recipe().applying(preset, amount: 0.5, defaults: .generic, stamp: testClock.now())
        #expect(half.scalar(.exposure) == 0.5)
        #expect(half.scalar(.photosMaxMegapixels) == 24)
        #expect(half.scalar(.photosQuality) == 0.9)
    }

    @Test func validPresetApplyingPreservesBehavior() {
        let ref = LUTRef(hash: "lut1", name: "Film")
        let preset = Preset(name: "Valid", groups: [.grade, .filmLUT, .light], params: [
            .gradeWheel(.shadows): .point(x: 0.8, y: 0),
            .lut: .lut(ref, amount: 1),
            .toneCurve: .curve([CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.6), CurvePoint(x: 1, y: 1)]),
        ])
        let boosted = Recipe().applying(preset, amount: 1.5, defaults: .generic, stamp: testClock.now())
        if case .point(let x, let y)? = boosted[.gradeWheel(.shadows)] {
            #expect(abs(x - 1.2) < 1e-9 && abs(y) < 1e-9)
        } else {
            Issue.record("expected scaled wheel point")
        }
        let zeroed = Recipe().applying(preset, amount: 0, defaults: .generic, stamp: testClock.now())
        #expect(zeroed[.lut] == .lut(ref, amount: 0))
    }

    /// Exercises every Adaptive (AI mask) preset with real Vision mask generation on both
    /// RAW and HEIC at multiple sizes (512, 1536, 2560).
    @Test(.enabled(if: !DecodeTests.fixtureFiles.isEmpty))
    func adaptivePresetsRunVisionMasksOnRAWAndHEICAtMultipleSizes() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "adaptive-sizes-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let rawURL = try #require(DecodeTests.fixtureFiles.first { $0.lastPathComponent.hasPrefix("DSCF2030") } ?? DecodeTests.fixtureFiles.first)
        let decoder = RawDecoder(cache: DecodeCache(directory: nil))
        let baseRaw = try await decoder.decode(PhotoSource(url: rawURL), rawStage: RawStageParams(), longEdge: 2560)
        let heicURL = dir.appending(path: "converted.heic")
        try #require(RenderContext.shared.heifRepresentation(of: baseRaw.image, format: .RGBA8, colorSpace: RenderContext.displayP3)).write(to: heicURL)

        let clock = HybridLogicalClock(node: "adaptive")
        for url in [rawURL, heicURL] {
            for size in [512, 1536, 2560] {
                let source = PhotoSource(url: url, key: "adaptive-\(url.lastPathComponent)-\(size)")
                let decoded = try await decoder.decode(source, rawStage: RawStageParams(), longEdge: size)
                let aiStore = AIMaskStore(photoKey: source.key, directory: dir.appending(path: "ai-\(url.lastPathComponent)-\(size)", directoryHint: .isDirectory))
                let inputs = GradeInputs(defaults: decoded.info.defaults, aiMasks: aiStore)
                for preset in AdaptivePresets.all {
                    let recipe = Recipe().applying(preset, amount: 1.0, defaults: decoded.info.defaults, stamp: clock.now())
                    try? await aiStore.prepare(recipe, base: decoded.image)
                    let graded = GradeGraph.apply(recipe, to: decoded.image, inputs: inputs)
                    let thumb = ThumbnailRenderer.render(recipe, base: decoded.image, inputs: inputs, longEdge: 256)
                    #expect(graded.extent.width > 0 && thumb != nil, "\(url.lastPathComponent) @ \(size) failed for \(preset.name)")
                }
            }
        }
    }

    /// Applies every built-in preset, Fuji film sim, Sony look, and Adaptive preset at
    /// Amount 0, 0.5, 1.0, and 1.5, rendering through GradeGraph, PreviewRenderer.frame,
    /// Histogram, ThumbnailRenderer, and RecipeCodec/merging.
    @Test func everyBuiltInPresetRendersCleanlyAtAllAmounts() throws {
        let base = CameraMatchTests.syntheticBase(width: 96, height: 64)
        let clock = HybridLogicalClock(node: "safety")
        let inputs = GradeInputs(defaults: .generic)

        for preset in Self.allBuiltInPresets {
            for amount in [0.0, 0.5, 1.0, 1.5] {
                let recipe = Recipe().applying(preset, amount: amount, defaults: .generic, stamp: clock.now())
                let encoded = try RecipeCodec.encode(recipe)
                let decoded = try RecipeCodec.decode(encoded)
                #expect(decoded.params == recipe.params)

                let merged = recipe.merging(decoded)
                #expect(merged.params == recipe.params)

                let graded = GradeGraph.apply(recipe, to: base, inputs: inputs)
                #expect(graded.extent.width > 0 && graded.extent.height > 0)
                let cg = RenderContext.shared.createCGImage(graded, from: graded.extent, format: .RGBA8, colorSpace: RenderContext.displayP3)
                #expect(cg != nil, "Failed to render preset \(preset.name) at amount \(amount)")

                let frame = PreviewRenderer.frame(
                    image: graded, before: base, split: 0.5,
                    in: CGRect(x: 0, y: 0, width: 96, height: 64),
                    drawableSize: CGSize(width: 96, height: 64),
                    background: CanvasBackground.default.ciColor
                )
                let frameCG = RenderContext.shared.createCGImage(frame, from: frame.extent, format: .RGBA8, colorSpace: RenderContext.displayP3)
                #expect(frameCG != nil, "PreviewRenderer.frame failed for \(preset.name) at \(amount)")

                let hist = Histogram.compute(graded)
                #expect(hist.luma.count == Histogram.binCount)
            }
        }
    }

    /// Exercises every built-in preset + valid .cube LUTs (sizes 2, 17, 33, 64, 65)
    /// + 128³ LUT render + XMP preset on JPEG, HEIC, and TIFF non-RAW files decoded via RawDecoder.
    @Test func presetsAndLUTsRenderOnJPEGHEICAndTIFF() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "preset-nonraw-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sample = CameraMatchTests.syntheticBase(width: 96, height: 64)
        let jpegURL = dir.appending(path: "sample.jpg")
        let heicURL = dir.appending(path: "sample.heic")
        let tiffURL = dir.appending(path: "sample.tiff")
        try #require(RenderContext.shared.jpegRepresentation(of: sample, colorSpace: RenderContext.displayP3)).write(to: jpegURL)
        try #require(RenderContext.shared.heifRepresentation(of: sample, format: .RGBA8, colorSpace: RenderContext.displayP3)).write(to: heicURL)
        try #require(RenderContext.shared.tiffRepresentation(of: sample, format: .RGBA16, colorSpace: RenderContext.displayP3)).write(to: tiffURL)

        let lutStore = LUTStore(directory: dir.appending(path: "LUTs", directoryHint: .isDirectory))
        var lutPresets: [Preset] = []
        for size in [2, 17, 33, 64, 65] {
            let cubeURL = dir.appending(path: "cube-\(size).cube")
            try makeCube(size: size, title: "Cube \(size)") { r, g, b in (min(r * 1.1, 1), g, max(b * 0.9, 0)) }.write(to: cubeURL)
            let lut = try lutStore.importCube(from: cubeURL)
            lutPresets.append(Preset(name: lut.title, groups: [.filmLUT], params: [.lut: .lut(lut.ref, amount: 1)]))
        }
        let xmpPreset = try XMPImporter.importPreset(from: try fixture("lightroom_preset.xmp"), fallbackName: "Coastal").preset

        let decoder = RawDecoder(cache: DecodeCache(directory: nil))
        let clock = HybridLogicalClock(node: "nonraw")
        for (index, url) in [jpegURL, heicURL, tiffURL].enumerated() {
            let source = PhotoSource(url: url)
            let decoded = try await decoder.decode(source, rawStage: RawStageParams(), longEdge: 96)
            let inputs = GradeInputs(defaults: decoded.info.defaults, luts: lutStore)
            let amounts = index == 0 ? [0.0, 0.5, 1.0] : [1.0]
            for preset in Self.allBuiltInPresets + lutPresets + [xmpPreset] {
                for amount in amounts {
                    let recipe = Recipe().applying(preset, amount: amount, defaults: decoded.info.defaults, stamp: clock.now())
                    let thumb = ThumbnailRenderer.render(recipe, base: decoded.image, inputs: inputs, longEdge: 64)
                    #expect(thumb != nil, "\(url.lastPathComponent) failed for \(preset.name) @ \(amount)")
                }
            }
        }
        // Also exercise the maximum supported 128³ cube through CIColorCubeWithColorSpace.
        let dim = 128
        let floats = [Float](repeating: 0.5, count: dim * dim * dim * 4)
        let bigData = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        let bigLUT = CubeLUT(title: "Cube 128", dimension: dim, data: bigData, hash: "cube-128")
        var bigRecipe = Recipe()
        bigRecipe.set(.lut, .lut(bigLUT.ref, amount: 1), at: clock.now())
        let graded = GradeGraph.apply(bigRecipe, to: sample, inputs: GradeInputs(defaults: .generic, luts: SingleLUTProvider(lut: bigLUT)))
        #expect(RenderContext.shared.createCGImage(graded, from: graded.extent, format: .RGBA8, colorSpace: RenderContext.displayP3) != nil)
    }

    /// Exercises every built-in preset, camera look, Camera JPEG match, LUTs (2..128),
    /// and XMP preset on every real fixture in Fixtures/ (ARW, RAF, JPG).
    @Test(.enabled(if: !DecodeTests.fixtureFiles.isEmpty))
    func presetsRenderOnAllRealFixtures() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "preset-raw-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let lutStore = LUTStore(directory: dir.appending(path: "LUTs", directoryHint: .isDirectory))
        var lutPresets: [Preset] = []
        for size in [2, 33, 65, 128] {
            let cubeURL = dir.appending(path: "cube-\(size).cube")
            try makeCube(size: size, title: "Cube \(size)").write(to: cubeURL)
            let lut = try lutStore.importCube(from: cubeURL)
            lutPresets.append(Preset(name: lut.title, groups: [.filmLUT], params: [.lut: .lut(lut.ref, amount: 1)]))
        }
        let xmpPreset = try XMPImporter.importPreset(from: try fixture("lightroom_preset.xmp"), fallbackName: "Coastal").preset

        let decoder = RawDecoder(cache: DecodeCache(directory: nil))
        let clock = HybridLogicalClock(node: "raw-safety")
        for url in DecodeTests.fixtureFiles {
            let source = PhotoSource(url: url)
            let decoded = try await decoder.decode(source, rawStage: RawStageParams(), longEdge: 640)
            let aiStore = AIMaskStore(photoKey: source.key, directory: dir.appending(path: "ai", directoryHint: .isDirectory))
            let inputs = GradeInputs(defaults: decoded.info.defaults, luts: lutStore, aiMasks: aiStore)

            var presets = Self.allBuiltInPresets + lutPresets + [xmpPreset]
            if let cameraLook = decoded.info.cameraLook { presets.append(cameraLook) }
            if let cameraJPEG = CameraMatch.cameraJPEG(url) {
                let matched = try CameraMatch.fit(recipe: Recipe(), base: decoded.image, reference: cameraJPEG,
                                                  start: decoded.info.cameraLook, inputs: inputs, gridLongEdge: 96)
                presets.append(matched.preset)
            }

            for preset in presets {
                for amount in [0.0, 0.5, 1.0] {
                    let recipe = Recipe().applying(preset, amount: amount, defaults: decoded.info.defaults, stamp: clock.now())
                    if amount == 1.0 && !recipe.masks.isEmpty {
                        try? await aiStore.prepare(recipe, base: decoded.image)
                    }
                    let thumb = ThumbnailRenderer.render(recipe, base: decoded.image, inputs: inputs, longEdge: 240)
                    #expect(thumb != nil, "\(url.lastPathComponent) failed for \(preset.name) @ \(amount)")
                }
            }
        }
    }

    // MARK: Regression tests for malformed .cube, .xmp, non-finite math, and depth maps

    @Test func cubeRejectsNonFiniteDomainAndValues() throws {
        let baseEntries = "0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n"
        // Regression: NaN/Inf in DOMAIN_MIN crashed resample() with Int(NaN) fatalError.
        for badHeader in [
            "LUT_3D_SIZE 2\nDOMAIN_MIN nan 0 0\nDOMAIN_MAX 1 1 1\n",
            "LUT_3D_SIZE 2\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX inf 1 1\n",
            "LUT_3D_SIZE 2\nDOMAIN_MIN -inf 0 0\nDOMAIN_MAX 1 1 1\n",
        ] {
            #expect(throws: CubeParseError.self) {
                try CubeParser.parse(Data((badHeader + baseEntries).utf8))
            }
        }
        // Non-finite table values are also rejected.
        let nanEntry = "LUT_3D_SIZE 2\nnan 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n"
        #expect(throws: CubeParseError.self) { try CubeParser.parse(Data(nanEntry.utf8)) }

        let infEntry = "LUT_3D_SIZE 2\ninf 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n"
        #expect(throws: CubeParseError.self) { try CubeParser.parse(Data(infEntry.utf8)) }

        // Oversized and undersized LUT dimensions are rejected cleanly.
        #expect(throws: CubeParseError.unsupportedSize(0)) { try CubeParser.parse(Data("LUT_3D_SIZE 0\n".utf8)) }
        #expect(throws: CubeParseError.unsupportedSize(129)) { try CubeParser.parse(Data("LUT_3D_SIZE 129\n".utf8)) }
    }

    @Test func cubeHandlesOddFiniteDomainsAndOutOfRangeEntries() throws {
        // Reversed, equal, huge-span domains and out-of-range RGB values must not crash resample() or render.
        let cases = [
            "LUT_3D_SIZE\t2\nDOMAIN_MIN 1 1 1\nDOMAIN_MAX 0 0 0\n-2 5 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n2 2 2\n",
            "LUT_3D_SIZE 2\nDOMAIN_MIN 0.5 0.5 0.5\nDOMAIN_MAX 0.5 0.5 0.5\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n",
            "LUT_3D_SIZE 2\nDOMAIN_MIN -1e38 -1e38 -1e38\nDOMAIN_MAX 1e38 1e38 1e38\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n",
        ]
        for text in cases {
            let lut = try CubeParser.parse(Data(text.utf8))
            #expect(lut.dimension == 2)
            let store = SingleLUTProvider(lut: lut)
            var recipe = Recipe()
            recipe.set(.lut, .lut(lut.ref, amount: 0.5), at: testClock.now())
            let graded = GradeGraph.apply(recipe, to: solid(0.5, 0.4, 0.3, size: 16), inputs: GradeInputs(defaults: .generic, luts: store))
            #expect(RenderContext.shared.createCGImage(graded, from: graded.extent, format: .RGBA8, colorSpace: RenderContext.displayP3) != nil)
        }
    }

    @Test func xmpSanitizesNonFiniteAndOutOfRangeValues() throws {
        // Regression: NaN wheel hue/sat previously passed into ColorMath.hsvToRGB and crashed Int(h);
        // NaN scalars passed through ParamSpec.clamp; HSL values weren't clamped; NaN curve points broke sort.
        let hostileXMP = #"""
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
        <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
        <rdf:Description xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
            crs:Temperature="NaN"
            crs:Exposure2012="inf"
            crs:Contrast2012="-9999"
            crs:HueAdjustmentRed="999999"
            crs:SaturationAdjustmentBlue="NaN"
            crs:ColorGradeShadowHue="NaN"
            crs:ColorGradeShadowSat="25"
            crs:ColorGradeMidtoneHue="inf"
            crs:ColorGradeMidtoneSat="50"
            crs:ColorGradeHighlightHue="120"
            crs:ColorGradeHighlightSat="-40"
            crs:ColorGradeGlobalHue="45"
            crs:ColorGradeGlobalSat="NaN">
            <crs:ToneCurvePV2012>
                <rdf:Seq>
                    <rdf:li>0, 0</rdf:li>
                    <rdf:li>NaN, 128</rdf:li>
                    <rdf:li>300, -50</rdf:li>
                    <rdf:li>128, 140</rdf:li>
                    <rdf:li>128, 160</rdf:li>
                    <rdf:li>255, 255</rdf:li>
                </rdf:Seq>
            </crs:ToneCurvePV2012>
        </rdf:Description>
        </rdf:RDF>
        </x:xmpmeta>
        """#
        let result = try XMPImporter.importPreset(from: Data(hostileXMP.utf8), fallbackName: "Hostile")
        let recipe = Recipe().applying(result.preset, amount: 1, defaults: .generic, stamp: testClock.now())

        #expect(recipe.scalar(.temperature) == nil)
        #expect(recipe.scalar(.exposure) == nil)
        #expect(recipe.scalar(.contrast) == -100)
        #expect(recipe.scalar(.hsl(.red, .hue)) == 100)
        #expect(recipe.scalar(.hsl(.blue, .saturation)) == nil)
        #expect(recipe[.gradeWheel(.shadows)] == nil)
        #expect(recipe[.gradeWheel(.midtones)] == nil)
        #expect(recipe[.gradeWheel(.highlights)] == nil)
        #expect(recipe[.gradeWheel(.global)] == nil)

        let graded = GradeGraph.apply(recipe, to: solid(0.5, 0.5, 0.5, size: 16), inputs: GradeInputs(defaults: .generic))
        #expect(RenderContext.shared.createCGImage(graded, from: graded.extent, format: .RGBA8, colorSpace: RenderContext.displayP3) != nil)
    }

    @Test func nonFiniteMathAndPresetAmountsNeverCrash() {
        #expect(ColorMath.hsvToRGB(hue: .nan, saturation: 1, value: 1) == (0, 0, 0))
        #expect(ColorMath.hsvToRGB(hue: .infinity, saturation: 1, value: 1) == (0, 0, 0))
        #expect(ColorMath.wheelPolar(x: .nan, y: .infinity) == (0, 0))
        #expect(WheelPolar(x: .nan, y: .nan).strength == 0)
        #expect(WheelPolar.wrap(.nan) == 0)
        #expect(WheelPolar.clampedToDisc(x: .infinity, y: .nan) == (0, 0))

        for spec in ParamCatalog.all where spec.range != nil {
            #expect(spec.clamp(.nan).isFinite, "clamp(nan) was non-finite for \(spec.key)")
            #expect(spec.clamp(.infinity).isFinite, "clamp(+inf) was non-finite for \(spec.key)")
            #expect(spec.clamp(-.infinity).isFinite, "clamp(-inf) was non-finite for \(spec.key)")
        }

        let curve = ToneCurveSampler.sample([
            CurvePoint(x: .nan, y: 0.5),
            CurvePoint(x: .infinity, y: -.infinity),
            CurvePoint(x: 0.5, y: 0.6),
            CurvePoint(x: 0.5, y: 0.7),
        ])
        #expect(curve.count == 256)
        #expect(curve.allSatisfy { $0.isFinite })

        let badPreset = Preset(name: "Bad", groups: [.light, .color, .grade, .filmLUT], params: [
            .exposure: .scalar(.nan),
            .contrast: .scalar(.infinity),
            .gradeWheel(.shadows): .point(x: .nan, y: 0.5),
            .toneCurve: .curve([CurvePoint(x: .nan, y: 0.5), CurvePoint(x: 0.5, y: .infinity)]),
        ])
        for amount in [Double.nan, .infinity, -.infinity, -1, 0, 0.5, 1, 1.5, 10] {
            let applied = Recipe().applying(badPreset, amount: amount, defaults: .generic, stamp: testClock.now())
            let graded = GradeGraph.apply(applied, to: solid(0.5, 0.5, 0.5, size: 16), inputs: GradeInputs(defaults: .generic))
            #expect(RenderContext.shared.createCGImage(graded, from: graded.extent, format: .RGBA8, colorSpace: RenderContext.displayP3) != nil)
        }
    }

    @Test func depthEstimatorHandlesNonFiniteDisparityPixels() throws {
        // Regression: NaN/Inf in disparity pixel buffer crashed UInt16(...) conversion.
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 4, 4, kCVPixelFormatType_OneComponent32Float, nil, &buffer)
        let pb = try #require(buffer)
        CVPixelBufferLockBaseAddress(pb, [])
        let base = try #require(CVPixelBufferGetBaseAddress(pb)).assumingMemoryBound(to: Float.self)
        let stride = CVPixelBufferGetBytesPerRow(pb) / MemoryLayout<Float>.size
        for y in 0..<4 {
            for x in 0..<4 {
                if x == 0 && y == 0 { base[y * stride + x] = .nan }
                else if x == 1 && y == 0 { base[y * stride + x] = .infinity }
                else if x == 2 && y == 0 { base[y * stride + x] = -.infinity }
                else { base[y * stride + x] = Float(x + y) / 6 }
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        let image = try DepthEstimator.distance(fromDisparity: pb)
        #expect(image.extent.width == 4 && image.extent.height == 4)
    }

    private struct SingleLUTProvider: LUTProvider {
        let lut: CubeLUT
        func lut(for ref: LUTRef) -> CubeLUT? { ref == lut.ref ? lut : nil }
    }
}
