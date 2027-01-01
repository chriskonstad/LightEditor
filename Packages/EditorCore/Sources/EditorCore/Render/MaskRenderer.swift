import Accelerate
import CoreGraphics
import CoreImage
import Foundation
import Synchronization

/// Supplies AI masks (subject, sky, objects…) that were computed for this photo.
/// Lookups are synchronous and cheap; computing happens elsewhere, ahead of time.
public protocol AIMaskProvider: Sendable {
    /// The mask for an AI shape as an opaque gray image, or nil if it isn't ready.
    func mask(for shape: MaskShape) -> CIImage?
}

/// Turns mask layers into gray mask images and blends their local adjustments in.
///
/// Masks are defined on the original image (before crop and perspective), so they
/// apply before geometry in the grade graph. Every shape is resolution
/// independent: gradients and strokes are normalized, and AI masks are scaled to
/// whatever extent is being rendered.
public enum MaskRenderer {
    /// Applies every enabled layer, in order, or only those before `stop`. Also returns
    /// the mask of the layer `inputs.maskOverlay` names, which the grade graph tints
    /// red once the photo is finished, so the film LUT, glow and vignette don't
    /// recolor or dim it.
    ///
    /// `guide` is a smaller copy of `image`, graded the same way up to the masks (from
    /// `GradeInputs.presenceGuide`). The layers run on it too, so each layer's clarity
    /// and dehaze take their wide blurs and haze estimate from it, as the global ones
    /// do. Without it, a zoomed-in view or a full-size save blurs at full resolution,
    /// and dehaze shrinks the whole full-resolution frame to estimate the haze: a
    /// zoomed-in 61 MP photo with two masked dehazes ended the app on an iPhone.
    public static func apply(_ layers: [MaskLayer], to image: CIImage, guide: CIImage? = nil, inputs: GradeInputs,
                             before stop: UUID? = nil) -> (image: CIImage, overlay: CIImage?) {
        var output = image
        var guideOutput = guide
        var overlay: CIImage?
        for layer in layers where layer.isEnabled {
            if layer.id == stop { break }
            guard let mask = maskImage(layer, extent: image.extent, current: output, ai: inputs.aiMasks) else { continue }
            if layer.id == inputs.maskOverlay { overlay = mask }
            let hasAdjustments = layer.adjustments.values.contains { $0 != 0 }
            guard hasAdjustments, layer.amount > 0 else { continue }
            output = blend(applyLocal(layer.adjustments, to: output, guide: guideOutput), over: output, mask: mask, amount: layer.amount)
            // The guide takes the same layer, so the layers after this one find it in step.
            if let small = guideOutput, let smallMask = maskImage(layer, extent: small.extent, current: small, ai: inputs.aiMasks) {
                guideOutput = blend(applyLocal(layer.adjustments, to: small), over: small, mask: smallMask, amount: layer.amount)
            }
        }
        return (output, overlay)
    }

