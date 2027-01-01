import CoreImage
import Metal

/// The Metal-backed `CIContext`s: `shared` for everything interactive, and two for
/// full-size renders. Plus shared color spaces.
public enum RenderContext {
    public static let device: MTLDevice? = MTLCreateSystemDefaultDevice()

    public static let shared: CIContext = {
        let options: [CIContextOption: Any] = [
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            .name: "LightEditor",
        ]
        if let device { return CIContext(mtlDevice: device, options: options) }
        return CIContext(options: options)
    }()

    /// Other slow background renders (AI fills, export size estimates), at low GPU
    /// priority.
    public static let background: CIContext = {
        let options: [CIContextOption: Any] = [
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            .priorityRequestLow: true,
            .name: "LightEditor background",
        ]
        if let device { return CIContext(mtlDevice: device, options: options) }
        return CIContext(options: options)
    }()

    /// Full-size saves and exports. Its own context, so the next photo's preview
    /// never queues behind a multi-second render on `shared`; at normal GPU priority,
    /// which on an iPhone 16 Pro made 61 MP saves 6–9% faster and preview frames no slower.
    public static let fullSize: CIContext = {
        let options: [CIContextOption: Any] = [
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            .name: "LightEditor full size",
        ]
        if let device { return CIContext(mtlDevice: device, options: options) }
        return CIContext(options: options)
    }()

    /// Releases cached Core Image intermediates across all contexts under memory pressure.
    public static func clearCaches() {
        shared.clearCaches()
        background.clearCaches()
        fullSize.clearCaches()
    }

    /// The color space of decoded intermediates: scene-linear, wide gamut, extended range.
    public static let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    public static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!
    public static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
}

/// The files a recipe refers to by content hash: film LUTs (`LUTRef`) and
/// watermark logos (`WatermarkLogo`). Rendering asks for them here.
public protocol LUTProvider: Sendable {
    func lut(for ref: LUTRef) -> CubeLUT?
    /// The logo's width / height, or nil when its file isn't on this device.
    func aspectRatio(of logo: WatermarkLogo) -> Double?
    /// The logo drawn at `size` pixels, on transparency.
    func image(for logo: WatermarkLogo, size: CGSize) -> CGImage?
}

extension LUTProvider {
    public func aspectRatio(of logo: WatermarkLogo) -> Double? { nil }
    public func image(for logo: WatermarkLogo, size: CGSize) -> CGImage? { nil }
}

/// Everything besides the recipe that the grade needs.
public struct GradeInputs: Sendable {
    public var defaults: PhotoDefaults
    public var luts: (any LUTProvider)?
    /// Lens distortion, perspective, straighten and crop. Off to measure the original
    /// frame. Also turns off the finishing stage, which frames the cropped photo.
    public var applyGeometry: Bool
    /// The border, canvas and watermark (`Finishing`). Off while masking and retouching,
    /// and for the histogram, which describes the photo, not its frame.
    public var applyFinishing = true
    public var showClipping: Bool
    /// Computed AI masks for this photo.
    public var aiMasks: (any AIMaskProvider)?
    /// The mask layer to tint red on screen, while editing it.
    public var maskOverlay: UUID?
    /// An HSL band to visualize: its colors stay, the rest turns gray.
    public var hslSelection: HueBand?
    /// The control of that band being held, whose chroma gate the view shows; nil (a
    /// held swatch) shows luminance's, the narrowest selection.
    public var hslSelectionComponent: HSLComponent?
    /// AI-filled patches for Remove spots.
    public var inpaints: (any InpaintProvider)?
    /// A smaller copy of the base image (same framing) for the wide blurs behind
    /// clarity, dehaze, bloom and halation. They only carry broad brightness, so
    /// blurring a small copy and enlarging it looks the same and is far cheaper than
    /// blurring hundreds of full-resolution pixels around everything on screen.
    /// Full-size exports use one too, which also keeps their memory down.
    public nonisolated(unsafe) var presenceGuide: CIImage?
    /// A bigger copy of the base image (same framing) for bloom's and halation's light,
    /// when the image is a preview smaller than the copy an export takes it from. Each
    /// light is measured per pixel, so a small preview, whose pixels average a small
    /// light with the dark around it, glowed less: a 2-pixel light at 2560 px had a
    /// twentieth of its glow at 1280. The editor passes it once a slider settles.
    public nonisolated(unsafe) var glowGuide: CIImage?

