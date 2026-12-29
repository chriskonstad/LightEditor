import CoreImage
import Foundation

/// One-tap "Auto" for the Light group, from the photo's luminance histogram.
///
/// Deliberately gentle: it centers the exposure, opens blocked shadows and sets the
/// white and black points, and never takes more of the photo to white than the photo
/// already has there. Users fine-tune from there.
///
/// It measures what the tone stage measures, `v = Y^(1/2.2)` of linear luminance,
/// past white too, and checks its choices against a copy of the tone stage's math
/// (`toneOutput`): it used to bin the luma of gamma-encoded channels, which picks
/// different values, and to brighten photos into clipping.
public enum AutoTone {
    /// Histogram bins over `v` from 0 to `range`.
    static let binCount = 512
    static let range = 2.0

    public static func values(for image: CIImage, context: CIContext = RenderContext.shared) -> [ParamKey: Double] {
        let bins = toneHistogram(image, context: context)
        let total = bins.reduce(0, +)
        guard total > 0 else { return [:] }
        let centers = bins.indices.map { (Double($0) + 0.5) / Double(bins.count) * range }

        func percentile(_ p: Double) -> Double {
            var sum = 0.0
            for (center, count) in zip(centers, bins) {
                sum += count
                if sum >= p * total { return center }
            }
            return range
        }
        func fraction(_ include: (Double) -> Bool) -> Double {
            zip(centers, bins).filter { include($0.0) }.map(\.1).reduce(0, +) / total
        }
        /// The share of the photo these values take to white.
        func clipped(_ values: [ParamKey: Double]) -> Double { fraction { toneOutput($0, values) >= 0.995 } }

        // Only part of the way, and capped: dark scenes like sunsets are often dark
        // on purpose. Brightening stops where it would clip more than the photo does.
        let medianLinear = max(pow(percentile(0.5), 2.2), 1e-4)
        var exposure = min(max(log2(0.18 / medianLinear) * 0.55, -1.5), 1.5)
        let alreadyClipped = clipped([:])
        while exposure > 0, clipped([.exposure: exposure]) > alreadyClipped + 0.0005 { exposure = max(exposure - 0.05, 0) }
        let gain = pow(2, exposure / 2.2)  // How exposure moves v.

        var values: [ParamKey: Double] = [:]
        if abs(exposure) >= 0.05 { values[.exposure] = (exposure * 100).rounded() / 100 }

        let bright = fraction { $0 * gain > 0.97 }
        if bright > 0.002 { values[.highlights] = -min(70, (bright * 900).rounded()) }

        let blocked = fraction { $0 * gain < 0.1 }
        if blocked > 0.08 { values[.shadows] = min(50, (blocked * 120).rounded()) }

        let white = min(percentile(0.995) * gain, 1)
        var whites = min(max(((0.96 - white) * 150).rounded(), -30), 40)
        // Raising the white point stops where it would clip more.
        let withoutWhites = clipped(values)
        while whites > 0, clipped(values.merging([.whites: whites]) { $1 }) > withoutWhites + 0.0005 { whites -= 1 }
        if abs(whites) >= 3 { values[.whites] = whites }

        let black = percentile(0.005) * gain
        let blacks = (-(black - 0.03) * 220).rounded()
        if abs(blacks) >= 3 { values[.blacks] = min(max(blacks, -40), 30) }

        let spread = (min(percentile(0.95), 1) - percentile(0.05)) * gain
        if spread < 0.55 { values[.contrast] = min(25, ((0.55 - spread) * 80).rounded()) }
        return values
    }

    /// What the tone stage makes of a pixel whose `Y^(1/2.2)` is `v`, with these Light
    /// values: `Kernels.toneSource`'s math, on the CPU.
    static func toneOutput(_ v: Double, _ values: [ParamKey: Double]) -> Double {
        func amount(_ key: ParamKey) -> Double { (values[key] ?? 0) / 100 }
        return toneMap(v * pow(2, (values[.exposure] ?? 0) / 2.2),
                       contrast: amount(.contrast), highlights: amount(.highlights), shadows: amount(.shadows),
                       whites: amount(.whites), blacks: amount(.blacks))
    }

    /// `toneMap` in `Kernels.toneSource`, step for step; amounts in -1...1.
    static func toneMap(_ v: Double, contrast: Double, highlights: Double, shadows: Double, whites: Double, blacks: Double) -> Double {
        func smoothstep(_ low: Double, _ high: Double, _ x: Double) -> Double {
            let t = min(max((x - low) / (high - low), 0), 1)
            return t * t * (3 - 2 * t)
        }
        func bump(_ low: Double, _ peak: Double, _ high: Double, _ x: Double) -> Double {
            smoothstep(low, peak, x) * (1 - smoothstep(peak, high, x))
        }
        func overWhite(_ v: Double) -> Double {
            v <= 0.9 ? 0 : v >= 1.1 ? v - 1 : (v - 0.9) * (v - 0.9) / 0.4
        }
        func clamped(_ v: Double) -> Double { min(max(v, 0), 1) }
        var v = v
        var x = clamped(v)
        v += contrast * 0.9 * (x - 0.46) * x * (1 - x) * 2
        x = clamped(v)
        if highlights < 0 {
            let a = -highlights
            v -= 0.22 * smoothstep(0.35, 0.75, v) * (a - (a - a * a) * smoothstep(0.75, 1, v)) + 0.6 * a * overWhite(v)
        } else {
            v += highlights * 0.87 * smoothstep(0.4, 0.8, x) * (1 - x)
        }
        x = clamped(v)
        let shadowBand = bump(0, 0.25, 0.65, x)
        if shadows < 0 {
            v *= exp(shadows * 0.22 * shadowBand / max(v, 1e-4))
        } else {
            v += shadows * 0.22 * shadowBand
        }
        x = clamped(v)
        v += whites * 0.15 * smoothstep(0.55, 1, x)
        x = clamped(v)
        v += blacks * 0.12 * (1 - smoothstep(0, 0.3, x))
        return max(v, 0)
    }

    /// Counts of `v = Y^(1/2.2)` from 0 to `range`, in `binCount` bins.
    static func toneHistogram(_ image: CIImage, context: CIContext) -> [Double] {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0, extent.width.isFinite else { return [] }
        let scale = min(1, 512 / max(extent.width, extent.height))
        let toneMeasure = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
                "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            ])
            .applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: 1000, y: 1000, z: 1000, w: 1),
            ])
            .applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1 / 2.2])
            .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 1 / range, y: 0, z: 0, w: 0)])
        guard let filter = CIFilter(name: "CIAreaHistogram") else { return [] }
        filter.setValue(toneMeasure, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: toneMeasure.extent), forKey: kCIInputExtentKey)
        filter.setValue(binCount, forKey: "inputCount")
        filter.setValue(1, forKey: kCIInputScaleKey)
        guard let output = filter.outputImage else { return [] }
        var bins = [Float](repeating: 0, count: binCount * 4)
        bins.withUnsafeMutableBytes { pointer in
            context.render(output, toBitmap: pointer.baseAddress!, rowBytes: binCount * 16,
                           bounds: CGRect(x: 0, y: 0, width: binCount, height: 1), format: .RGBAf, colorSpace: nil)
        }
        return (0..<binCount).map { Double(bins[$0 * 4]) }
    }
}
