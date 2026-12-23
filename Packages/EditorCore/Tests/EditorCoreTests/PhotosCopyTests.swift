import CoreImage
import Foundation
import Testing
@testable import EditorCore

@Suite struct PhotosCopyTests {
    @Test func recipeFallsBackToTheDefaultForWhatItDoesNotSet() {
        let fallback = PhotosCopy(maxMegapixels: 24, quality: 0.8)
        var recipe = Recipe()
        #expect(recipe.photosCopy(fallback: fallback) == fallback)
        #expect(!recipe.hasOwnPhotosCopy)
        recipe.setScalar(.photosMaxMegapixels, 12, at: testClock.now())
        #expect(recipe.photosCopy(fallback: fallback) == PhotosCopy(maxMegapixels: 12, quality: 0.8))
        // An explicit 0 is full size, even when the default is smaller.
        recipe.setScalar(.photosMaxMegapixels, 0, at: testClock.now())
        recipe.setScalar(.photosQuality, 0.95, at: testClock.now())
        #expect(recipe.photosCopy(fallback: fallback) == PhotosCopy(maxMegapixels: 0, quality: 0.95))
        #expect(recipe.hasOwnPhotosCopy)
        recipe.setScalar(.photosQuality, 0.1, at: testClock.now())
        #expect(recipe.photosCopy(fallback: fallback).quality == PhotosCopy.qualityRange.lowerBound, "clamped")
    }

    @Test func survivesEncodeAndDecode() throws {
        var recipe = Recipe()
        recipe.setScalar(.photosMaxMegapixels, 16, at: testClock.now())
        recipe.setScalar(.photosQuality, 0.75, at: testClock.now())
        let decoded = try RecipeCodec.decode(RecipeCodec.encode(recipe))
        #expect(decoded == recipe)
        #expect(decoded.photosCopy(fallback: .full) == PhotosCopy(maxMegapixels: 16, quality: 0.75))
    }

    @Test func pastesOnlyWhenTicked() {
        var source = Recipe()
        source.setScalar(.exposure, 1, at: testClock.now())
        source.setScalar(.photosMaxMegapixels, 12, at: testClock.now())
        source.setScalar(.photosQuality, 0.8, at: testClock.now())
        let clip = RecipeClip(recipe: source, sourceName: "a", sourceDefaults: .generic)
        #expect(!PasteGroup.defaultSelection.contains(.photosCopy))
        #expect(Set(PasteGroup.photosCopy.keys) == [.photosMaxMegapixels, .photosQuality])

        let look = Recipe().pasting(clip, groups: PasteGroup.defaultSelection, mode: .set, targetDefaults: .generic, stamp: testClock.now())
        #expect(look.scalar(.exposure) == 1)
        #expect(!look.hasOwnPhotosCopy)

        for mode in PasteMode.allCases {
            var target = Recipe()
            target.setScalar(.photosMaxMegapixels, 24, at: testClock.now())
            let pasted = target.pasting(clip, groups: [.photosCopy], mode: mode, targetDefaults: .generic, stamp: testClock.now())
            #expect(pasted.photosCopy(fallback: .full) == PhotosCopy(maxMegapixels: 12, quality: 0.8), "\(mode) copies the values as they are")
            #expect(pasted.scalar(.exposure) == nil)
        }
    }

    @Test func outputSize() {
        let full = CGSize(width: 9504, height: 6336)
        #expect(PhotosCopy.full.outputSize(full: full) == full)
        let twelve = PhotosCopy(maxMegapixels: 12).outputSize(full: full)
        #expect(abs(twelve.width * twelve.height / 1e6 - 12) < 0.1)
        #expect(abs(twelve.width / twelve.height - 1.5) < 0.01)
        #expect(PhotosCopy(maxMegapixels: 100).outputSize(full: full) == full, "never larger than the photo")
    }