    /// `adjusted` over `image` where `mask` is white, at `amount`.
    private static func blend(_ adjusted: CIImage, over image: CIImage, mask: CIImage, amount: Double) -> CIImage {
        let weighted = amount >= 1 ? mask : scale(mask, by: amount)
        return adjusted.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image,
            kCIInputMaskImageKey: weighted,
        ]).cropped(to: image.extent)
    }

    /// Whether any enabled layer before `stop` has clarity or dehaze, the adjustments
    /// whose blurs come from a guide.
    static func needsGuide(_ layers: [MaskLayer], before stop: UUID? = nil) -> Bool {
        for layer in layers where layer.isEnabled {
            if layer.id == stop { return false }
            if layer.amount > 0, [ParamKey.clarity, .dehaze].contains(where: { (layer.adjustments[$0] ?? 0) != 0 }) { return true }
        }
        return false
    }

    /// The combined mask of a layer, or nil when it has no components.
    public static func maskImage(_ layer: MaskLayer, extent: CGRect, current: CIImage, ai: (any AIMaskProvider)?) -> CIImage? {
        var result: CIImage?
        for component in layer.components {
            var mask = componentImage(component.shape, extent: extent, current: current, ai: ai)
            if let placement = component.placement { mask = placed(mask, placement, extent: extent) }
            if component.inverted { mask = mask.applyingFilter("CIColorInvert") }
            switch component.operation {
            case .add:
                result = result.map { mask.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: $0]) } ?? mask
            case .subtract:
                let base = result ?? black(extent)
                result = mask.applyingFilter("CIColorInvert").applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: base])
            case .intersect:
                let base = result ?? black(extent)
                result = mask.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: base])
            }
        }
        return result?.cropped(to: extent)
    }

    static func componentImage(_ shape: MaskShape, extent: CGRect, current: CIImage, ai: (any AIMaskProvider)?) -> CIImage {
        func point(_ p: NormalizedPoint) -> CGPoint {
            CGPoint(x: extent.minX + p.x * extent.width, y: extent.minY + (1 - p.y) * extent.height)
        }
        switch shape {
        case .linear(let start, let end):
            return CIFilter(name: "CISmoothLinearGradient", parameters: [
                "inputPoint0": CIVector(cgPoint: point(start)),
                "inputPoint1": CIVector(cgPoint: point(end)),
                "inputColor0": CIColor.white,
                "inputColor1": CIColor.black,
            ])!.outputImage!.cropped(to: extent)

        case .radial(let center, let radiusX, let radiusY, let angle, let feather):
            let unit = 1000.0
            let gradient = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: 0, y: 0),
                "inputRadius0": unit * max(1 - feather, 0.001),
                "inputRadius1": unit,
                "inputColor0": CIColor.white,
                "inputColor1": CIColor.black,
            ])!.outputImage!
            let c = point(center)
            let transform = CGAffineTransform(scaleX: max(radiusX * extent.width, 1) / unit, y: max(radiusY * extent.height, 1) / unit)
                .concatenating(CGAffineTransform(rotationAngle: -angle * .pi / 180))
                .concatenating(CGAffineTransform(translationX: c.x, y: c.y))
            return gradient.transformed(by: transform).cropped(to: extent)

        case .brush(let strokes):
            guard let raster = BrushRasterizer.image(strokes, aspect: extent.width / extent.height) else { return black(extent) }
            return fit(CIImage(cgImage: raster), to: extent)

        case .luminance(let low, let high, let feather):
            return Kernels.compiled.luminanceMask.apply(extent: extent, arguments: [current, CIVector(x: low, y: high, z: feather)]) ?? black(extent)

        case .color(let l, let a, let b, let range):
            return Kernels.compiled.colorMask.apply(extent: extent, arguments: [current, CIVector(x: l, y: a, z: b, w: range)]) ?? black(extent)

        case .ai(kind: .background):
            // The inverse of the subject; with no subject yet, there's no background either.
            guard let subject = ai?.mask(for: .ai(kind: .subject)) else { return black(extent) }
            return fit(subject, to: extent).applyingFilter("CIColorInvert")
        case .ai, .object:
            guard let mask = ai?.mask(for: shape) else { return black(extent) }
            return fit(mask, to: extent)
        case .depth(let near, let far, let feather):
            guard let map = ai?.mask(for: .depthMap) else { return black(extent) }
            return Kernels.compiled.depthMask.apply(extent: extent, arguments: [fit(map, to: extent), CIVector(x: near, y: far, z: feather)]) ?? black(extent)
        }
    }

    /// The local look: the same tone, presence and color stages as the global grade.
    /// Clarity's and dehaze's blurs come from `guide` when it's at least 1.5× smaller
    /// (see `apply`).
    static func applyLocal(_ adjustments: [ParamKey: Double], to image: CIImage, guide: CIImage? = nil) -> CIImage {
        var recipe = Recipe()
        let stamp = HLCStamp(millis: 0, node: "mask")
        let neutral = 6500.0
        for (key, value) in adjustments where value != 0 {
            switch key {
            case .localTemperature: recipe.setScalar(.temperature, localTemperature(value, neutral: neutral), at: stamp)
            case .localTint: recipe.setScalar(.tint, value, at: stamp)
            default: recipe.setScalar(key, value, at: stamp)
            }
        }
        let defaults = PhotoDefaults(values: [.temperature: neutral, .tint: 0])
        func upToPresence(_ image: CIImage) -> CIImage {
            GradeGraph.tone(GradeGraph.whiteBalance(image, recipe, defaults), recipe)
        }
        // The guide goes through the same stages up to presence.
        let usesGuide = recipe.scalar(.clarity) != nil || recipe.scalar(.dehaze) != nil
        var output = GradeGraph.presence(upToPresence(image), recipe, guide: usesGuide ? guide.map(upToPresence) : nil)
        output = GradeGraph.color(output, recipe)
        return output
    }

    /// A mask's Temperature (-100...100) as the light it renders "as if lit by", around
    /// `neutral`. Even steps in mired (a million over kelvin) look even, so ±100 is
    /// ±75 mired: about 4370 K and 12,700 K around 6500 K. It used to be 30 K a step,
    /// which warmed about a third as far as it cooled (−49 mired at +100, +132 at −100).
    static func localTemperature(_ value: Double, neutral: Double) -> Double {
        1_000_000 / (1_000_000 / neutral - 0.75 * min(max(value, -100), 100))
    }

    static func black(_ extent: CGRect) -> CIImage {
        CIImage(color: .black).cropped(to: extent)
    }

    static func scale(_ mask: CIImage, by amount: Double) -> CIImage {
        mask.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: amount, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: amount, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: amount, w: 0),
        ])
    }

    /// A part's mask moved, resized or turned. What comes in from past the frame
    /// continues its edge: a sky or a subject cut off by the frame stays cut off by it.
    static func placed(_ mask: CIImage, _ transform: MaskTransform, extent: CGRect) -> CIImage {
        mask.clampedToExtent().transformed(by: transform.affine(in: extent)).cropped(to: extent)
    }

    /// The box around what a movable part selects before its transform, on the
    /// original: the frame the editor's move tool draws. Nil when there's nothing to
    /// show yet (an AI mask still computing, or an empty brush).
    ///
    /// Renders the part small and finds where it's above 5%, so feathered edges and
    /// erased strokes count as they show. Cached by content, since the tool asks for
    /// it on every drag.
    public static func bounds(of shape: MaskShape, aspect: Double, ai: (any AIMaskProvider)?) -> NormalizedRect? {
        guard shape.isMovable, aspect > 0 else { return nil }
        if case .brush(let strokes) = shape, strokes.allSatisfy({ $0.erase || $0.points.isEmpty }) { return nil }
        // An AI mask is measured once it's computed, and again if it's computed afresh
        // (after a lens change), so its entry remembers which image it measured.
        var source: CIImage?
        if shape.isAI {
            source = ai?.mask(for: AIMaskStore.canonical(shape))
            guard source != nil else { return nil }
        }
        var hasher = Hasher()
        hasher.combine(shape)
        hasher.combine(Int(aspect * 1000))
        let key = hasher.finalize()
        if let hit = boundsCache.withLock({ $0[key] }), hit.source?.value === source { return hit.rect }

        let longEdge = 256.0
        let width = Int(aspect >= 1 ? longEdge : max(longEdge * aspect, 1))
        let height = Int(aspect >= 1 ? max(longEdge / aspect, 1) : longEdge)
        let extent = CGRect(x: 0, y: 0, width: width, height: height)
        let image = componentImage(shape, extent: extent, current: black(extent), ai: ai)
        var pixels = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { raw in
            RenderContext.shared.render(image, toBitmap: raw.baseAddress!, rowBytes: width, bounds: extent, format: .L8, colorSpace: nil)
        }
        var minX = width, minY = height, maxX = -1, maxY = -1
        for row in 0..<height {
            for column in 0..<width where pixels[row * width + column] > 12 {
                minX = min(minX, column); maxX = max(maxX, column)
                minY = min(minY, row); maxY = max(maxY, row)
            }
        }
        var rect: NormalizedRect?
        if maxX >= minX, maxY >= minY {
            // The bitmap's first row is the image's top, as normalized points count.
            rect = NormalizedRect(
                x: Double(minX) / Double(width), y: Double(minY) / Double(height),
                width: Double(maxX - minX + 1) / Double(width), height: Double(maxY - minY + 1) / Double(height)
            )
        }
        boundsCache.withLock { cache in
            if cache.count > 64 { cache.removeAll() }
            cache[key] = (rect, source.map { UncheckedBox($0) })
        }
        return rect
    }

    private static let boundsCache = Mutex<[Int: (rect: NormalizedRect?, source: UncheckedBox<CIImage>?)]>([:])

    /// Stretches a mask image over `extent`, smoothly.
    static func fit(_ mask: CIImage, to extent: CGRect) -> CIImage {
        let source = mask.extent
        guard source.width > 0, source.height > 0 else { return black(extent) }
        let transform = CGAffineTransform(translationX: -source.minX, y: -source.minY)
            .concatenating(CGAffineTransform(scaleX: extent.width / source.width, y: extent.height / source.height))
            .concatenating(CGAffineTransform(translationX: extent.minX, y: extent.minY))
        return mask.clampedToExtent().transformed(by: transform).cropped(to: extent)
    }
}