    public init(defaults: PhotoDefaults, luts: (any LUTProvider)? = nil, applyGeometry: Bool = true, showClipping: Bool = false,
                aiMasks: (any AIMaskProvider)? = nil, maskOverlay: UUID? = nil) {
        self.defaults = defaults
        self.luts = luts
        self.applyGeometry = applyGeometry
        self.showClipping = showClipping
        self.aiMasks = aiMasks
        self.maskOverlay = maskOverlay
    }
}

/// Builds the Core Image graph for a recipe on top of a decoded base image.
///
/// This is a pure function of (base, recipe, inputs). Building the graph is cheap
/// (no pixels are touched), so the preview rebuilds it on every slider change and
/// Core Image fuses the color kernels into as few GPU passes as it can. Every
/// operation is resolution-independent, so a preview and a full-size export of the
/// same recipe match.
public enum GradeGraph {
    public static func apply(_ recipe: Recipe, to base: CIImage, inputs: GradeInputs) -> CIImage {
        var (image, overlay) = graded(recipe, base, inputs)
        image = softness(image, recipe)
        // Not while an HSL band is shown, which turns the rest of the photo gray.
        if inputs.hslSelection == nil, Glow.isActive(recipe) {
            image = Glow.apply(recipe, to: image, source: glowSource(recipe, image: image, inputs: inputs))
        }
        if inputs.applyGeometry { image = geometry(image, recipe) }
        image = vignette(image, recipe)
        image = grain(image, recipe)
        // The mask being edited, tinted over the finished photo so it shows exactly
        // the weights the layer blends with.
        if var overlay {
            if inputs.applyGeometry { overlay = geometry(overlay, recipe) }
            image = Kernels.compiled.maskOverlay.apply(extent: image.extent, arguments: [image, overlay]) ?? image
        }
        if inputs.showClipping { image = Kernels.compiled.clipping.apply(extent: image.extent, arguments: [image]) ?? image }
        // Last, on the cropped photo: a white border isn't clipping.
        if inputs.applyGeometry && inputs.applyFinishing { image = FinishingRenderer.apply(recipe, to: image, files: inputs.luts) }
        return image
    }

    /// The color stages, through the film LUT: everything before the glow and geometry.
    /// Also the mask overlay, if one is shown, on the original frame.
    private static func graded(_ recipe: Recipe, _ base: CIImage, _ inputs: GradeInputs) -> (image: CIImage, overlay: CIImage?) {
        let (graded, beforeHSL) = beforeMasks(recipe, base, inputs)
        var image = graded, overlay: CIImage?
        let masks = recipe.masks
        if !masks.isEmpty {
            (image, overlay) = MaskRenderer.apply(masks, to: image, guide: maskGuide(recipe, base: base, inputs: inputs), inputs: inputs)
        }
        image = lut(image, recipe, inputs.luts)
        // Showing an HSL band: its weights from the colors the mixer started from,
        // over the finished colors (a film LUT would tint the gray if it came first).
        if let band = inputs.hslSelection, let index = HueBand.allCases.firstIndex(of: band) {
            let gate = HueBand.chromaGate(inputs.hslSelectionComponent ?? .luminance)
            image = Kernels.compiled.hslSelection.apply(extent: image.extent, arguments: [beforeHSL, image, Float(index), CIVector(x: gate.lowerBound, y: gate.upperBound)]) ?? image
        }
        return (image, overlay)
    }

    /// What bloom's and halation's wide blurs start from when the photo is too big to
    /// blur directly (zoomed-in tiles, full-size exports): the presence guide, graded
    /// the same way; or for a small preview, the bigger glow guide. Nil blurs the photo
    /// itself.
    private static func glowSource(_ recipe: Recipe, image: CIImage, inputs: GradeInputs) -> CIImage? {
        func long(_ image: CIImage) -> CGFloat { max(image.extent.width, image.extent.height) }
        let guide: CIImage?
        if long(image) > Glow.maxSourceLongEdge {
            guide = inputs.presenceGuide.flatMap { long($0) < long(image) ? $0 : nil }
        } else {
            guide = inputs.glowGuide.flatMap { long($0) > long(image) && long($0) <= Glow.maxSourceLongEdge ? $0 : nil }
        }
        guard let guide else { return nil }
        var guideInputs = inputs
        guideInputs.presenceGuide = nil
        guideInputs.glowGuide = nil
        guideInputs.maskOverlay = nil
        guideInputs.hslSelection = nil
        guideInputs.showClipping = false
        return graded(recipe, guide, guideInputs).image
    }

