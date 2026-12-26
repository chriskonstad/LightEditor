import CoreGraphics
import Foundation

/// Where a mask part sits after it's been moved, resized, stretched or turned on the
/// photo. Brush strokes, AI selections and objects keep their own coordinates (strokes
/// as painted, AI masks as each device computes them); this places the result.
///
/// The part's `pivot` lands on `center`, scaled by `scaleX` and `scaleY` along the
/// part's own axes and turned by `angle` about it. Points are normalized on the
/// original image like every mask coordinate, but the math runs in pixel proportions,
/// so turning never shears a photo that isn't square.
public struct MaskTransform: Codable, Sendable, Hashable {
    /// The point of the part that's placed at `center`, and that it scales and turns about.
    public var pivot: NormalizedPoint
    /// Where `pivot` ends up.
    public var center: NormalizedPoint
    public var scaleX: Double
    public var scaleY: Double
    /// Degrees; positive turns counterclockwise, like the radial gradient's angle.
    public var angle: Double

    /// Scales stay in this range, so a part never flips or vanishes.
    public static let scaleRange = 0.05...20.0

    public init(pivot: NormalizedPoint, center: NormalizedPoint? = nil, scaleX: Double = 1, scaleY: Double = 1, angle: Double = 0) {
        self.pivot = pivot
        self.center = center ?? pivot
        self.scaleX = scaleX
        self.scaleY = scaleY
        self.angle = angle
    }

    /// No change: the part stays where it was made.
    public var isIdentity: Bool {
        abs(center.x - pivot.x) < 1e-6 && abs(center.y - pivot.y) < 1e-6
            && abs(scaleX - 1) < 1e-6 && abs(scaleY - 1) < 1e-6 && abs(angle) < 1e-6
    }

    /// How much the part grows on average, for brush sizes painted into it.
    public var averageScale: Double { sqrt(abs(scaleX * scaleY)) }

    /// Where a point of the part lands on the photo. `aspect` is the original's width over height.
    public func apply(_ point: NormalizedPoint, aspect: Double) -> NormalizedPoint {
        let (cosine, sine) = rotation
        let u = (point.x - pivot.x) * aspect * scaleX, v = (point.y - pivot.y) * scaleY
        return NormalizedPoint(x: center.x + (u * cosine - v * sine) / aspect, y: center.y + u * sine + v * cosine)
    }

    /// The point of the part that lands on a point of the photo: where paint and taps go.
    public func inverse(_ point: NormalizedPoint, aspect: Double) -> NormalizedPoint {
        let (cosine, sine) = rotation
        let x = (point.x - center.x) * aspect, y = point.y - center.y
        let u = x * cosine + y * sine, v = -x * sine + y * cosine
        return NormalizedPoint(x: pivot.x + u / scaleX / aspect, y: pivot.y + v / scaleY)
    }

    /// The same placement about another pivot, so turning and resizing go about it.
    public func repivoted(to point: NormalizedPoint, aspect: Double) -> MaskTransform {
        var copy = self
        copy.center = apply(point, aspect: aspect)
        copy.pivot = point
        return copy
    }

    /// The placement in Core Image coordinates (origin at the bottom left) for an image
    /// of the original covering `extent`.
    public func affine(in extent: CGRect) -> CGAffineTransform {
        let (cosine, sine) = rotation
        // Scale along the part's axes, then turn, in top-down pixels: the same as `apply`.
        let linear = CGAffineTransform(a: scaleX * cosine, b: scaleX * sine, c: -scaleY * sine, d: scaleY * cosine, tx: 0, ty: 0)
        let pivotPixel = CGPoint(x: extent.minX + pivot.x * extent.width, y: extent.maxY - pivot.y * extent.height)
        let centerPixel = CGPoint(x: extent.minX + center.x * extent.width, y: extent.maxY - center.y * extent.height)
        // Core Image's y points up, so the top-down part goes between two flips.
        let flip = CGAffineTransform(scaleX: 1, y: -1)
        return CGAffineTransform(translationX: -pivotPixel.x, y: -pivotPixel.y)
            .concatenating(flip)
            .concatenating(linear)
            .concatenating(flip)
            .concatenating(CGAffineTransform(translationX: centerPixel.x, y: centerPixel.y))
    }

    /// Cosine and sine for top-down coordinates, where a counterclockwise turn on
    /// screen is a negative angle.
    private var rotation: (Double, Double) {
        let radians = -angle * .pi / 180
        return (cos(radians), sin(radians))
    }
}

extension MaskShape {
    /// Whether the part can be moved, resized and turned on the photo. Gradients have
    /// handles of their own, and ranges select by value, not by place.
    public var isMovable: Bool {
        switch self {
        case .brush, .ai, .object: true
        default: false
        }
    }
}