/// Part of a brush stroke's path (a segment, or one of its points) and the convex
/// region of pixels it's measured over: the pixels inside `disk` of `from`, if any,
/// where `normal · p <= limit` for each plane.
private struct StrokePiece {
    var from: SIMD2<Float>
    var along: SIMD2<Float>
    var disk: Float?
    var planes: [(normal: SIMD2<Float>, limit: Float)]

    init(from: SIMD2<Float>, along: SIMD2<Float>, disk: Float? = nil, planes: [(normal: SIMD2<Float>, limit: Float)] = []) {
        self.from = from
        self.along = along
        self.disk = disk
        self.planes = planes
    }

    /// The rows the region can reach.
    func rows(outer: Float) -> (Int, Int) {
        let reach = disk ?? outer + 1
        let top = min(from.y, from.y + along.y) - reach, bottom = max(from.y, from.y + along.y) + reach
        return (Int(top.rounded(.down)), Int(bottom.rounded(.up)))
    }

    /// Where the region crosses the row of pixel centers at `y`, clipped to `low...high`.
    func span(atRow y: Float, within low: Float, _ high: Float) -> (Float, Float)? {
        var low = low, high = high
        if let disk {
            let dy = y - from.y, half2 = disk * disk - dy * dy
            guard half2 >= 0 else { return nil }
            let half = half2.squareRoot()
            low = max(low, from.x - half)
            high = min(high, from.x + half)
        }
        for (normal, limit) in planes {
            let rest = limit - normal.y * y
            if abs(normal.x) < 1e-6 {
                if rest < 0 { return nil }
            } else if normal.x > 0 {
                high = min(high, rest / normal.x)
            } else {
                low = max(low, rest / normal.x)
            }
        }
        return low <= high ? (low, high) : nil
    }
}