    /// The photo as the tone curves see it, in the frame it's shown in (cropped and
    /// straightened, without a border): what picking a tone on the photo measures.
    public static func toneCurveInput(_ recipe: Recipe, base: CIImage, inputs: GradeInputs) -> CIImage {
        let image = beforeToneCurves(recipe, base, inputs)
        return inputs.applyGeometry ? geometry(image, recipe) : image
    }

    /// What a mask layer's tone, color and depth ranges measure, on the original frame:
    /// the photo through Color Grading, with the enabled layers before it applied. What
    /// tapping the photo to pick a tone or a color for that layer samples.
    public static func maskInput(_ recipe: Recipe, layer: UUID, base: CIImage, inputs: GradeInputs) -> CIImage {
        var inputs = inputs
        inputs.maskOverlay = nil
        inputs.hslSelection = nil
        let image = beforeMasks(recipe, base, inputs).image
        let guide = maskGuide(recipe, base: base, inputs: inputs, before: layer)
        return MaskRenderer.apply(recipe.masks, to: image, guide: guide, inputs: inputs, before: layer).image
    }

    /// The presence guide graded up to the masks, for the masks' own clarity and dehaze
    /// (see `MaskRenderer.apply`). Nil when no layer before `stop` has them, or the
    /// guide isn't at least 1.5× smaller than `base`.
    private static func maskGuide(_ recipe: Recipe, base: CIImage, inputs: GradeInputs, before stop: UUID? = nil) -> CIImage? {
        func long(_ image: CIImage) -> CGFloat { max(image.extent.width, image.extent.height) }
        guard let guide = inputs.presenceGuide, long(guide) * 1.5 <= long(base),
              MaskRenderer.needsGuide(recipe.masks, before: stop) else { return nil }
        var guideInputs = inputs
        guideInputs.presenceGuide = nil
        guideInputs.glowGuide = nil
        guideInputs.maskOverlay = nil
        return beforeMasks(recipe, guide, guideInputs).image
    }

    /// The stages through Color Grading, and the image the HSL mixer started from.
    private static func beforeMasks(_ recipe: Recipe, _ base: CIImage, _ inputs: GradeInputs) -> (image: CIImage, beforeHSL: CIImage) {
        var image = beforeToneCurves(recipe, base, inputs)
        image = ToneCurves.apply(recipe, to: image)
        image = color(image, recipe)
        let beforeHSL = image
        // While a band is shown, without the mixer: the band's colors as it finds them,
        // so one it has desaturated still shows in color.
        if inputs.hslSelection == nil { image = hsl(image, recipe) }
        return (colorGrade(image, recipe), beforeHSL)
    }

    /// The stages up to the tone curves.
    private static func beforeToneCurves(_ recipe: Recipe, _ base: CIImage, _ inputs: GradeInputs) -> CIImage {
        var image = base
        let retouches = recipe.retouches
        if !retouches.isEmpty {
            let retouched = RetouchRenderer.apply(retouches, to: image, inpaints: inputs.inpaints)
            // Cache the retouch intermediate only at preview sizes; at full-resolution
            // tiled zoom (40–61 MP) caching the whole extent can allocate 200–480 MB.
            let longEdge = max(image.extent.width, image.extent.height)
            image = longEdge <= 3000 ? retouched.insertingIntermediate(cache: true) : retouched
        }
        image = LensCorrection.vignette(image, recipe)
        image = whiteBalance(image, recipe, inputs.defaults)
        image = tone(image, recipe)
        var guide = inputs.presenceGuide
        if var small = guide, recipe.scalar(.clarity) != nil || recipe.scalar(.dehaze) != nil {
            // The guide goes through the same stages up to presence.
            if !retouches.isEmpty {
                small = RetouchRenderer.apply(retouches, to: small, inpaints: inputs.inpaints).insertingIntermediate(cache: true)
            }
            guide = tone(whiteBalance(LensCorrection.vignette(small, recipe), recipe, inputs.defaults), recipe)
        }
        return presence(image, recipe, guide: guide)
    }

    // MARK: Stages

