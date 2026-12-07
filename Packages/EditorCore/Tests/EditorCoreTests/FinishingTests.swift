import CoreImage
import Foundation
import Testing
@testable import EditorCore

@Suite struct FinishingTests {
    static func bordered(_ edit: (inout Recipe) -> Void = { _ in }) -> Recipe {
        var recipe = Recipe()
        recipe.setScalar(.borderWidth, 5, at: testClock.now())
        edit(&recipe)
        return recipe
    }

    static let mark = Watermark(text: "© Test", position: .bottomLeft, color: SRGBColor(red: 1, green: 0.5, blue: 0))

    // MARK: Codec

    @Test func roundTripsEveryFinishingValue() throws {
        let recipe = Self.bordered { recipe in
            recipe.setScalar(.borderBottom, 12, at: testClock.now())
            recipe.set(.borderColor, .color(.black), at: testClock.now())
            recipe.set(.borderCanvas, .aspect(AspectRatio(4, 5)), at: testClock.now())
            recipe.set(.watermark, .watermark(Self.mark), at: testClock.now())
            recipe.setScalar(.watermarkSize, 6, at: testClock.now())
            recipe.setScalar(.watermarkOpacity, 50, at: testClock.now())
            recipe.setScalar(.watermarkMargin, 2, at: testClock.now())
        }
        let data = try RecipeCodec.encode(recipe)
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains(#""finish.border.canvas":{"canvas":"4:5"}"#))
        #expect(json.contains(#""finish.border.color":{"rgb":[0,0,0]}"#))
        #expect(json.contains(#""schemaVersion":1"#))
        let decoded = try RecipeCodec.decode(data)
        #expect(decoded.params == recipe.params)
        #expect(decoded.stamps == recipe.stamps)
        #expect(decoded[.watermark] == .watermark(Self.mark))
    }

    /// Output settings are a separate block, not part of the look's params, so older
    /// readers (another device, a remote phone) skip them and still read the look.
    @Test func outputSettingsAreStoredInTheirOwnBlock() throws {
        let recipe = Self.bordered {
            $0.setScalar(.exposure, 0.5, at: testClock.now())
            $0.set(.watermark, .watermark(Self.mark), at: testClock.now())
        }
        let object = try #require(try JSONSerialization.jsonObject(with: RecipeCodec.encode(recipe)) as? [String: Any])
        let params = try #require(object["params"] as? [String: Any])
        let output = try #require(object["output"] as? [String: Any])
        #expect(params.keys.sorted() == ["light.exposure"])
        #expect((output["params"] as? [String: Any])?.keys.sorted() == ["finish.border.width", "finish.watermark"])
        #expect((output["stamps"] as? [String: Any])?.count == 2)

        // An edit without output settings writes no block at all.
        let plain = String(decoding: try RecipeCodec.encode(recipe.look), as: UTF8.self)
        #expect(!plain.contains("output"))
    }

    @Test func theLookLeavesOutTheOutputSettings() {
        let recipe = Self.bordered {
            $0.setScalar(.exposure, 0.5, at: testClock.now())
            $0.set(.watermark, .watermark(Self.mark), at: testClock.now())
        }
        #expect(recipe.hasOutputSettings)
        #expect(!recipe.look.hasOutputSettings)
        #expect(recipe.look.scalar(.exposure) == 0.5)
        #expect(recipe.look.stamps.keys.allSatisfy { !$0.isOutputSetting })
        // The image saved to Photos renders the look: no border, so no change in size.
        let base = solid(0.5, 0.5, 0.5, size: 40)
        #expect(FinishingRenderer.apply(recipe.look, to: base).extent == base.extent)
        #expect(FinishingRenderer.apply(recipe, to: base).extent != base.extent)
    }

    @Test func readsVersion1Recipes() throws {
        let recipe = try RecipeCodec.decode(try fixture("recipe_v1.json"))
        #expect(recipe.schemaVersion == Recipe.currentSchemaVersion)
        #expect(recipe.scalar(.exposure) == 0.3)
        #expect(!recipe.hasOutputSettings)
        #expect(FinishingRenderer.apply(recipe, to: solid(0.5, 0.5, 0.5, size: 40)).extent == CGRect(x: 0, y: 0, width: 40, height: 40))
    }

    @Test func decodesAnOutputBlock() throws {
        let data = Data(#"""
        {"schemaVersion": 1, "photoID": "", "decoder": {"version": "9"}, "params": {"light.exposure": 1}, "stamps": {},
         "output": {"params": {"finish.border.width": 3, "finish.watermark": {"watermark": {"text": "© Me", "position": "top", "color": [1, 1, 1]}}},
                    "stamps": {}}}
        """#.utf8)
        let recipe = try RecipeCodec.decode(data)
        #expect(recipe.scalar(.borderWidth) == 3)
        #expect(Finishing.watermark(recipe) == Watermark(text: "© Me", position: .top))
        #expect(recipe.scalar(.exposure) == 1)
    }

    // MARK: Paste groups and presets

    @Test func finishingIsOffByDefaultInPaste() {
        #expect(!PasteGroup.finishing.isOnByDefault)
        #expect(Set(PasteGroup.finishing.keys) == Set(Finishing.keys))
        let source = Self.bordered { recipe in
            recipe.setScalar(.exposure, 1, at: testClock.now())
            recipe.set(.watermark, .watermark(Self.mark), at: testClock.now())
        }
        let clip = RecipeClip(recipe: source, sourceName: "A", sourceDefaults: .generic)
        let look = Recipe().pasting(clip, groups: PasteGroup.defaultSelection, mode: .set, targetDefaults: .generic, stamp: testClock.now())
        #expect(look.scalar(.exposure) == 1)
        #expect(!look.hasEdits(in: .finishing))

        let framed = Recipe().pasting(clip, groups: [.finishing], mode: .set, targetDefaults: .generic, stamp: testClock.now())
        #expect(framed.scalar(.borderWidth) == 5)
        #expect(framed[.watermark] == .watermark(Self.mark))
        #expect(framed.scalar(.exposure) == nil)
        #expect(Set(source.params(in: [.finishing]).keys) == [.borderWidth, .watermark])
    }

    @Test func adjustModePastesFinishingAsIs() {
        let source = Self.bordered()
        let clip = RecipeClip(recipe: source, sourceName: "A", sourceDefaults: .generic)
        var target = Recipe()
        target.setScalar(.borderWidth, 2, at: testClock.now())
        let result = target.pasting(clip, groups: [.finishing], mode: .adjust, targetDefaults: .generic, stamp: testClock.now())
        #expect(result.scalar(.borderWidth) == 5, "a border width is set, not added")
    }

    /// Presets are looks: they never take, set or reset a border or watermark.
    @Test func presetsLeaveBorderAndWatermarkAlone() {
        let source = Self.bordered {
            $0.setScalar(.exposure, 1, at: testClock.now())
            $0.set(.watermark, .watermark(Self.mark), at: testClock.now())
        }
        let preset = Preset(name: "Look", from: source, groups: Set(PasteGroup.allCases))
        #expect(!preset.groups.contains(.finishing))
        #expect(preset.params.keys.allSatisfy { !$0.isOutputSetting })

        // Applying one keeps the photo's own border, even from a preset saved with
        // the group before (hand-built here).
        var photo = Recipe()
        photo.setScalar(.borderWidth, 8, at: testClock.now())
        let old = Preset(name: "Old", groups: [.finishing, .light], params: [.borderWidth: .scalar(2), .exposure: .scalar(1)])
        let applied = photo.applying(old, amount: 1, defaults: .generic, stamp: testClock.now())
        #expect(applied.scalar(.borderWidth) == 8)
        #expect(applied.scalar(.exposure) == 1)
    }

    // MARK: Layout

    @Test func borderIsRelativeToShortEdge() {
        let layout = Finishing.layout(photo: CGSize(width: 3000, height: 2000), recipe: Self.bordered())
        #expect(layout.canvas == CGSize(width: 3200, height: 2200))
        #expect(layout.photo == CGRect(x: 100, y: 100, width: 3000, height: 2000))
        let small = Finishing.layout(photo: CGSize(width: 300, height: 200), recipe: Self.bordered())
        #expect(small.canvas == CGSize(width: 320, height: 220), "the same proportions at any resolution")
    }

    @Test func extraBottomForGalleryLook() {
        let recipe = Self.bordered { $0.setScalar(.borderBottom, 15, at: testClock.now()) }
        let layout = Finishing.layout(photo: CGSize(width: 2000, height: 2000), recipe: recipe)
        #expect(layout.canvas == CGSize(width: 2200, height: 2500))
        #expect(layout.photo.minY == 400, "Core Image's origin is at the bottom")
    }

    @Test func padsToCanvasAspect() {
        var recipe = Recipe()
        recipe.set(.borderCanvas, .aspect(AspectRatio(4, 5)), at: testClock.now())
        let layout = Finishing.layout(photo: CGSize(width: 3000, height: 2000), recipe: recipe)
        #expect(layout.canvas == CGSize(width: 3000, height: 3750))
        #expect(layout.photo == CGRect(x: 0, y: 875, width: 3000, height: 2000))

        recipe.set(.borderCanvas, .aspect(AspectRatio(1, 1)), at: testClock.now())
        recipe.setScalar(.borderWidth, 5, at: testClock.now())
        let square = Finishing.layout(photo: CGSize(width: 2000, height: 3000), recipe: recipe)
        #expect(square.canvas == CGSize(width: 3200, height: 3200))
        #expect(square.photo.minX == 600)
    }

    // MARK: Rendering

    @Test func rendersBorderAroundCroppedPhoto() {
        var recipe = Self.bordered()
        recipe.set(.borderColor, .color(.black), at: testClock.now())
        recipe.set(.crop, .crop(CropGeometry(rect: NormalizedRect(x: 0, y: 0, width: 1, height: 0.5))), at: testClock.now())
        let base = solid(0.5, 0.5, 0.5, size: 400)
        let image = GradeGraph.apply(recipe, to: base, inputs: GradeInputs(defaults: .generic))
        // 400 × 200 cropped, 10 px border.
        #expect(image.extent == CGRect(x: 0, y: 0, width: 420, height: 220))
        #expect(pixel(image, x: 2, y: 2).x < 0.01)
        #expect(abs(pixel(image, x: 210, y: 110).x - 0.5) < 0.01)

        var inputs = GradeInputs(defaults: .generic)
        inputs.applyFinishing = false
        #expect(GradeGraph.apply(recipe, to: base, inputs: inputs).extent.size == CGSize(width: 400, height: 200))
        let uncropped = GradeGraph.apply(recipe, to: base, inputs: GradeInputs(defaults: .generic, applyGeometry: false))
        #expect(uncropped.extent.size == CGSize(width: 400, height: 400), "the crop tool and masks show the bare original")
    }

    @Test func borderColorIsSRGB() {
        var recipe = Self.bordered()
        recipe.set(.borderColor, .color(SRGBColor(red: 1, green: 1, blue: 1)), at: testClock.now())
        let image = FinishingRenderer.apply(recipe, to: solid(0, 0, 0, size: 100))
        let corner = pixel(image, x: 1, y: 1)
        #expect(abs(corner.x - 1) < 0.01 && abs(corner.y - 1) < 0.01 && abs(corner.z - 1) < 0.01)
    }

    @Test func watermarkDrawsInItsCorner() {
        var recipe = Recipe()
        recipe.set(.watermark, .watermark(Watermark(text: "© Test", position: .bottomLeft)), at: testClock.now())
        recipe.setScalar(.watermarkSize, 10, at: testClock.now())
        recipe.setScalar(.watermarkOpacity, 100, at: testClock.now())
        let base = solid(0, 0, 0, size: 400)
        let image = FinishingRenderer.apply(recipe, to: base)
        #expect(image.extent == base.extent)
        func brightest(_ rect: CGRect) -> Float { pixels(image, rect: rect).map(\.x).max() ?? 0 }
        // Bottom left (Core Image's origin): the text, 40 px tall, 16 px in.
        #expect(brightest(CGRect(x: 0, y: 0, width: 200, height: 80)) > 0.9)
        #expect(brightest(CGRect(x: 0, y: 300, width: 400, height: 100)) == 0)
        #expect(brightest(CGRect(x: 300, y: 0, width: 100, height: 100)) == 0)
    }

    @Test func watermarkOpacityAndEmptyText() {
        var recipe = Recipe()
        recipe.set(.watermark, .watermark(Watermark(text: "WWWW", position: .center)), at: testClock.now())
        recipe.setScalar(.watermarkSize, 20, at: testClock.now())
        recipe.setScalar(.watermarkOpacity, 50, at: testClock.now())
        let image = FinishingRenderer.apply(recipe, to: solid(0, 0, 0, size: 400))
        let peak = pixels(image, rect: CGRect(x: 0, y: 150, width: 400, height: 100)).map(\.x).max() ?? 0
        // Half of white over black, blended in linear light.
        #expect(peak > 0.4 && peak < 0.6)

        recipe.set(.watermark, .watermark(Watermark(text: "  ")), at: testClock.now())
        #expect(Finishing.watermark(recipe) == nil)
    }

    @Test func longWatermarksShrinkToFit() {
        var recipe = Recipe()
        recipe.set(.watermark, .watermark(Watermark(text: String(repeating: "Long watermark ", count: 10), position: .center)), at: testClock.now())
        recipe.setScalar(.watermarkSize, 20, at: testClock.now())
        recipe.setScalar(.watermarkOpacity, 100, at: testClock.now())
        let image = FinishingRenderer.apply(recipe, to: solid(0, 0, 0, size: 400))
        let edges = pixels(image, rect: CGRect(x: 0, y: 0, width: 400, height: 400))
        // Nothing within the 16 px margin on the left.
        var leftmost = 400
        for (index, p) in edges.enumerated() where p.x > 0.05 { leftmost = min(leftmost, index % 400) }
        #expect(leftmost >= 15, "leftmost \(leftmost)")
    }

    @Test func previewMatchesExportProportions() {
        let recipe = Self.bordered {
            $0.setScalar(.borderBottom, 10, at: testClock.now())
            $0.set(.watermark, .watermark(Watermark(text: "© Test")), at: testClock.now())
        }
        let preview = FinishingRenderer.apply(recipe, to: solid(0.2, 0.2, 0.2, size: 500)).extent.size
        let full = FinishingRenderer.apply(recipe, to: solid(0.2, 0.2, 0.2, size: 2000)).extent.size
        #expect(abs(full.width / preview.width - 4) < 0.01)
        #expect(abs(full.height / preview.height - 4) < 0.01)
    }

    // MARK: Dragged and turned watermarks

    @Test func aWatermarkThatWasNeverMovedEncodesAsBefore() throws {
        let plain = try JSONEncoder().encode(Watermark(text: "© Me"))
        #expect(!String(decoding: plain, as: UTF8.self).contains("center"))
        #expect(!String(decoding: plain, as: UTF8.self).contains("rotation"))
        let moved = Watermark(text: "© Me", center: NormalizedPoint(x: 0.3, y: 0.7), rotation: -12.5)
        #expect(try JSONDecoder().decode(Watermark.self, from: JSONEncoder().encode(moved)) == moved)
        // Watermarks saved before dragging existed still decode.
        let old = Data(#"{"color":[1,1,1],"position":"bottomRight","text":"© Me"}"#.utf8)
        #expect(try JSONDecoder().decode(Watermark.self, from: old) == Watermark(text: "© Me"))
    }

    static func brightBounds(_ image: CIImage, size: Int) -> CGRect? {
        let all = pixels(image, rect: CGRect(x: 0, y: 0, width: size, height: size))
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for (index, p) in all.enumerated() where p.x > 0.5 {
            let x = index % size, y = size - 1 - index / size
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
        guard maxX >= 0 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    @Test func aDraggedWatermarkIsCenteredWhereItWasDropped() throws {
        var recipe = Recipe()
        recipe.set(.watermark, .watermark(Watermark(text: "WWW", center: NormalizedPoint(x: 0.25, y: 0.25))), at: testClock.now())
        recipe.setScalar(.watermarkSize, 10, at: testClock.now())
        recipe.setScalar(.watermarkOpacity, 100, at: testClock.now())
        let image = FinishingRenderer.apply(recipe, to: solid(0, 0, 0, size: 400))
        let bounds = try #require(Self.brightBounds(image, size: 400))
        // A quarter in from the left and from the top (y = 300 from the bottom).
        #expect(abs(bounds.midX - 100) < 6, "\(bounds)")
        #expect(abs(bounds.midY - 300) < 6, "\(bounds)")
        let placement = try #require(FinishingRenderer.watermarkPlacement(recipe, photo: CGSize(width: 400, height: 400), files: nil))
        #expect(placement.center == CGPoint(x: 100, y: 100))
    }

    @Test func aTurnedWatermarkRotatesAboutItsCenter() throws {
        var recipe = Recipe()
        recipe.set(.watermark, .watermark(Watermark(text: "WWWWWW", center: NormalizedPoint(x: 0.5, y: 0.5), rotation: 90)), at: testClock.now())
        recipe.setScalar(.watermarkSize, 8, at: testClock.now())
        recipe.setScalar(.watermarkOpacity, 100, at: testClock.now())
        let image = FinishingRenderer.apply(recipe, to: solid(0, 0, 0, size: 400))
        let bounds = try #require(Self.brightBounds(image, size: 400))
        // Wide text turned a quarter: now taller than wide, still centered.
        #expect(bounds.height > bounds.width * 2, "\(bounds)")
        #expect(abs(bounds.midX - 200) < 4 && abs(bounds.midY - 200) < 4, "\(bounds)")
        let unturned = try #require(FinishingRenderer.watermarkPlacement(recipe, photo: CGSize(width: 400, height: 400), files: nil))
        #expect(abs(bounds.height - unturned.size.width) < unturned.size.width * 0.15, "\(bounds) vs \(unturned.size)")
    }

    // MARK: Frame watermarks and font choices

    @Test func fontAndAreaRoundTripWhileDefaultsStayCompact() throws {
        let plain = try JSONEncoder().encode(Watermark(text: "© Me"))
        let plainJSON = String(decoding: plain, as: UTF8.self)
        #expect(!plainJSON.contains("font"))
        #expect(!plainJSON.contains("area"))

        let framed = Watermark(text: "© Fabio", position: .bottom, color: .black, font: .serif, area: .frame)
        let data = try JSONEncoder().encode(framed)
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains(#""font":"serif""#))
        #expect(json.contains(#""area":"frame""#))
        #expect(try JSONDecoder().decode(Watermark.self, from: data) == framed)
    }

    @Test func watermarkDrawsInTheBottomFrameSpace() throws {
        // Dark photo (400×400) inside a white border (width 5% = 20px, extra bottom 25% = 100px -> 120px bottom frame).
        var recipe = Recipe()
        recipe.setScalar(.borderWidth, 5, at: testClock.now())
        recipe.setScalar(.borderBottom, 25, at: testClock.now())
        recipe.set(.borderColor, .color(.white), at: testClock.now())
        recipe.set(.watermark, .watermark(Watermark(text: "WWWW", position: .bottom, color: .black, area: .frame)), at: testClock.now())
        recipe.setScalar(.watermarkSize, 8, at: testClock.now())
        recipe.setScalar(.watermarkOpacity, 100, at: testClock.now())
        recipe.setScalar(.watermarkMargin, 4, at: testClock.now())

        let image = FinishingRenderer.apply(recipe, to: solid(0.5, 0.5, 0.5, size: 400))
        // Canvas is 440 × 540; photo occupies y = 120...520 (CI bottom-left origin). Bottom frame is y = 0...120.
        #expect(image.extent == CGRect(x: 0, y: 0, width: 440, height: 540))
        let bottomFrame = pixels(image, rect: CGRect(x: 100, y: 0, width: 240, height: 110))
        let darkestInFrame = bottomFrame.map(\.x).min() ?? 1
        #expect(darkestInFrame < 0.1, "black watermark text should draw inside the white bottom frame (min=\(darkestInFrame))")
        // Photo center stays untouched mid-gray.
        #expect(abs(pixel(image, x: 220, y: 320).x - 0.5) < 0.02)
    }

    @Test func draggedWatermarkCanSitInTheFrameSpace() throws {
        // Photo (400×400) with a 120px bottom white border; drag center below photo (y = 1.15 in photo coords -> inside bottom border).
        var recipe = Recipe()
        recipe.setScalar(.borderWidth, 5, at: testClock.now())
        recipe.setScalar(.borderBottom, 25, at: testClock.now())
        recipe.set(.borderColor, .color(.white), at: testClock.now())
        recipe.set(.watermark, .watermark(Watermark(text: "WWWW", color: .black, center: NormalizedPoint(x: 0.5, y: 1.15), area: .photo)), at: testClock.now())
        recipe.setScalar(.watermarkSize, 8, at: testClock.now())
        recipe.setScalar(.watermarkOpacity, 100, at: testClock.now())

        let image = FinishingRenderer.apply(recipe, to: solid(0.5, 0.5, 0.5, size: 400))
        let bottomFrame = pixels(image, rect: CGRect(x: 100, y: 0, width: 240, height: 110))
        let darkest = bottomFrame.map(\.x).min() ?? 1
        #expect(darkest < 0.1, "watermark dragged into the frame should not be clipped by the photo edge")
    }

    @Test func everyWatermarkFontRendersDistinctText() throws {
        var widths: [WatermarkFont: Int] = [:]
        for choice in WatermarkFont.presets {
            let cg = try #require(TextImages.shared.image("© LightEditor 2026", height: 48, maxWidth: 800, color: .white, font: choice))
            #expect(cg.width > 50 && cg.height >= 40, "\(choice) produced \(cg.width)×\(cg.height)")
            widths[choice] = cg.width
        }
        // Distinct fonts produce genuinely different glyph layouts (not all falling back to one font).
        #expect(Set(widths.values).count >= 4, "font widths were too uniform: \(widths)")
    }

    @Test func installedCustomFontRoundTripsAndRendersAndMissingFontFallsBack() throws {
        let installed = WatermarkFont.allInstalled()
        #expect(installed.count > 20, "expected installed system fonts")

        let custom = WatermarkFont.custom("Futura-Medium")
        let mark = Watermark(text: "© Studio", font: custom)
        let data = try JSONEncoder().encode(mark)
        #expect(String(decoding: data, as: UTF8.self).contains(#""font":"Futura-Medium""#))
        #expect(try JSONDecoder().decode(Watermark.self, from: data) == mark)
        let rendered = try #require(TextImages.shared.image("© Studio", height: 48, maxWidth: 800, color: .white, font: custom))
        #expect(rendered.width > 40 && rendered.height >= 40)

        // A font installed on another device that isn't on this one still renders via system fallback.
        let missing = WatermarkFont.custom("NonExistentFont-Regular-9999")
        let fallback = try #require(TextImages.shared.image("© Studio", height: 48, maxWidth: 800, color: .white, font: missing))
        #expect(fallback.width > 40 && fallback.height >= 40)
    }
}
