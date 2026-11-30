import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import EditorCore

/// How close each camera look, rendered from the RAW, comes to the camera's own JPEG
/// (the preview embedded in the RAW). Set EDITORCORE_RAW_FIXTURES to a folder of RAWs
/// and CAMERA_LOOK_CHECK to a folder for the side-by-side images, then read the
/// "LOOKMATCH" lines.
@Suite(.serialized) struct CameraLookMatchTests {
    static var outputDirectory: URL? {
        ProcessInfo.processInfo.environment["CAMERA_LOOK_CHECK"].map { URL(fileURLWithPath: $0) }
    }

    @Test(.enabled(if: outputDirectory != nil && !DecodeTests.fixtureFiles.isEmpty))
    func compareWithEmbeddedJPEG() async throws {
        let out = try #require(Self.outputDirectory)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let decoder = RawDecoder(cache: DecodeCache(directory: nil))
        for url in DecodeTests.fixtureFiles where ["arw", "raf"].contains(url.pathExtension.lowercased()) {
            guard let camera = CameraMatch.cameraJPEG(url, maxPixelSize: 4096) else {
                print("LOOKMATCH \(url.lastPathComponent): no embedded preview")
                continue
            }
            let source = PhotoSource(url: url)
            let info = try await decoder.info(for: source)
            let base = try await decoder.decode(source, rawStage: RawStageParams(), longEdge: max(camera.width, camera.height)).image
            let inputs = GradeInputs(defaults: info.defaults)
            let plain = try #require(ThumbnailRenderer.render(Recipe(), base: base, inputs: inputs, longEdge: CGFloat(max(camera.width, camera.height))))
            let lookName = info.cameraLook?.name ?? "none"
            let looked = info.cameraLook.map { Recipe().applying($0, amount: 1, defaults: info.defaults, stamp: testClock.now()) } ?? Recipe()
            let ours = try #require(ThumbnailRenderer.render(looked, base: base, inputs: inputs, longEdge: CGFloat(max(camera.width, camera.height))))

            let reference = LabGrid(camera, width: 404, height: 270)
            for (label, image) in [("no look", plain), ("look \(lookName)", ours)] {
                let lab = LabGrid(image, width: 404, height: 270)
                print(String(format: "LOOKMATCH %@ %@: ΔE2000 pixel %.2f block %.2f · camera L%.1f a%.1f b%.1f · ours L%.1f a%.1f b%.1f · Δ L%+.1f a%+.1f b%+.1f · chroma camera %.1f ours %.1f",
                             url.lastPathComponent, label, reference.pixelError(against: lab), reference.blockError(against: lab),
                             reference.mean.L, reference.mean.a, reference.mean.b, lab.mean.L, lab.mean.a, lab.mean.b,
                             lab.mean.L - reference.mean.L, lab.mean.a - reference.mean.a, lab.mean.b - reference.mean.b,
                             reference.meanChroma, lab.meanChroma))
            }
            try Self.sideBySide([camera, plain, ours]).write(to: out.appending(path: url.deletingPathExtension().lastPathComponent + "-camera-plain-look.jpg"))
        }
    }

    /// Fits a Sony look's preset to the camera's JPEG of a fixture shot in that look
    /// with `CameraMatch`, and prints the fitted parameters, to retune a built-in look.
    /// Set CAMERA_LOOK_TUNE to the look's code (e.g. FL) and EDITORCORE_RAW_FIXTURES to
    /// a folder holding a RAW shot in it.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CAMERA_LOOK_TUNE"] != nil && !DecodeTests.fixtureFiles.isEmpty))
    func tuneLookToEmbeddedJPEG() async throws {
        let code = ProcessInfo.processInfo.environment["CAMERA_LOOK_TUNE"]!
        let decoder = RawDecoder(cache: DecodeCache(directory: nil))
        var found: (URL, SourceInfo)?
        for url in DecodeTests.fixtureFiles {
            let info = try await decoder.info(for: PhotoSource(url: url))
            if info.sonyLook?.look == code { found = (url, info); break }
        }
        let (url, info) = try #require(found, "no fixture shot in \(code)")
        let settings = try #require(info.sonyLook)
        let camera = try #require(CameraMatch.cameraJPEG(url))
        let base = try await decoder.decode(PhotoSource(url: url), rawStage: RawStageParams(), longEdge: 808).image
        let start = try #require(SonyLooks.cameraPreset(for: settings))
        let result = try CameraMatch.fit(recipe: Recipe(), base: base, reference: camera, start: start,
                                         inputs: GradeInputs(defaults: info.defaults), gridLongEdge: 404)
        print(String(format: "LOOKTUNE %@ block ΔE2000 %.3f → %.3f in %d renders", code, result.startError, result.error, result.renders))
        for key in result.preset.params.keys.sorted() {
            print("LOOKTUNE \(code) param \(key.rawValue) = \(result.preset.params[key]!)")
        }
    }

    /// Images next to each other at the first one's height, as JPEG data.
    static func sideBySide(_ images: [CGImage]) throws -> Data {
        let height = images[0].height
        let widths = images.map { Int(Double($0.width) * Double(height) / Double($0.height)) }
        let gap = 16
        let context = try #require(CGContext(data: nil, width: widths.reduce(0, +) + gap * (images.count - 1), height: height,
                                             bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: height))
        var x = 0
        for (image, width) in zip(images, widths) {
            context.draw(image, in: CGRect(x: x, y: 0, width: width, height: height))
            x += width + gap
        }
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