    static func whiteBalance(_ image: CIImage, _ recipe: Recipe, _ defaults: PhotoDefaults) -> CIImage {
        guard recipe.scalar(.temperature) != nil || recipe.scalar(.tint) != nil else { return image }
        let shotTemperature = defaults.value(for: .temperature)
        let shotTint = defaults.value(for: .tint)
        let temperature = recipe.scalar(.temperature, defaults: defaults)
        let tint = recipe.scalar(.tint, defaults: defaults)
        // CITemperatureAndTint maps the `neutral` white point to `targetNeutral`. To
        // render "as if lit by T", we map T onto the white point the decoder used.
        let filter = CIFilter(name: "CITemperatureAndTint")!
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(CIVector(x: temperature, y: tint), forKey: "inputNeutral")
        filter.setValue(CIVector(x: shotTemperature, y: shotTint), forKey: "inputTargetNeutral")
        return filter.outputImage ?? image
    }

    static func tone(_ image: CIImage, _ recipe: Recipe) -> CIImage {
        let exposure = recipe.scalar(.exposure) ?? 0
        let light = CIVector(
            x: (recipe.scalar(.contrast) ?? 0) / 100,
            y: (recipe.scalar(.highlights) ?? 0) / 100,
            z: (recipe.scalar(.shadows) ?? 0) / 100,
            w: (recipe.scalar(.whites) ?? 0) / 100
        )
        let blacks = (recipe.scalar(.blacks) ?? 0) / 100
        guard exposure != 0 || light != CIVector(x: 0, y: 0, z: 0, w: 0) || blacks != 0 else { return image }
        let ends = CIVector(x: blacks, y: pow(2, exposure), z: 0, w: 0)
        return Kernels.compiled.tone.apply(extent: image.extent, arguments: [image, light, ends]) ?? image
    }

