import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// "Match camera JPEG": fits this app's tone and color controls to the camera's own
/// JPEG, the preview embedded in the RAW, so an edit starts from what the camera
/// showed. That covers its look or film simulation, the photographer's recipe and the
/// choices it made for this one shot (auto DRO, D-Range priority, highlight and
/// shadow tone), which a fixed preset for the look can't know.
///
/// The result is a preset made for this photo: ordinary slider values the user can
/// keep editing, apply at an amount, undo or save. Nothing new goes in the recipe.
///
/// The fit is coordinate descent on mean ΔE2000 between 8×8 blocks of the two images
/// at a small size, with a small cost for moving each control, so it doesn't chase
/// colors the photo barely has. Blocks the camera clipped are left out, so the fit
/// keeps the RAW's highlight headroom instead of copying the clipping. Grain,
/// sharpening and noise reduction don't show at this size and aren't fitted.
public enum CameraMatch {
    /// The groups a match sets. Like any preset, it resets the ones it applies.
    /// White balance goes back to as shot, which is what the camera's JPEG used.
    public static let groups: Set<PasteGroup> = [.whiteBalance, .light, .color, .grade, .filmLUT, .effects]

    public struct Result: Sendable {
        /// The fitted look as a preset for this photo.
        public var preset: Preset
        /// Mean block ΔE2000 against the camera's JPEG with the starting look, and fitted.
        public var startError: Double
        public var error: Double
        /// How many trial renders the fit took.
        public var renders: Int
    }

    public enum MatchError: Error, LocalizedError {
        case noCameraJPEG
        case renderFailed

        public var errorDescription: String? {
            switch self {
            case .noCameraJPEG: "This photo has no camera JPEG to match."
            case .renderFailed: "The photo couldn't be rendered for matching."
            }
        }
    }

    /// The camera's JPEG embedded in a RAW, or nil when the file has none. Unlike
    /// `EmbeddedPreview.load`, it never renders one from the RAW itself.
    public static func cameraJPEG(_ url: URL, maxPixelSize: Int = 1024) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
            kCGImageSourceCreateThumbnailFromImageAlways: false,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Fits a look to `reference`, the camera's JPEG.
    ///
    /// - Parameters:
    ///   - recipe: the photo's edit. Its other groups (masks, presence the match
    ///     doesn't fit, detail) render as they are; crop, geometry and the border don't.
    ///   - base: the ungraded decode, any size of at least `gridLongEdge`.
    ///   - start: the look to start from, usually the camera's look (`SourceInfo.cameraLook`).
    ///   - inputs: the editor's grade inputs, for LUTs and AI masks.
    ///   - progress: called with 0...1 as the fit narrows its steps.
    /// Checks for task cancellation between renders.
    public static func fit(
        recipe: Recipe, base: CIImage, reference: CGImage, start: Preset?, inputs: GradeInputs,
        gridLongEdge: Int = 320, progress: (Double) -> Void = { _ in }
    ) throws -> Result {
        let signpostID = Signposts.render.makeSignpostID()
        let state = Signposts.render.beginInterval("Camera match", id: signpostID)
        defer { Signposts.render.endInterval("Camera match", state) }

        let aspect = Double(reference.width) / Double(reference.height)
        let width = aspect >= 1 ? gridLongEdge : Int((Double(gridLongEdge) * aspect).rounded())
        let height = aspect >= 1 ? Int((Double(gridLongEdge) / aspect).rounded()) : gridLongEdge
        let target = LabGrid(reference, width: width, height: height)
        guard let small = smallBase(base, width: width, height: height) else { throw MatchError.renderFailed }

        var inputs = inputs
        inputs.applyGeometry = false
        inputs.applyFinishing = false
        inputs.showClipping = false
        inputs.maskOverlay = nil
        inputs.hslSelection = nil
        inputs.presenceGuide = nil
        let defaults = inputs.defaults
        let stamp = HLCStamp(millis: 0, node: "match")
        let startPreset = start.map { preset in
            var copy = preset
            copy.groups = groups
            return copy
        } ?? Preset(name: "", groups: groups, params: [:])
        let knobs = Knob.all(defaults: defaults)

        var renders = 0
        var bitmap = [UInt8](repeating: 0, count: width * height * 4)
        func score(_ params: [ParamKey: ParamValue]) throws -> Double {
            try Task.checkCancellation()
            var preset = startPreset
            preset.params = params
            let trial = recipe.applying(preset, amount: 1, defaults: defaults, stamp: stamp)
            let graded = GradeGraph.apply(trial, to: small, inputs: inputs)
            bitmap.withUnsafeMutableBytes { pointer in
                RenderContext.shared.render(graded, toBitmap: pointer.baseAddress!, rowBytes: width * 4,
                                            bounds: CGRect(x: 0, y: 0, width: width, height: height),
                                            format: .RGBA8, colorSpace: RenderContext.sRGB)
            }
            renders += 1
            return target.blockError(against: LabGrid(sRGB: bitmap, width: width, height: height))
        }

        let startParams = startPreset.params
        // Moving a control across its whole range costs `cost` ΔE, so changes must earn their keep.
        func objective(_ params: [ParamKey: ParamValue]) throws -> Double {
            let penalty = knobs.reduce(0) { total, knob in
                total + knob.cost * abs(knob.get(params) - knob.get(startParams)) / (knob.range.upperBound - knob.range.lowerBound)
            }
            return try score(params) + penalty
        }

        var params = startParams
        let startError = try score(params)
        var best = try objective(params)
        let scales = [1.0, 0.5, 0.25, 0.125]
        let maxPasses = 6
        for (stage, scale) in scales.enumerated() {
            var improved = true
            var passes = 0
            while improved && passes < maxPasses {
                improved = false
                passes += 1
                for knob in knobs {
                    let current = knob.get(params)
                    for direction in [1.0, -1.0] {
                        let value = min(max(current + direction * knob.step * scale, knob.range.lowerBound), knob.range.upperBound)
                        guard value != current else { continue }
                        var trial = params
                        knob.set(&trial, value)
                        let s = try objective(trial)
                        if s < best - 1e-4 { best = s; params = trial; improved = true; break }
                    }
                }
                progress((Double(stage) + Double(passes) / Double(maxPasses)) / Double(scales.count))
            }
            progress(Double(stage + 1) / Double(scales.count))
        }

        var preset = startPreset
        preset.id = UUID()
        preset.name = "Camera JPEG match"
        preset.collection = nil
        preset.isBuiltIn = false
        preset.params = params
        return Result(preset: preset, startError: startError, error: try score(params), renders: renders)
    }

