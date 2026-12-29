import CoreImage

/// The highlights a RAW holds past white.
///
/// `CIRAWFilter`'s plain decode rolls the brightest tones off into white and clips
/// what's beyond, so Highlights and Exposure had nothing to bring back: a sky the
/// sensor still held came out flat white. Decoded with extended dynamic range, the
/// same tones stay above white instead, but without that roll-off, which made the
/// whole top of the photo brighter.
///
/// So RAWs are decoded with extended range, and this applies the plain decode's
/// roll-off to them. Measured on Sony and Fujifilm RAWs, with RAW 8 and RAW 9, it's
/// one curve, per channel in linear Display P3, whatever the camera's baseline
/// exposure: identity up to 0.3, then a shoulder that reaches white at about 1.3.
/// Every pixel the plain decode doesn't clip comes out as it did (on average within
/// 0.001, 99% within 0.008; bright saturated colors next to clipped ones differ most,
/// where the decoder also desaturates). What it clipped continues past white at the
/// shoulder's last slope, so it shows white until something brings it down.
///
/// Apple's RAWs keep the plain decode (`docs/spikes/proraw-headroom.md`). With RAW 8
/// and 9, ProRAW's plain decode includes a local tone map that no per-pixel curve of
/// the extended one reproduces, and iPhone DNGs' roll-offs differ from photo to photo.
public enum HighlightHeadroom {
    /// The roll-off at 0.30, 0.35, ... 1.20, from the decoders' own output
    /// (`HighlightHeadroomTests` checks it against them).
    static let start = 0.30, step = 0.05
    static let values: [Double] = [
        0.3000, 0.3497, 0.3996, 0.4494, 0.4989, 0.5485, 0.5974, 0.6457, 0.6931, 0.7395,
        0.7850, 0.8287, 0.8663, 0.8981, 0.9248, 0.9467, 0.9646, 0.9789, 0.9908,
    ]

    /// Monotone cubic tangents (Fritsch–Carlson), so the curve bends smoothly.
    static let tangents: [Double] = {
        let slopes = zip(values.dropFirst(), values).map { ($0 - $1) / step }
        var t = [slopes[0]] + zip(slopes.dropFirst(), slopes).map { ($0 + $1) / 2 } + [slopes[slopes.count - 1]]
        // Below the table it's identity: join it with slope 1.
        t[0] = 1
        for i in slopes.indices {
            let a = t[i] / slopes[i], b = t[i + 1] / slopes[i]
            if a * a + b * b > 9 {
                let k = 3 / (a * a + b * b).squareRoot()
                t[i] = k * a * slopes[i]
                t[i + 1] = k * b * slopes[i]
            }
        }
        return t
    }()

    /// Past the table, the shoulder's last slope.
    static var endSlope: Double { tangents[tangents.count - 1] }

    /// The roll-off of one channel (linear Display P3).
    static func shoulder(_ x: Double) -> Double {
        if x <= start { return x }
        let end = start + step * Double(values.count - 1)
        if x >= end { return values[values.count - 1] + endSlope * (x - end) }
        let p = (x - start) / step
        let i = min(Int(p), values.count - 2)
        let t = p - Double(i)
        let h00 = 2 * t * t * t - 3 * t * t + 1, h10 = t * t * t - 2 * t * t + t
        let h01 = -2 * t * t * t + 3 * t * t, h11 = t * t * t - t * t
        return h00 * values[i] + h10 * step * tangents[i] + h01 * values[i + 1] + h11 * step * tangents[i + 1]
    }

    /// The tables as Metal constants, for `Kernels.headroomSource`.
    static var kernelTables: String {
        func list(_ v: [Double]) -> String { v.map { String(format: "%.6f", $0) }.joined(separator: ", ") }
        return """
        constant float kShoulderValue[\(values.count)] = { \(list(values)) };
        constant float kShoulderTangent[\(values.count)] = { \(list(tangents)) };
        constant float kShoulderStart = \(start), kShoulderStep = \(step), kShoulderEndSlope = \(String(format: "%.6f", endSlope));
        """
    }

    /// An extended-range RAW decode with the plain decode's roll-off.
    static func apply(_ image: CIImage) -> CIImage {
        Kernels.compiled.headroom.apply(extent: image.extent, arguments: [image]) ?? image
    }
}
