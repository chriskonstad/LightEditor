import CoreImage
import Foundation
import Testing
@testable import EditorCore

/// RAWs keep what the plain decode clips (`HighlightHeadroom`): below white a photo
/// decodes as it always did, and past white there's detail for Highlights to bring back.
@Suite struct HighlightHeadroomTests {
    private static let p3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!

    private static func p3Pixels(_ image: CIImage) -> [SIMD4<Float>] {
        let bounds = image.extent.integral
        var buffer = [SIMD4<Float>](repeating: .zero, count: Int(bounds.width) * Int(bounds.height))
        buffer.withUnsafeMutableBytes {
            RenderContext.shared.render(image, toBitmap: $0.baseAddress!, rowBytes: Int(bounds.width) * 16, bounds: bounds, format: .RGBAf, colorSpace: p3)
        }
        return buffer
    }

    @Test func kernelMatchesTheTable() {
        let values = (0..<300).map { Float($0) / 100 }
        let row = values.map { SIMD4<Float>($0, $0 * 0.5, $0 * 0.25, 1) }
        let bounds = CGRect(x: 0, y: 0, width: row.count, height: 1)
        let image = CIImage(bitmapData: row.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: row.count * 16,
                            size: bounds.size, format: .RGBAf, colorSpace: Self.p3)
        let out = Self.p3Pixels(HighlightHeadroom.apply(image))
        for (input, output) in zip(row, out) {
            for c in 0..<3 {
                let expected = HighlightHeadroom.shoulder(Double(input[c]))
                #expect(abs(Double(output[c]) - expected) < 2e-3, "\(input[c]) → \(output[c]), table \(expected)")
            }
        }
        // Smooth and rising, and white at about 1.3.
        let curve = stride(from: 0.0, through: 3, by: 0.01).map(HighlightHeadroom.shoulder)
        #expect(zip(curve, curve.dropFirst()).allSatisfy { $1 > $0 })
        #expect(abs(HighlightHeadroom.shoulder(1.3) - 1.01) < 0.015)
    }

    static var raws: [URL] {
        guard let path = ProcessInfo.processInfo.environment["EDITORCORE_RAW_FIXTURES"] else { return [] }
        let urls = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil)) ?? []
        return urls.filter { ["arw", "raf"].contains($0.pathExtension.lowercased()) }.sorted { $0.path < $1.path }
    }

    /// Against the plain decode with the same decoder: every pixel it doesn't clip is as
    /// it was, and what it clips keeps detail.
    @Test(.enabled(if: !raws.isEmpty), arguments: raws) func matchesThePlainDecode(_ url: URL) async throws {
        let decoder = RawDecoder(cache: DecodeCache(directory: nil))
        let source = PhotoSource(url: url)
        let info = try await decoder.info(for: source)
        let stage = RawStageParams(decoderVersion: info.decoderVersion)
        let (ours, _) = try await decoder.lazyImage(source, rawStage: stage, longEdge: 1200)
        let raw = try #require(CIRAWFilter(imageURL: url))
        raw.decoderVersion = CIRAWDecoderVersion(rawValue: info.decoderVersion)
        if raw.decoderVersion == .version9 {
            let box = UncheckedBox(raw)
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
                _ = box.value.downloadResources(timeout: 120) { error in if let error { done.resume(throwing: error) } else { done.resume() } }
            }
        }
        raw.scaleFactor = Float(1200 / max(raw.nativeSize.width, raw.nativeSize.height))
        let plain = try #require(raw.outputImage)
        let a = Self.p3Pixels(ours), b = Self.p3Pixels(plain)
        try #require(a.count == b.count)
        var differences: [Float] = [], clippedOurs: [Float] = []
        for (x, y) in zip(a, b) {
            if max(y.x, y.y, y.z) < 0.995 {
                for c in 0..<3 { differences.append(abs(x[c] - y[c])) }
            } else if min(y.x, y.y, y.z) >= 0.995 {
                clippedOurs.append(max(x.x, x.y, x.z))
            }
        }
        if clippedOurs.count > 1000 {
            // Highlights −100 brings the area the plain decode clips into view, with detail.
            var recipe = Recipe()
            recipe.setScalar(.highlights, -100, at: testClock.now())
            let graded = Self.p3Pixels(GradeGraph.apply(recipe, to: ours, inputs: GradeInputs(defaults: info.defaults)))
            var recovered: [Float] = []
            for (out, before) in zip(graded, b) where min(before.x, before.y, before.z) >= 0.995 {
                let luminance: Float = 0.2290 * out.x + 0.6917 * out.y + 0.0793 * out.z
                recovered.append(min(luminance, 1))
            }
            let m: Float = recovered.reduce(0, +) / Float(recovered.count)
            var variance: Float = 0
            for value in recovered { variance += (value - m) * (value - m) }
            let spread = (variance / Float(recovered.count)).squareRoot()
            #expect(m < 0.95 && spread > 0.015, "\(url.lastPathComponent): at Highlights −100 the clipped area is \(m) ± \(spread)")
        }
        differences.sort()
        let mean = differences.reduce(0, +) / Float(differences.count)
        let p99 = differences[differences.count * 99 / 100]
        #expect(mean < 0.0025 && p99 < 0.015, "\(url.lastPathComponent): unclipped pixels differ by \(mean) on average, \(p99) at the 99th percentile")
        if clippedOurs.count > 1000 {
            let m = clippedOurs.reduce(0, +) / Float(clippedOurs.count)
            let spread = (clippedOurs.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Float(clippedOurs.count)).squareRoot()
            #expect(spread > 0.02, "\(url.lastPathComponent): what the plain decode clips is flat here too (\(spread))")
        }
    }
}