    /// The decode, center-cropped to the camera JPEG's aspect ratio (it may be cropped
    /// in camera, e.g. 16:9) and shrunk to the grid once, so trial renders grade only
    /// the grid's pixels. Rendered without color management to keep the working-space
    /// values as they are.
    static func smallBase(_ base: CIImage, width: Int, height: Int) -> CIImage? {
        var extent = base.extent
        guard extent.width > 0, extent.height > 0, extent.width.isFinite else { return nil }
        let aspect = Double(width) / Double(height)
        if Double(extent.width / extent.height) > aspect {
            let w = extent.height * aspect
            extent = CGRect(x: extent.midX - w / 2, y: extent.minY, width: w, height: extent.height)
        } else {
            let h = extent.width / aspect
            extent = CGRect(x: extent.minX, y: extent.midY - h / 2, width: extent.width, height: h)
        }
        let scale = Double(height) / extent.height
        let shrunk = base.cropped(to: extent)
            .transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: scale,
                kCIInputAspectRatioKey: (Double(width) / extent.width) / scale,
            ])
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        let rowBytes = width * 8
        var data = Data(count: rowBytes * height)
        data.withUnsafeMutableBytes { pointer in
            RenderContext.shared.render(shrunk, toBitmap: pointer.baseAddress!, rowBytes: rowBytes,
                                        bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAh, colorSpace: nil)
        }
        return CIImage(bitmapData: data, bytesPerRow: rowBytes, size: CGSize(width: width, height: height), format: .RGBAh, colorSpace: nil)
    }

    /// One control the fit moves: how to read and write it, its bounds, its coarsest
    /// step and what moving it across its whole range costs.
    struct Knob {
        var key: ParamKey
        var get: ([ParamKey: ParamValue]) -> Double
        var set: (inout [ParamKey: ParamValue], Double) -> Void
        var range: ClosedRange<Double>
        var step: Double
        var cost = 0.05

        static func all(defaults: PhotoDefaults) -> [Knob] {
            func scalar(_ key: ParamKey, _ range: ClosedRange<Double>, _ step: Double = 8) -> Knob {
                let fallback = defaults.value(for: key)
                return Knob(key: key,
                            get: { $0[key]?.scalarValue ?? fallback },
                            set: { $0[key] = abs($1 - fallback) < 0.01 ? nil : .scalar($1) }, range: range, step: step)
            }
            func wheel(_ range: ToneRange, axis: Int) -> Knob {
                let key = ParamKey.gradeWheel(range)
                return Knob(key: key,
                            get: { if case .point(let x, let y)? = $0[key] { axis == 0 ? x : y } else { 0 } },
                            set: { params, value in
                                var (x, y) = (0.0, 0.0)
                                if case .point(let px, let py)? = params[key] { (x, y) = (px, py) }
                                if axis == 0 { x = value } else { y = value }
                                params[key] = abs(x) < 0.001 && abs(y) < 0.001 ? nil : .point(x: x, y: y)
                            }, range: -0.4...0.4, step: 0.08)
            }
            func curve(_ index: Int, _ range: ClosedRange<Double>) -> Knob {
                Knob(key: .toneCurve,
                     get: { curveYs($0)[index] },
                     set: { params, value in
                         var ys = curveYs(params)
                         ys[index] = value
                         params[.toneCurve] = .curve(zip(curveXs, ys).map { CurvePoint(x: $0, y: $1) })
                     }, range: range, step: 0.04)
            }
            var knobs = [
                scalar(.exposure, -1.5...1.5, 0.25),
                scalar(.contrast, -50...60), scalar(.highlights, -70...40), scalar(.shadows, -50...60),
                scalar(.whites, -50...50), scalar(.blacks, -50...40), scalar(.saturation, -60...40), scalar(.vibrance, -50...50),
                curve(0, 0...0.12), curve(1, 0.1...0.4), curve(2, 0.35...0.65), curve(3, 0.6...0.9), curve(4, 0.88...1),
            ]
            // Per-hue controls only fit the colors this one photo has, so they cost more
            // to move and stay within a narrower range.
            for band in HueBand.allCases {
                for (component, range) in [(HSLComponent.hue, -15.0...15.0), (.saturation, -25.0...25.0), (.luminance, -15.0...15.0)] {
                    var knob = scalar(.hsl(band, component), range, 5)
                    knob.cost = 0.6
                    knobs.append(knob)
                }
            }
            for range in [ToneRange.shadows, .midtones, .highlights] { knobs += [wheel(range, axis: 0), wheel(range, axis: 1)] }
            return knobs
        }

        static let curveXs = [0.0, 0.25, 0.5, 0.75, 1.0]

        /// The stored tone curve sampled at the fit's knots (linear between its points).
        static func curveYs(_ params: [ParamKey: ParamValue]) -> [Double] {
            guard case .curve(let points)? = params[.toneCurve], !points.isEmpty else { return curveXs }
            let sorted = points.sorted { $0.x < $1.x }
            return curveXs.map { x in
                guard let upper = sorted.firstIndex(where: { $0.x >= x }) else { return sorted.last!.y }
                if upper == 0 { return sorted[0].y }
                let a = sorted[upper - 1], b = sorted[upper]
                return a.y + (b.y - a.y) * (x - a.x) / max(b.x - a.x, 1e-9)
            }
        }
    }
}