    @Test func savesAreCappedToTheMaximumSize() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "big.jpg")
        try #require(RenderContext.shared.jpegRepresentation(of: solid(0.5, 0.4, 0.3, size: 2000), colorSpace: RenderContext.sRGB)).write(to: url)
        let decoder = RawDecoder(cache: DecodeCache(directory: nil))
        func size(_ recipe: Recipe, _ copy: PhotosCopy) async throws -> CGSize {
            let data = try await Exporter.render(source: PhotoSource(url: url), recipe: recipe, luts: nil, options: copy.exportOptions(), decoder: decoder)
            return try #require(CIImage(data: data)).extent.size
        }
        #expect(try await size(Recipe(), .full) == CGSize(width: 2000, height: 2000))
        let capped = try await size(Recipe(), PhotosCopy(maxMegapixels: 1))
        #expect(abs(capped.width - 1000) <= 1 && abs(capped.height - 1000) <= 1)
        // The cap applies to the cropped size: half the width is 2 MP, so 1 MP is 707 × 1414.
        var cropped = Recipe()
        cropped.set(.crop, .crop(CropGeometry(rect: NormalizedRect(x: 0, y: 0, width: 0.5, height: 1))), at: testClock.now())
        let croppedSize = try await size(cropped, PhotosCopy(maxMegapixels: 1))
        #expect(abs(croppedSize.width - 707) <= 2 && abs(croppedSize.height - 1414) <= 2)
        #expect(try await size(Recipe(), PhotosCopy(maxMegapixels: 10)) == CGSize(width: 2000, height: 2000), "never upscaled")
    }

    /// A crop whose long edge runs along the photo's short side, such as a portrait
    /// crop of a landscape photo, still comes out at the size asked for. The decode
    /// used to be sized by the crop's largest fraction of a side, which made a 4:5
    /// crop of a 3:2 photo come out at two thirds of the asked-for long edge.
    @Test func portraitCropOfALandscapePhotoKeepsTheAskedForSize() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "wide.jpg")
        let landscape = solid(0.5, 0.4, 0.3, size: 3000).cropped(to: CGRect(x: 0, y: 0, width: 3000, height: 2000))
        try #require(RenderContext.shared.jpegRepresentation(of: landscape, colorSpace: RenderContext.sRGB)).write(to: url)
        let decoder = RawDecoder(cache: DecodeCache(directory: nil))
        func size(_ recipe: Recipe, _ options: ExportOptions) async throws -> CGSize {
            let data = try await Exporter.render(source: PhotoSource(url: url), recipe: recipe, luts: nil, options: options, decoder: decoder)
            return try #require(CIImage(data: data)).extent.size
        }
        // Half the width at full height: 1500 × 2000 pixels, portrait.
        var portrait = Recipe()
        portrait.set(.crop, .crop(CropGeometry(rect: NormalizedRect(x: 0.25, y: 0, width: 0.5, height: 1))), at: testClock.now())

        let byEdge = try await size(portrait, ExportOptions(longEdge: 1000))
        #expect(abs(byEdge.width - 750) <= 2 && abs(byEdge.height - 1000) <= 2, "got \(byEdge)")

        // 1 MP of a 3:4 crop is 866 × 1155.
        let byMegapixels = try await size(portrait, PhotosCopy(maxMegapixels: 1).exportOptions())
        #expect(abs(byMegapixels.width - 866) <= 2 && abs(byMegapixels.height - 1155) <= 2, "got \(byMegapixels)")

        // The same holds for a wide crop of a portrait-shaped frame, made by stretching.
        var stretched = Recipe()
        stretched.setScalar(.perspectiveStretchVertical, 100, at: testClock.now())  // 3000 × 4000
        stretched.set(.crop, .crop(CropGeometry(rect: NormalizedRect(x: 0, y: 0.25, width: 1, height: 0.5))), at: testClock.now())
        let wide = try await size(stretched, ExportOptions(longEdge: 1200))
        #expect(abs(wide.width - 1200) <= 2 && abs(wide.height - 800) <= 2, "got \(wide)")
    }

    @Test func decodeEdgeFollowsTheCropsLongEdgeInPixels() {
        let native = CGSize(width: 6000, height: 4000)
        #expect(Exporter.decodeLongEdge(forOutput: 2000, recipe: Recipe(), native: native) == 2000)
        // A 4:5 crop at full height: 3200 × 4000, its long edge along the photo's short side.
        var portrait = Recipe()
        portrait.set(.crop, .crop(CropGeometry(rect: NormalizedRect(x: 0, y: 0, width: 3200.0 / 6000, height: 1))), at: testClock.now())
        #expect(Exporter.decodeLongEdge(forOutput: 2000, recipe: portrait, native: native) == 3000)
        // A landscape crop of half of each side: 3000 × 2000.
        var half = Recipe()
        half.set(.crop, .crop(CropGeometry(rect: NormalizedRect(x: 0, y: 0, width: 0.5, height: 0.5))), at: testClock.now())
        #expect(Exporter.decodeLongEdge(forOutput: 1500, recipe: half, native: native) == 3000)
        // A sliver never asks for more than 20× the output.
        var sliver = Recipe()
        sliver.set(.crop, .crop(CropGeometry(rect: NormalizedRect(x: 0, y: 0, width: 0.01, height: 0.01))), at: testClock.now())
        #expect(Exporter.decodeLongEdge(forOutput: 100, recipe: sliver, native: native) == 2000)
    }
}

/// Renders written to temporary files for sharing and saving to Photos.
@Suite struct TemporaryExportTests {
    /// Two renders named after the same original (the same photo saved twice at
    /// different sizes, or two folders' DSC00001) used to share one file, so one job
    /// could hand Photos the other's image, or find its file deleted under it.
    @Test func rendersWithTheSameNameNeverShareAFile() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "DSC00001.jpg")
        try #require(RenderContext.shared.jpegRepresentation(of: solid(0.2, 0.2, 0.2, size: 64), colorSpace: RenderContext.sRGB)).write(to: url)
        let source = PhotoSource(url: url)
        var bright = Recipe()
        bright.setScalar(.exposure, 2, at: testClock.now())
        async let dark = Exporter.renderToFile(source: source, recipe: Recipe(), luts: nil, options: ExportOptions(format: .jpeg), baseName: "DSC00001")
        async let light = Exporter.renderToFile(source: source, recipe: bright, luts: nil, options: ExportOptions(format: .jpeg), baseName: "DSC00001")
        let (first, second) = try await (dark, light)
        #expect(first != second)
        #expect(first.lastPathComponent == "DSC00001.jpg" && second.lastPathComponent == "DSC00001.jpg", "still named after the original")
        let darkPixel = pixel(try #require(CIImage(contentsOf: first)), x: 32, y: 32)
        let lightPixel = pixel(try #require(CIImage(contentsOf: second)), x: 32, y: 32)
        #expect(lightPixel.x > darkPixel.x + 0.2, "each file holds its own render")

        // Done with one, the other is still there.
        Exporter.removeTemporaryExport(first)
        #expect(!FileManager.default.fileExists(atPath: first.deletingLastPathComponent().path))
        #expect(FileManager.default.fileExists(atPath: second.path))
        Exporter.removeTemporaryExport(second)
    }
}
