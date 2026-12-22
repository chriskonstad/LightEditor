import CoreImage

/// The tone curve stage: the RGB curve, then the Red, Green and Blue curves, then Luma.
///
/// The channel curves are Core Image's `CIColorCurves`, one pass however many are
/// edited, because the RGB curve is folded into each channel's table. Like any RGB
/// curve, they change saturation along with contrast. The luma curve doesn't: a kernel
/// gives each pixel its new brightness and keeps its hue and saturation.
public enum ToneCurves {
    /// Curves run on gamma-encoded Display P3: `CIColorCurves` clamps each channel to
    /// 0...1 in its space, and P3 holds every color the display and exports can show.
    /// Grays curve the same as in sRGB (same transfer curve and white point).
    static let colorSpace = RenderContext.displayP3

    static func points(_ channel: ToneCurveChannel, in recipe: Recipe) -> [CurvePoint]? {
        guard case .curve(let points)? = recipe[.toneCurve(channel)], !points.isIdentityCurve else { return nil }
        return points
    }

    static func apply(_ recipe: Recipe, to image: CIImage) -> CIImage {
        luma(recipe, channels(recipe, image))
    }

    private static func channels(_ recipe: Recipe, _ image: CIImage) -> CIImage {
        let main = points(.rgb, in: recipe)
        let each = [ToneCurveChannel.red, .green, .blue].map { points($0, in: recipe) }
        guard each.contains(where: { $0 != nil }) else {
            guard let main else { return image }
            // The one curve edits had before 1.0.12: the same table, so they render the same.
            let samples = ToneCurveSampler.sample(main, count: 256)
            return curves(image, samples, samples, samples)
        }
        let input = main.map { ToneCurveSampler.sample($0, count: tableSize) } ?? identity
        let tables = each.map { points -> [Float] in
            guard let points else { return input }
            let table = ToneCurveTable(points)
            return input.map { Float(table.value(at: Double($0))) }
        }
        return curves(image, tables[0], tables[1], tables[2])
    }

    private static func luma(_ recipe: Recipe, _ image: CIImage) -> CIImage {
        guard let points = points(.luma, in: recipe) else { return image }
        // The same luminance as the kernel's, in the linear sRGB working space.
        let weights = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)
        let luminance = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": weights, "inputGVector": weights, "inputBVector": weights,
        ])
        let table = ToneCurveSampler.sample(points, count: tableSize)
        return Kernels.compiled.lumaCurve.apply(
            extent: image.extent, arguments: [image, curves(luminance, table, table, table)]
        ) ?? image
    }

    /// Fine enough that a steep curve through a steep curve stays smooth.
    static let tableSize = 1024
    private static let identity = (0..<tableSize).map { Float($0) / Float(tableSize - 1) }

    private static func curves(_ image: CIImage, _ red: [Float], _ green: [Float], _ blue: [Float]) -> CIImage {
        var rgb = [Float]()
        rgb.reserveCapacity(red.count * 3)
        for index in red.indices { rgb += [red[index], green[index], blue[index]] }
        let filter = CIFilter(name: "CIColorCurves")!
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(rgb.withUnsafeBufferPointer { Data(buffer: $0) }, forKey: "inputCurvesData")
        filter.setValue(CIVector(x: 0, y: 1), forKey: "inputCurvesDomain")
        filter.setValue(colorSpace, forKey: "inputColorSpace")
        return filter.outputImage ?? image
    }
}

/// A tone curve to read single values from, as the render reads it.
public struct ToneCurveTable: Sendable {
    private let samples: [Float]

    public init(_ points: [CurvePoint]) {
        samples = ToneCurveSampler.sample(points, count: ToneCurves.tableSize)
    }

    public func value(at x: Double) -> Double {
        guard x.isFinite else { return 0 }
        let position = min(max(x, 0), 1) * Double(samples.count - 1)
        let index = min(Int(position), samples.count - 2)
        let fraction = position - Double(index)
        return Double(samples[index]) * (1 - fraction) + Double(samples[index + 1]) * fraction
    }
}

/// A tone picked on the photo: the color going into the curves, gamma-encoded
/// Display P3, and from it where that color sits on each curve.
public struct ToneCurveSample: Sendable, Equatable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        (self.red, self.green, self.blue) = (red, green, blue)
    }

    /// Averages a small square around `center` (in the image's own coordinates) of what
    /// `GradeGraph.toneCurveInput` returned, so noise and fine texture don't decide the
    /// tone. Renders on the GPU and waits: call it off the main thread.
    public static func measure(_ image: CIImage, around center: CGPoint, side: Int, context: CIContext = RenderContext.shared) -> ToneCurveSample? {
        let side = min(max(side, 1), 64)
        let square = CGRect(x: (center.x - CGFloat(side) / 2).rounded(), y: (center.y - CGFloat(side) / 2).rounded(),
                            width: CGFloat(side), height: CGFloat(side))
        let inside = square.intersection(image.extent.integral)
        guard !inside.isNull, inside.width >= 1, inside.height >= 1 else { return nil }
        let width = Int(inside.width), height = Int(inside.height)
        var pixels = [SIMD4<Float>](repeating: .zero, count: width * height)
        pixels.withUnsafeMutableBytes { raw in
            context.render(image, toBitmap: raw.baseAddress!, rowBytes: width * MemoryLayout<SIMD4<Float>>.stride,
                           bounds: inside, format: .RGBAf, colorSpace: RenderContext.linearP3)
        }
        // Averaged in linear light, like a blur of the photo would. Clear pixels past a
        // straightened edge don't count.
        let solid = pixels.filter { $0.w > 0.5 && $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }
        guard !solid.isEmpty else { return nil }
        let mean = solid.reduce(SIMD4<Float>.zero, +) / Float(solid.count)
        return ToneCurveSample(red: encode(Double(mean.x)), green: encode(Double(mean.y)), blue: encode(Double(mean.z)))
    }

    /// Where the picked color enters `channel`'s curve, 0...1, after the curves before it.
    /// A color has three values on the RGB curve; its brightness stands for them.
    public func input(to channel: ToneCurveChannel, in recipe: Recipe) -> Double {
        if channel == .rgb { return Self.brightness(red, green, blue) }
        func after(_ channel: ToneCurveChannel, _ value: Double) -> Double {
            ToneCurves.points(channel, in: recipe).map { ToneCurveTable($0).value(at: value) } ?? min(max(value, 0), 1)
        }
        switch channel {
        case .rgb, .red: return after(.rgb, red)
        case .green: return after(.rgb, green)
        case .blue: return after(.rgb, blue)
        case .luma:
            return Self.brightness(after(.red, after(.rgb, red)), after(.green, after(.rgb, green)), after(.blue, after(.rgb, blue)))
        }
    }

    /// Gamma-encoded luminance of a gamma-encoded P3 color.
    private static func brightness(_ red: Double, _ green: Double, _ blue: Double) -> Double {
        encode(0.2289746 * decode(red) + 0.6917385 * decode(green) + 0.0792869 * decode(blue))
    }

    private static func encode(_ value: Double) -> Double {
        let value = min(max(value, 0), 1)
        return value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }

    private static func decode(_ value: Double) -> Double {
        let value = min(max(value, 0), 1)
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
}