/// An image on a small fixed grid, for comparing two renders of the same frame by
/// CIEDE2000. Pixels are kept in linear light; blocks are averaged in linear light,
/// then converted to CIELAB (D65) once, so comparing blocks is cheap.
public struct LabGrid: Sendable {
    public static let block = 8
    public let width: Int
    public let height: Int
    /// Linear sRGB per pixel, three values each.
    private var linearPixels: [Float] = []
    /// CIELAB per 8×8 block, row by row.
    public private(set) var blocks: [(L: Double, a: Double, b: Double)] = []
    /// Per block: whether the camera clipped it (a third of its pixels at the top of
    /// some channel). Clipped blocks don't count in `blockError`.
    public private(set) var clipped: [Bool] = []

    /// `image` resampled to the grid through an 8-bit sRGB context.
    public init(_ image: CGImage, width: Int, height: Int) {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        if let context = CGContext(data: &rgba, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                   space: RenderContext.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        self.init(sRGB: rgba, width: width, height: height)
    }

    /// RGBA8 sRGB pixels, `width × height`.
    public init(sRGB rgba: [UInt8], width: Int, height: Int) {
        self.width = width
        self.height = height
        let table = Self.linear
        let block = Self.block
        let columns = width / block, rows = height / block
        linearPixels = [Float](repeating: 0, count: width * height * 3)
        var sums = [Double](repeating: 0, count: columns * rows * 3)
        var clippedCounts = [Int](repeating: 0, count: columns * rows)
        rgba.withUnsafeBufferPointer { source in
            linearPixels.withUnsafeMutableBufferPointer { pixels in
                for y in 0..<height {
                    let row = y / block
                    for x in 0..<width {
                        let i = (y * width + x) * 4, o = (y * width + x) * 3
                        let r = table[Int(source[i])], g = table[Int(source[i + 1])], b = table[Int(source[i + 2])]
                        pixels[o] = r; pixels[o + 1] = g; pixels[o + 2] = b
                        let column = x / block
                        guard row < rows, column < columns else { continue }
                        let cell = row * columns + column
                        sums[cell * 3] += Double(r); sums[cell * 3 + 1] += Double(g); sums[cell * 3 + 2] += Double(b)
                        if max(source[i], source[i + 1], source[i + 2]) >= 253 { clippedCounts[cell] += 1 }
                    }
                }
            }
        }
        let n = Double(block * block)
        blocks = (0..<columns * rows).map { Self.lab(linear: sums[$0 * 3] / n, sums[$0 * 3 + 1] / n, sums[$0 * 3 + 2] / n) }
        clipped = clippedCounts.map { $0 * 3 > block * block }
    }

    private func pixelLab(_ index: Int) -> (L: Double, a: Double, b: Double) {
        Self.lab(linear: Double(linearPixels[index * 3]), Double(linearPixels[index * 3 + 1]), Double(linearPixels[index * 3 + 2]))
    }

    private var pixelLabs: [(L: Double, a: Double, b: Double)] { (0..<width * height).map(pixelLab) }

    public var mean: (L: Double, a: Double, b: Double) {
        let labs = pixelLabs, n = Double(labs.count)
        return (labs.map(\.L).reduce(0, +) / n, labs.map(\.a).reduce(0, +) / n, labs.map(\.b).reduce(0, +) / n)
    }

    public var meanChroma: Double { pixelLabs.map { ($0.a * $0.a + $0.b * $0.b).squareRoot() }.reduce(0, +) / Double(width * height) }

    /// Mean ΔE2000 per pixel.
    public func pixelError(against other: LabGrid) -> Double {
        zip(pixelLabs, other.pixelLabs).map { Self.deltaE2000($0, $1) }.reduce(0, +) / Double(width * height)
    }

    /// Mean ΔE2000 between 8×8 blocks, which is less sensitive to sharpening, noise and
    /// framing a pixel off. Leaves out blocks `self` clipped.
    public func blockError(against other: LabGrid) -> Double {
        var total = 0.0, count = 0
        for index in blocks.indices where !clipped[index] {
            total += Self.deltaE2000(blocks[index], other.blocks[index])
            count += 1
        }
        return count > 0 ? total / Double(count) : 0
    }

    private static let linear: [Float] = (0..<256).map { Float(ColorMath.srgbToLinear(Double($0) / 255)) }

    /// Linear sRGB to CIELAB (D65).
    static func lab(linear r: Double, _ g: Double, _ b: Double) -> (L: Double, a: Double, b: Double) {
        let x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047
        let y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
        let z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883
        func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
        return (116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z)))
    }

    /// CIEDE2000 (Sharma, Wu and Dalal's formulation).
    public static func deltaE2000(_ p: (L: Double, a: Double, b: Double), _ q: (L: Double, a: Double, b: Double)) -> Double {
        let rad = Double.pi / 180
        let c1 = (p.a * p.a + p.b * p.b).squareRoot(), c2 = (q.a * q.a + q.b * q.b).squareRoot()
        let cBar = (c1 + c2) / 2
        let g = 0.5 * (1 - (pow(cBar, 7) / (pow(cBar, 7) + pow(25, 7))).squareRoot())
        let a1 = (1 + g) * p.a, a2 = (1 + g) * q.a
        let c1p = (a1 * a1 + p.b * p.b).squareRoot(), c2p = (a2 * a2 + q.b * q.b).squareRoot()
        func hue(_ b: Double, _ a: Double) -> Double {
            guard a != 0 || b != 0 else { return 0 }
            let h = atan2(b, a) / rad
            return h < 0 ? h + 360 : h
        }
        let h1 = hue(p.b, a1), h2 = hue(q.b, a2)
        let dL = q.L - p.L, dC = c2p - c1p
        var dh = 0.0
        if c1p * c2p != 0 {
            dh = h2 - h1
            if dh > 180 { dh -= 360 } else if dh < -180 { dh += 360 }
        }
        let dH = 2 * (c1p * c2p).squareRoot() * sin(dh / 2 * rad)
        let lBar = (p.L + q.L) / 2, cBarP = (c1p + c2p) / 2
        var hBar = h1 + h2
        if c1p * c2p != 0 {
            if abs(h1 - h2) <= 180 { hBar /= 2 } else { hBar = h1 + h2 < 360 ? (h1 + h2 + 360) / 2 : (h1 + h2 - 360) / 2 }
        }
        let t = 1 - 0.17 * cos((hBar - 30) * rad) + 0.24 * cos(2 * hBar * rad) + 0.32 * cos((3 * hBar + 6) * rad) - 0.20 * cos((4 * hBar - 63) * rad)
        let dTheta = 30 * exp(-pow((hBar - 275) / 25, 2))
        let rc = 2 * (pow(cBarP, 7) / (pow(cBarP, 7) + pow(25, 7))).squareRoot()
        let sl = 1 + 0.015 * pow(lBar - 50, 2) / (20 + pow(lBar - 50, 2)).squareRoot()
        let sc = 1 + 0.045 * cBarP, sh = 1 + 0.015 * cBarP * t
        let rt = -sin(2 * dTheta * rad) * rc
        let l = dL / sl, c = dC / sc, h = dH / sh
        return (l * l + c * c + h * h + rt * c * h).squareRoot()
    }
}