    static func color(_ image: CIImage, _ recipe: Recipe) -> CIImage {
        var image = image
        if let vibrance = recipe.scalar(.vibrance), vibrance != 0 {
            image = Kernels.compiled.vibrance.apply(extent: image.extent, arguments: [image, Float(vibrance / 100)]) ?? image
        }
        if let saturation = recipe.scalar(.saturation) {
            image = image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 1 + saturation / 100,
                kCIInputBrightnessKey: 0,
                kCIInputContrastKey: 1,
            ])
        }
        return image
    }

    static func hsl(_ image: CIImage, _ recipe: Recipe) -> CIImage {
        var values: [HSLComponent: [Double]] = [:]
        var any = false
        for component in HSLComponent.allCases {
            values[component] = HueBand.allCases.map { band in
                let value = (recipe.scalar(.hsl(band, component)) ?? 0) / 100
                if value != 0 { any = true }
                return value
            }
        }
        guard any else { return image }
        func vectors(_ component: HSLComponent) -> [CIVector] {
            let v = values[component]!
            return [CIVector(x: v[0], y: v[1], z: v[2], w: v[3]), CIVector(x: v[4], y: v[5], z: v[6], w: v[7])]
        }
        let arguments: [Any] = [image] + vectors(.hue) + vectors(.saturation) + vectors(.luminance)
        return Kernels.compiled.hsl.apply(extent: image.extent, arguments: arguments) ?? image
    }

    static func colorGrade(_ image: CIImage, _ recipe: Recipe) -> CIImage {
        var any = false
        func wheel(_ range: ToneRange) -> CIVector {
            let (x, y) = recipe[.gradeWheel(range)]?.pointValue ?? (0, 0)
            let lum = (recipe.scalar(.gradeLuminance(range)) ?? 0) / 100
            if x != 0 || y != 0 || lum != 0 { any = true }
            let polar = ColorMath.wheelPolar(x: x, y: y)
            let direction = ColorMath.oklabDirection(hue: polar.hue)
            let strength = polar.strength * 0.09
            return CIVector(x: direction.a * strength, y: direction.b * strength, z: lum * 0.15)
        }
        let shadows = wheel(.shadows), midtones = wheel(.midtones), highlights = wheel(.highlights), global = wheel(.global)
        guard any else { return image }
        let blendBalance = CIVector(
            x: (recipe.scalar(.gradeBlending) ?? 50) / 100,
            y: (recipe.scalar(.gradeBalance) ?? 0) / 100
        )
        return Kernels.compiled.grade.apply(
            extent: image.extent,
            arguments: [image, shadows, midtones, highlights, global, blendBalance]
        ) ?? image
    }

    static func lut(_ image: CIImage, _ recipe: Recipe, _ provider: (any LUTProvider)?) -> CIImage {
        guard case .lut(let ref, let amount)? = recipe[.lut], amount > 0, let cube = provider?.lut(for: ref) else { return image }
        let filter = CIFilter(name: "CIColorCubeWithColorSpace")!
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(cube.dimension, forKey: "inputCubeDimension")
        filter.setValue(cube.data, forKey: "inputCubeData")
        filter.setValue(RenderContext.sRGB, forKey: "inputColorSpace")
        guard let graded = filter.outputImage else { return image }
        if amount >= 1 { return graded }
        return graded.applyingFilter("CIMix", parameters: ["inputBackgroundImage": image, "inputAmount": amount])
    }

    /// Lens distortion and fringing, quarter turns, perspective, stretch, straighten,
    /// then crop. The crop rect is normalized to the turned, corrected, stretched,
    /// straightened frame, which is scaled up just enough that no empty corners show
    /// on straighten.
    public static func geometry(_ image: CIImage, _ recipe: Recipe) -> CIImage {
        var warped = LensCorrection.warp(image, recipe)
        if case .crop(let geometry)? = recipe[.crop], geometry.quarterTurns != 0 {
            warped = warped.transformed(by: quarterTurnTransform(geometry.quarterTurns, extent: warped.extent))
        }
        if case .quad(let quad)? = recipe[.perspectiveCorners] { warped = corners(warped, quad) }
        var corrected = perspective(
            warped,
            vertical: (recipe.scalar(.perspectiveVertical) ?? 0) / 100,
            horizontal: (recipe.scalar(.perspectiveHorizontal) ?? 0) / 100
        )
        corrected = stretch(
            corrected,
            horizontal: (recipe.scalar(.perspectiveStretchHorizontal) ?? 0) / 100,
            vertical: (recipe.scalar(.perspectiveStretchVertical) ?? 0) / 100
        )
        guard case .crop(let geometry)? = recipe[.crop] else { return corrected }
        return applyGeometry(geometry, to: corrected)
    }

    /// Four-corner correction: the quad becomes a rectangle. When `quad.crop` is
    /// false, the full warped photo is kept uncropped so the user can cut in the
    /// crop/rotate interface if desired; pre-1.0.9 edits (`quad.crop == true`) keep
    /// cropping to the quad. The result starts at the origin.
    public static func corners(_ image: CIImage, _ quad: PerspectiveQuad) -> CIImage {
        guard let layout = cornersLayout(extent: image.extent, quad) else { return image }
        let corrected = image.applyingFilter("CIPerspectiveCorrection", parameters: cornersParameters(quad, extent: image.extent, crop: quad.crop))
        let out = layout.output, target = CGRect(origin: .zero, size: layout.size)
        var result = corrected.transformed(by: CGAffineTransform(translationX: -out.minX, y: -out.minY))
        if !quad.crop {
            // Opaque black behind the warped photo keeps downstream vignette, grain,
            // borders and exports free of transparent wedges.
            result = result.composited(over: CIImage(color: .black).cropped(to: target))
        }
        return result.cropped(to: target)
    }

    private static func cornersParameters(_ quad: PerspectiveQuad, extent e: CGRect, crop: Bool) -> [String: Any] {
        func point(_ p: NormalizedPoint) -> CIVector { CIVector(x: e.minX + p.x * e.width, y: e.minY + (1 - p.y) * e.height) }
        return [
            "inputTopLeft": point(quad.topLeft), "inputTopRight": point(quad.topRight),
            "inputBottomRight": point(quad.bottomRight), "inputBottomLeft": point(quad.bottomLeft),
            "inputCrop": crop,
        ]
    }

    /// What four-corner correction does to a photo of `extent`, or nil when it leaves it
    /// alone: the rectangle the quad becomes, the part of that plane that's kept, and the
    /// size of the result. Only extents are computed.
    static func cornersLayout(extent e: CGRect, _ quad: PerspectiveQuad) -> (quadRect: CGRect, output: CGRect, size: CGSize)? {
        guard quad.isValid else { return nil }
        func isUsable(_ rect: CGRect) -> Bool {
            !rect.isNull && !rect.isEmpty && !rect.isInfinite
                && rect.minX.isFinite && rect.minY.isFinite && rect.width.isFinite && rect.height.isFinite
        }
        let blank = CIImage(color: .black).cropped(to: e)
        func correctedExtent(crop: Bool) -> CGRect {
            blank.applyingFilter("CIPerspectiveCorrection", parameters: cornersParameters(quad, extent: e, crop: crop)).extent
        }
        let quadRect = correctedExtent(crop: true)
        var out = quadRect
        if !quad.crop {
            out = correctedExtent(crop: false)
            let maxW = e.width * 2.5, maxH = e.height * 2.5
            let center = isUsable(quadRect) ? CGPoint(x: quadRect.midX, y: quadRect.midY) : CGPoint(x: e.midX, y: e.midY)
            let limit = CGRect(x: center.x - maxW / 2, y: center.y - maxH / 2, width: maxW, height: maxH)
            out = isUsable(out) ? out.intersection(limit) : limit
        }
        guard isUsable(out), out.width >= 1, out.height >= 1 else { return nil }
        return (quadRect, out, CGSize(width: out.width.rounded(.down), height: out.height.rounded(.down)))
    }

    /// Horizontal and vertical stretch (-1...1, scaling by 2^amount: 0.5×...2×)
    /// applied after perspective manipulation without cropping.
    public static func stretch(_ image: CIImage, horizontal: Double, vertical: Double) -> CIImage {
        guard let layout = stretchLayout(extent: image.extent, horizontal: horizontal, vertical: vertical) else { return image }
        return image.transformed(by: layout.transform).cropped(to: CGRect(origin: .zero, size: layout.size))
    }

    /// The stretch as a transform and the size it results in, or nil for none.
    static func stretchLayout(extent e: CGRect, horizontal: Double, vertical: Double) -> (transform: CGAffineTransform, size: CGSize)? {
        guard abs(horizontal) > 1e-6 || abs(vertical) > 1e-6,
              e.width.isFinite, e.height.isFinite, e.width >= 1, e.height >= 1 else { return nil }
        let sx = pow(2, min(max(horizontal, -1), 1))
        let sy = pow(2, min(max(vertical, -1), 1))
        let transform = CGAffineTransform(translationX: -e.minX, y: -e.minY).concatenating(CGAffineTransform(scaleX: sx, y: sy))
        return (transform, CGSize(width: max((e.width * sx).rounded(), 1), height: max((e.height * sy).rounded(), 1)))
    }

    /// Keystone correction. Positive vertical widens the top (fixing verticals that
    /// converge upward, as when tilting a camera up at a building); positive
    /// horizontal makes the right edge taller. Corners only ever move outward, so the
    /// original frame stays fully covered and is cropped back to its own extent.
    public static func perspective(_ image: CIImage, vertical: Double, horizontal: Double) -> CIImage {
        guard let corners = keystoneCorners(extent: image.extent, vertical: vertical, horizontal: horizontal) else { return image }
        return image.applyingFilter("CIPerspectiveTransform", parameters: [
            "inputTopLeft": CIVector(cgPoint: corners[0]),
            "inputTopRight": CIVector(cgPoint: corners[1]),
            "inputBottomRight": CIVector(cgPoint: corners[2]),
            "inputBottomLeft": CIVector(cgPoint: corners[3]),
        ]).cropped(to: image.extent)
    }

    /// Where keystone correction moves the frame's corners, clockwise from the top left,
    /// or nil for none.
    static func keystoneCorners(extent e: CGRect, vertical: Double, horizontal: Double) -> [CGPoint]? {
        guard abs(vertical) > 1e-6 || abs(horizontal) > 1e-6 else { return nil }
        let k = 0.3
        var topLeft = CGPoint(x: e.minX, y: e.maxY), topRight = CGPoint(x: e.maxX, y: e.maxY)
        var bottomLeft = CGPoint(x: e.minX, y: e.minY), bottomRight = CGPoint(x: e.maxX, y: e.minY)
        let dx = abs(vertical) * k * e.width / 2
        if vertical > 0 {
            topLeft.x -= dx; topRight.x += dx
        } else {
            bottomLeft.x -= dx; bottomRight.x += dx
        }
        let dy = abs(horizontal) * k * e.height / 2
        if horizontal > 0 {
            topRight.y += dy; bottomRight.y -= dy
        } else {
            topLeft.y += dy; bottomLeft.y -= dy
        }
        return [topLeft, topRight, bottomRight, bottomLeft]
    }

    /// Clarity (midtone local contrast), texture (fine detail) and dehaze. Blur
    /// radii are fractions of the frame, so previews and full-size exports match.
    /// With a `guide` at least 1.5× smaller, clarity's and dehaze's blurs come
    /// from it (see `GradeInputs.presenceGuide`); texture's blur is too fine for that.
    static func presence(_ image: CIImage, _ recipe: Recipe, guide: CIImage? = nil) -> CIImage {
        var image = image
        let extent = image.extent
        let longEdge = max(extent.width, extent.height)
        guard longEdge.isFinite, longEdge > 0 else { return image }
        var guide = guide.flatMap { max($0.extent.width, $0.extent.height) * 1.5 <= longEdge ? $0 : nil }
        func blur(_ input: CIImage, fraction: Double) -> CIImage {
            let e = input.extent
            return input.clampedToExtent().applyingGaussianBlur(sigma: max(e.width, e.height) * fraction).cropped(to: e)
        }
        /// The image blurred by `fraction` of its long edge, from the guide when there is one.
        func blurred(_ fraction: Double) -> CIImage {
            guard let guide else { return blur(image, fraction: fraction) }
            let g = guide.extent
            return blur(guide, fraction: fraction)
                .clampedToExtent()
                .transformed(by: CGAffineTransform(translationX: -g.minX, y: -g.minY)
                    .concatenating(CGAffineTransform(scaleX: extent.width / g.width, y: extent.height / g.height))
                    .concatenating(CGAffineTransform(translationX: extent.minX, y: extent.minY)))
                .cropped(to: extent)
        }
        func localContrast(_ input: CIImage, _ blurred: CIImage, amount: Double, protect: Double) -> CIImage {
            Kernels.compiled.localContrast.apply(
                extent: input.extent, arguments: [input, blurred, CIVector(x: amount, y: protect)]
            ) ?? input
        }
        if let texture = recipe.scalar(.texture) {
            image = localContrast(image, blur(image, fraction: 0.0012), amount: texture / 100, protect: 0.3)
        }
        if let clarity = recipe.scalar(.clarity) {
            image = localContrast(image, blurred(0.012), amount: clarity / 100, protect: 1)
            // Keep the guide in step for dehaze, which blurs the clarity result.
            if let small = guide { guide = localContrast(small, blur(small, fraction: 0.012), amount: clarity / 100, protect: 1) }
        }
        if let dehaze = recipe.scalar(.dehaze) {
            image = Dehaze.apply(image, amount: dehaze / 100, guide: guide)
        }
        return image
    }

    /// Film grain. Grain size is relative to the output frame, so a preview and a
    /// full-size export look alike. Roughness mixes in grain 2.5 times as big, and Color
    /// gives each color grain of its own (see `Kernels.grainSource`).
    static func grain(_ image: CIImage, _ recipe: Recipe) -> CIImage {
        guard let amount = recipe.scalar(.grainAmount), amount > 0 else { return image }
        let extent = image.extent
        let longEdge = max(extent.width, extent.height)
        let size = (recipe.scalar(.grainSize) ?? 25) / 100
        let scale = longEdge * (0.0003 + 0.0012 * size)
        let roughness = (recipe.scalar(.grainRoughness) ?? 0) / 100
        let color = (recipe.scalar(.grainColor) ?? 0) / 100
        guard let random = CIFilter(name: "CIRandomGenerator")?.outputImage else { return image }
        // Grain cells are `scale` pixels across, and a small preview's are finer than a
        // pixel. Seen at that size, an export's grain averages out: each pixel covers many
        // cells, so the grain is weaker and no coarser than a pixel. Drawing such cells
        // as they are kept every pixel at full strength instead, so a 512-pixel preview
        // showed grain twice as strong as the export seen at that size. So they're drawn
        // a pixel across, at `spread` of the strength (see `grainSpread`).
        func noise(_ scale: CGFloat, offset: CGFloat) -> (field: CIImage, spread: CGFloat) {
            let cell = max(scale, 1)
            let field = random
                .transformed(by: CGAffineTransform(translationX: offset, y: offset))
                .transformed(by: CGAffineTransform(scaleX: cell, y: cell))
                .applyingGaussianBlur(sigma: cell * 0.4)
                .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
                .cropped(to: extent)
            return (field, scale < 1 ? grainSpread(cell: scale) : 1)
        }
        // The same field as before Roughness and Color existed, so old edits look the same.
        let fine = noise(scale, offset: 0)
        let coarse = roughness > 0 ? noise(scale * 2.5, offset: 4099) : fine
        let settings = CIVector(x: amount / 100, y: roughness, z: color)
        let spread = CIVector(x: fine.spread, y: coarse.spread)
        return Kernels.compiled.grain.apply(extent: extent, arguments: [image, fine.field, coarse.field, settings, spread]) ?? image
    }

    /// How strong to draw grain `cell` pixels across (under 1) as a field of 1-pixel cells,
    /// so it's as strong as an export's grain seen at this size. Averaged over a pixel,
    /// grain keeps c/√(c² + 0.29) of its strength (measured, from 0.08 to 12 pixels, to
    /// within 3%); a field of 1-pixel cells is 1.29 times as strong as bigger ones,
    /// which blend into their neighbors.
    static func grainSpread(cell: CGFloat) -> CGFloat {
        cell / (cell * cell + 0.29).squareRoot() / 1.29
    }

    /// Film's softer detail and gently bleeding colors (see `Kernels.softnessSource`).
    /// Amount widens both blurs, relative to the frame, so a preview and a full-size
    /// export match.
    static func softness(_ image: CIImage, _ recipe: Recipe) -> CIImage {
        guard let amount = recipe.scalar(.softness), amount > 0 else { return image }
        let extent = image.extent
        let reach = max(extent.width, extent.height) * amount / 100
        let fine = image.applyingGaussianBlur(sigma: reach * fineSoftness).cropped(to: extent)
        let wide = image.applyingGaussianBlur(sigma: reach * wideSoftness).cropped(to: extent)
        return Kernels.compiled.softness.apply(extent: extent, arguments: [image, fine, wide]) ?? image
    }

    /// The blurs behind Softness at 100, as fractions of the long edge: about the
    /// resolution of a lab scan of 35 mm film, and the bleed of its dye layers.
    static let fineSoftness = 0.0006, wideSoftness = 0.0025

    public static func applyGeometry(_ geometry: CropGeometry, to image: CIImage) -> CIImage {
        let extent = image.extent
        var output = image
        if abs(geometry.angle) > 1e-6 {
            output = output.transformed(by: straightenTransform(angle: geometry.angle, extent: extent))
        }
        let cropRect = cropRect(geometry, extent: extent)
        return output.cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))
    }

    /// The crop in pixels of a frame of `extent`.
    static func cropRect(_ geometry: CropGeometry, extent: CGRect) -> CGRect {
        let rect = geometry.rect
        return CGRect(
            x: extent.minX + rect.x * extent.width,
            y: extent.minY + (1 - rect.y - rect.height) * extent.height,
            width: rect.width * extent.width,
            height: rect.height * extent.height
        ).integral.intersection(extent)
    }

    /// Quarter turns counter-clockwise, keeping the frame's bottom-left corner where it
    /// was. Exact matrices, so pixels move without resampling.
    public static func quarterTurnTransform(_ turns: Int, extent: CGRect) -> CGAffineTransform {
        let rotation: CGAffineTransform
        switch CropGeometry.normalized(turns) {
        case 1: rotation = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        case 2: rotation = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0)
        case 3: rotation = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        default: return .identity
        }
        let turned = extent.applying(rotation)
        return rotation.concatenating(CGAffineTransform(translationX: extent.minX - turned.minX, y: extent.minY - turned.minY))
    }

    /// Rotation about the center, scaled so the rotated image covers the original frame.
    public static func straightenTransform(angle: Double, extent: CGRect) -> CGAffineTransform {
        let radians = angle * .pi / 180
        let c = abs(cos(radians)), s = abs(sin(radians))
        let w = extent.width, h = extent.height
        let scale = max(c + (h / w) * s, (w / h) * s + c)
        return CGAffineTransform(translationX: -extent.midX, y: -extent.midY)
            .concatenating(CGAffineTransform(rotationAngle: radians))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: extent.midX, y: extent.midY))
    }

    static func vignette(_ image: CIImage, _ recipe: Recipe) -> CIImage {
        guard let amount = recipe.scalar(.vignetteAmount) else { return image }
        let extent = image.extent
        let halfDiagonal = (extent.width * extent.width + extent.height * extent.height).squareRoot() / 2
        let geometry = CIVector(x: extent.midX, y: extent.midY, z: halfDiagonal, w: extent.width / extent.height)
        let params = CIVector(x: amount / 100, y: (recipe.scalar(.vignetteMidpoint) ?? 50) / 100)
        return Kernels.compiled.vignette.apply(extent: extent, arguments: [image, geometry, params]) ?? image
    }
}
