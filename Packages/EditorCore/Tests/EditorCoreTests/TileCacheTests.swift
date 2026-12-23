import CoreImage
import Foundation
import Testing
@testable import EditorCore

@Suite struct TileCacheTests {
    /// A horizontal and vertical ramp, so any misplaced tile shows.
    private func ramp(width: CGFloat, height: CGFloat) -> CIImage {
        let red = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: width, y: 0),
            "inputColor0": CIColor(red: 0, green: 0, blue: 0), "inputColor1": CIColor(red: 1, green: 0, blue: 0),
        ])!.outputImage!
        let green = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 0, y: height),
            "inputColor0": CIColor(red: 0, green: 0, blue: 0), "inputColor1": CIColor(red: 0, green: 1, blue: 0),
        ])!.outputImage!
        return red.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: green])
            .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
    }

    @Test func keysCoverTheRequestedArea() {
        let cache = TileCache(source: ramp(width: 3000, height: 2000), level: 1) {}
        let keys = cache.keys(covering: CGRect(x: 1000, y: 500, width: 100, height: 100))
        #expect(keys == [.init(column: 0, row: 0), .init(column: 1, row: 0)])
        #expect(cache.keys(covering: CGRect(x: 5000, y: 0, width: 10, height: 10)).isEmpty)
        // Edge tiles are clipped to the image.
        #expect(cache.rect(for: .init(column: 2, row: 1)) == CGRect(x: 2048, y: 1024, width: 952, height: 976))
    }

    @Test func decodedTilesMatchTheSourceAndFallbackFillsTheRest() async throws {
        let source = ramp(width: 3000, height: 2000)
        let arrived = AsyncStream<Void>.makeStream()
        let cache = TileCache(source: source, level: 1) { arrived.continuation.yield() }
        // Pixels well outside any tile come from the fallback, enlarged.
        let fallback = CIImage(color: CIColor(red: 0, green: 0, blue: 1)).cropped(to: CGRect(x: 0, y: 0, width: 300, height: 200))
        cache.request(CGRect(x: 1100, y: 1100, width: 200, height: 200))  // One tile: column 1, row 1.
        var count = 0
        for await _ in arrived.stream {
            count += 1
            if cache.pendingCount == 0 { break }
        }
        #expect(count == 1)
        let composed = cache.image(over: fallback)
        #expect(composed.extent == source.extent)
        let inside = pixel(composed, x: 1500, y: 1500), expected = pixel(source, x: 1500, y: 1500)
        #expect(abs(inside.x - expected.x) < 0.01 && abs(inside.y - expected.y) < 0.01 && inside.z < 0.01)
        let outside = pixel(composed, x: 100, y: 100)
        #expect(outside.z > 0.99 && outside.x < 0.01)
    }

    /// A tile that fails even after its retry is skipped from then on. The editor asks
    /// for the visible tiles again on every frame, including the one the failure
    /// triggers, which used to start the same failing decode over and over.
    @Test func aTileThatKeepsFailingIsNotRetriedForever() async throws {
        let attempts = Counter()
        let (arrived, arrival) = AsyncStream<Void>.makeStream()
        let cache = TileCache(source: ramp(width: 3000, height: 2000), level: 1, render: { _ in
            attempts.increment()
            throw DecodeError.renderFailed
        }) { arrival.yield() }
        let area = CGRect(x: 1100, y: 1100, width: 200, height: 200)  // One tile.
        cache.request(area)
        var arrivals = arrived.makeAsyncIterator()
        _ = await arrivals.next()
        #expect(attempts.value == 2, "a decode and its retry")
        // The frame that follows asks for the same area, as the editor's does.
        cache.request(area)
        try await Task.sleep(for: .milliseconds(800))
        #expect(attempts.value == 2, "asked for the failed tile again")
        #expect(cache.pendingCount == 0, "still loading detail")

        // A memory warning gives it another chance.
        cache.trim()
        cache.request(area)
        _ = await arrivals.next()
        #expect(attempts.value == 4)
    }

    @Test func requestsAreCappedToTheLimitNearestTheMiddle() async {
        let cache = TileCache(source: ramp(width: 8192, height: 8192), level: 1, limit: 4) {}
        cache.request(CGRect(x: 0, y: 0, width: 8192, height: 8192))
        #expect(cache.pendingCount <= 4)
        cache.cancelAll()
    }

    @Test func proxyKeepsAspectAndContent() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
        try RenderContext.shared.writePNGRepresentation(of: ramp(width: 2560, height: 1707), to: url, format: .RGBA8,
                                                        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = RawDecoder(cache: DecodeCache(directory: nil))
        let decoded = try await decoder.decode(PhotoSource(url: url), rawStage: RawStageParams(), longEdge: 2560)
        let small = try decoded.downscaled(toLongEdge: 640)
        #expect(small.size == CGSize(width: 640, height: 427))
        // Same content as the decode at the same relative spot.
        let middle = pixel(small.image, x: 320, y: 213), reference = pixel(decoded.image, x: 1280, y: 853)
        #expect(abs(middle.x - reference.x) < 0.02 && abs(middle.y - reference.y) < 0.02)
    }

    @Test func fractionalExtentRendersIntegralEdgeTilesWithoutDropping() async throws {
        // Odd dimensions scaled to 0.5× via Lanczos can produce fractional extents;
        // TileCache must round cleanly and never produce 0-width edge tiles.
        let source = ramp(width: 2051, height: 1027)
            .clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: 0.5, kCIInputAspectRatioKey: 1])
            .cropped(to: CGRect(x: 0, y: 0, width: 1025.5, height: 513.5))
        let arrived = AsyncStream<Void>.makeStream()
        let gate = RenderGate()
        let cache = TileCache(source: source, level: 0.5, limit: 8, gate: gate) { arrived.continuation.yield() }
        cache.request(cache.extent)
        for await _ in arrived.stream {
            if cache.pendingCount == 0 { break }
        }
        #expect(cache.cachedCount == cache.keys(covering: cache.extent).count)
        let composed = cache.image(over: ramp(width: 640, height: 320))
        #expect(composed.extent == cache.extent)
        let edge = pixel(composed, x: cache.extent.maxX - 2, y: cache.extent.midY)
        let expected = pixel(source, x: cache.extent.maxX - 2, y: cache.extent.midY)
        #expect(abs(edge.x - expected.x) < 0.02 && abs(edge.y - expected.y) < 0.02 && abs(edge.w - 1) < 0.01,
                "edge=\(edge) expected=\(expected) extent=\(cache.extent) source=\(source.extent)")
    }

    @Test func gradedFullResTilesMatch2560PreviewWithoutCrushing() async throws {
        // Simulates zooming past 40% (switching from a 2560 px base to a 6000 px TileCache)
        // with Tone + Clarity + Dehaze + Retouch active: tones and blacks must stay aligned.
        let full = ramp(width: 6000, height: 4000)
        let base = ramp(width: 2560, height: 1707)
        let arrived = AsyncStream<Void>.makeStream()
        let cache = TileCache(source: full, level: 1, limit: 8, gate: RenderGate()) { arrived.continuation.yield() }
        cache.request(CGRect(x: 2400, y: 1400, width: 1200, height: 1200))
        for await _ in arrived.stream {
            if cache.pendingCount == 0 { break }
        }
        var recipe = Recipe()
        let stamp = HLCStamp(millis: 1, node: "test")
        recipe.set(.exposure, .scalar(0.35), at: stamp)
        recipe.set(.contrast, .scalar(20), at: stamp)
        recipe.set(.shadows, .scalar(25), at: stamp)
        recipe.set(.blacks, .scalar(-10), at: stamp)
        recipe.set(.clarity, .scalar(25), at: stamp)
        recipe.set(.dehaze, .scalar(15), at: stamp)
        let spot = RetouchSpot(
            order: 0, kind: .clone,
            strokes: [BrushStroke(points: [NormalizedPoint(x: 0.2, y: 0.2)], radius: 0.02)],
            sourceOffset: NormalizedPoint(x: 0.05, y: 0)
        )
        recipe.set(.retouch(spot.id), .retouch(spot), at: stamp)

        var baseInputs = GradeInputs(defaults: .generic)
        baseInputs.presenceGuide = ramp(width: 1280, height: 853)
        let gradedBase = GradeGraph.apply(recipe, to: base, inputs: baseInputs)

        var tiledInputs = GradeInputs(defaults: .generic)
        tiledInputs.presenceGuide = base
        let gradedTiled = GradeGraph.apply(recipe, to: cache.image(over: base), inputs: tiledInputs)

        let pBase = pixel(gradedBase, x: 1280, y: 853)
        let pTile = pixel(gradedTiled, x: 3000, y: 2000)
        #expect(abs(pBase.x - pTile.x) < 0.03 && abs(pBase.y - pTile.y) < 0.03 && abs(pBase.z - pTile.z) < 0.03,
                "pBase=\(pBase) pTile=\(pTile)")
    }

    @Test(.enabled(if: !DecodeTests.fixtureFiles.isEmpty)) func realRAWTilesPast40PercentMatchBaseDecode() async throws {
        let raws = DecodeTests.fixtureFiles.filter { ["arw", "raf"].contains($0.pathExtension.lowercased()) }.prefix(2)
        for url in raws {
            let decoder = RawDecoder(cache: DecodeCache(directory: nil))
            let source = PhotoSource(url: url, key: UUID().uuidString)
            let base = try await decoder.decode(source, rawStage: RawStageParams(), longEdge: 2560)
            let nativeLong = max(base.info.nativeSize.width, base.info.nativeSize.height)
            for level in [0.5, 1.0] {
                let longEdge = level < 1 ? Int(nativeLong * level) : nil
                let (lazy, _) = try await decoder.lazyImage(source, rawStage: RawStageParams(), longEdge: longEdge)
                let arrived = AsyncStream<Void>.makeStream()
                let cache = TileCache(source: lazy, level: level, limit: 8, gate: RenderGate()) { arrived.continuation.yield() }
                let mid = CGRect(x: cache.extent.midX - 128, y: cache.extent.midY - 128, width: 256, height: 256)
                cache.request(mid)
                for await _ in arrived.stream {
                    if cache.pendingCount == 0 { break }
                }
                #expect(cache.cachedCount >= 1)
                let composed = cache.image(over: base.image)
                let tileSample = pixel(composed, x: cache.extent.midX, y: cache.extent.midY)
                let baseSample = pixel(base.image, x: base.image.extent.midX, y: base.image.extent.midY)
                #expect(abs(tileSample.x - baseSample.x) < 0.08 && abs(tileSample.y - baseSample.y) < 0.08 && abs(tileSample.z - baseSample.z) < 0.08,
                        "\(url.lastPathComponent) level \(level): tile \(tileSample) vs base \(baseSample)")
            }
        }
    }
}