/// Rasterizes brush strokes into a gray mask, cached by content.
///
/// A stroke is full strength out to `1 − feather` of its radius from its path, then
/// fades to nothing at the radius along a smoothstep, at `flow` opacity, painted over
/// what's below it (or, erasing, taken out of it). The pixels are the linear weights
/// the layer blends with, in a linear gray image, so Core Image reads them unchanged.
///
/// This used to draw a solid core with a Core Graphics shadow for the feather, in
/// gamma 2.2 gray: read as linear, the edge fell off a cliff from full strength to
/// 20% partway out, and flow went in twice, so 50% flow painted at 35%.
enum BrushRasterizer {
    static let longEdge = 1024
    /// Room for every brush mask and retouch spot of a busy photo (8-bit gray, under 1 MB each),
    /// so building the graph for a slider move never rasterizes on the main thread.
    static let cacheLimit = 96
    private static let cache = Mutex<(images: [Int: UncheckedBox<CGImage>], order: [Int])>(([:], []))

    /// `fillingEnclosed` paints areas the strokes fully enclose, so circling an
    /// object selects all of it (as Photoshop's Remove tool does).
    static func image(_ strokes: [BrushStroke], aspect: Double, fillingEnclosed: Bool = false) -> CGImage? {
        var hasher = Hasher()
        hasher.combine(strokes)
        hasher.combine(Int(aspect * 1000))
        hasher.combine(fillingEnclosed)
        let key = hasher.finalize()
        if let hit = cache.withLock({ $0.images[key] }) { return hit.value }

        let width = aspect >= 1 ? longEdge : max(Int(Double(longEdge) * aspect), 1)
        let height = aspect >= 1 ? max(Int(Double(longEdge) / aspect), 1) : longEdge
        var coverage = [Float](repeating: 0, count: width * height)
        for stroke in strokes where !stroke.points.isEmpty {
            paint(stroke, into: &coverage, width: width, height: height)
        }
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpace(name: CGColorSpace.linearGray)!, bitmapInfo: CGImageAlphaInfo.none.rawValue
        ), let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var pixels = UnsafeMutableBufferPointer(start: data, count: width * height)
        vDSP.convertElements(of: vDSP.multiply(255, coverage), to: &pixels, rounding: .towardNearestInteger)
        if fillingEnclosed { fillEnclosed(context, width: width, height: height) }
        guard let image = context.makeImage() else { return nil }
        cache.withLock { cache in
            // Evict the oldest entries first.
            if cache.images[key] == nil { cache.order.append(key) }
            cache.images[key] = UncheckedBox(image)
            while cache.order.count > cacheLimit { cache.images[cache.order.removeFirst()] = nil }
        }
        return image
    }

    /// Paints one stroke into `coverage` (row 0 is the top, as normalized points count).
    ///
    /// Every pixel's nearest point on the stroke's path is inside one of its segments,
    /// at one of its ends, or at a bend; so the distance is measured only over each
    /// segment's band, each end's half-disk and the wedge outside each bend. That
    /// visits about the stroke's own area once, however closely its points are
    /// recorded, which keeps unoptimized debug builds quick enough to paint with.
    private static func paint(_ stroke: BrushStroke, into coverage: inout [Float], width: Int, height: Int) {
        let outer = Float(max(stroke.radius * Double(max(width, height)), 0.5))
        // At least a pixel of fade, so a hard brush's edge is antialiased.
        let fade = max(outer * Float(min(max(stroke.feather, 0), 1)), 1)
        let inner = outer - fade
        let flow = Float(min(max(stroke.flow, 0), 1)), level: Float = stroke.erase ? 0 : 1
        var path: [SIMD2<Float>] = []
        for point in stroke.points {
            let p = SIMD2(Float(point.x) * Float(width), Float(point.y) * Float(height))
            if let last = path.last, abs(p.x - last.x) < 1e-3, abs(p.y - last.y) < 1e-3 { continue }
            path.append(p)
        }
        guard let first = path.first else { return }
        let low = path.reduce(first) { SIMD2(min($0.x, $1.x), min($0.y, $1.y)) }
        let high = path.reduce(first) { SIMD2(max($0.x, $1.x), max($0.y, $1.y)) }
        let minX = max(Int((low.x - outer).rounded(.down)), 0), maxX = min(Int((high.x + outer).rounded(.up)), width - 1)
        let minY = max(Int((low.y - outer).rounded(.down)), 0), maxY = min(Int((high.y + outer).rounded(.up)), height - 1)
        guard minX <= maxX, minY <= maxY else { return }
        let boxWidth = maxX - minX + 1, boxHeight = maxY - minY + 1

        // The pieces, each a segment (or a point) to measure from over a convex region.
        var pieces: [StrokePiece] = []
        let slack: Float = 0.5  // Pieces overlap a little, so no pixel falls between two.
        func direction(_ i: Int) -> SIMD2<Float> { let d = path[i + 1] - path[i]; return d / (d * d).sum().squareRoot() }
        if path.count == 1 {
            pieces.append(StrokePiece(from: first, along: .zero, disk: outer))
        } else {
            for i in 0..<(path.count - 1) {
                let a = path[i], along = path[i + 1] - path[i], u = direction(i), normal = SIMD2(-u.y, u.x)
                let length = (along * along).sum().squareRoot()
                pieces.append(StrokePiece(from: a, along: along, planes: [
                    (-u, -(u * a).sum() + slack), (u, (u * a).sum() + length + slack),
                    (normal, (normal * a).sum() + outer + slack), (-normal, -(normal * a).sum() + outer + slack),
                ]))
            }
            let start = direction(0), end = direction(path.count - 2), last = path[path.count - 1]
            pieces.append(StrokePiece(from: first, along: .zero, disk: outer, planes: [(start, (start * first).sum() + slack)]))
            pieces.append(StrokePiece(from: last, along: .zero, disk: outer, planes: [(-end, -(end * last).sum() + slack)]))
            for i in stride(from: 1, to: path.count - 1, by: 1) {
                let incoming = direction(i - 1), outgoing = direction(i), v = path[i]
                guard (incoming * outgoing).sum() < 0.99999 else { continue }  // Straight on: the bands meet.
                pieces.append(StrokePiece(from: v, along: .zero, disk: outer, planes: [
                    (-incoming, -(incoming * v).sum() + slack), (outgoing, (outgoing * v).sum() + slack),
                ]))
            }
        }

        // The squared distance to the path from each pixel's center in the stroke's
        // box, and each row's span of pixels any piece reached.
        var nearest = [Float](repeating: .infinity, count: boxWidth * boxHeight)
        var spanStart = [Int](repeating: Int.max, count: boxHeight), spanEnd = [Int](repeating: -1, count: boxHeight)
        nearest.withUnsafeMutableBufferPointer { nearest in
            for piece in pieces {
                let (top, bottom) = piece.rows(outer: outer)
                let firstRow = max(top, minY), lastRow = min(bottom, maxY)
                guard firstRow <= lastRow else { continue }
                for y in firstRow...lastRow {
                    let center = Float(y) + 0.5
                    guard let (from, to) = piece.span(atRow: center, within: Float(minX) + 0.5, Float(maxX) + 0.5) else { continue }
                    let x0 = max(Int((from - 0.5).rounded(.up)), minX), x1 = min(Int((to - 0.5).rounded(.down)), maxX)
                    guard x0 <= x1 else { continue }
                    let ax = piece.from.x, ay = piece.from.y, dx = piece.along.x, dy = piece.along.y
                    let length2 = dx * dx + dy * dy, py = center - ay, row = (y - minY) * boxWidth - minX
                    for x in x0...x1 {
                        let px = Float(x) + 0.5 - ax
                        var t: Float = 0
                        if length2 > 0 {
                            t = (px * dx + py * dy) / length2
                            if t < 0 { t = 0 } else if t > 1 { t = 1 }
                        }
                        let ex = px - dx * t, ey = py - dy * t
                        let d2 = ex * ex + ey * ey
                        if d2 < nearest[row + x] { nearest[row + x] = d2 }
                    }
                    spanStart[y - minY] = min(spanStart[y - minY], x0)
                    spanEnd[y - minY] = max(spanEnd[y - minY], x1)
                }
            }
        }
        let outer2 = outer * outer
        nearest.withUnsafeBufferPointer { nearest in
            coverage.withUnsafeMutableBufferPointer { coverage in
                for y in 0..<boxHeight where spanStart[y] <= spanEnd[y] {
                    let row = y * boxWidth - minX, target = (minY + y) * width
                    for x in spanStart[y]...spanEnd[y] {
                        let d2 = nearest[row + x]
                        guard d2 < outer2 else { continue }
                        var t = (d2.squareRoot() - inner) / fade
                        if t < 0 { t = 0 } else if t > 1 { t = 1 }
                        let weight = flow * (1 - t * t * (3 - 2 * t))
                        coverage[target + x] += (level - coverage[target + x]) * weight
                    }
                }
            }
        }
    }

    /// Paints every unpainted pixel the outside can't reach: a flood fill from
    /// the border through pixels below half strength.
    private static func fillEnclosed(_ context: CGContext, width: Int, height: Int) {
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return }
        let row = context.bytesPerRow
        var outside = [Bool](repeating: false, count: width * height)
        var stack: [Int] = []
        func visit(_ x: Int, _ y: Int) {
            let i = y * width + x
            guard !outside[i], data[y * row + x] < 128 else { return }
            outside[i] = true
            stack.append(i)
        }
        for x in 0..<width { visit(x, 0); visit(x, height - 1) }
        for y in 0..<height { visit(0, y); visit(width - 1, y) }
        while let i = stack.popLast() {
            let x = i % width, y = i / width
            if x > 0 { visit(x - 1, y) }
            if x < width - 1 { visit(x + 1, y) }
            if y > 0 { visit(x, y - 1) }
            if y < height - 1 { visit(x, y + 1) }
        }
        for y in 0..<height {
            for x in 0..<width where !outside[y * width + x] { data[y * row + x] = 255 }
        }
    }
}
