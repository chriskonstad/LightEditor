import CoreGraphics
import CoreImage
import simd

/// Where each point of the original photo lands in the frame on screen, and back.
///
/// Masks and retouch spots are stored on the original (`NormalizedPoint`), while the
/// photo shows turned, straightened, corrected for perspective and cropped. This is
/// `GradeGraph.geometry` as a function of points instead of pixels, so handles and
/// brushes can work on the photo as it's shown. Both sides are normalized from the
/// top left; points outside 0...1 are cut off by the crop or outside the original.
public struct FrameMap: Sendable, Equatable {
    /// The original's size in pixels, at whatever scale it was measured.
    public let originalSize: CGSize
    /// The shown frame's size at the same scale, without a border.
    public let shownSize: CGSize
    /// Whether the shown frame is exactly the original's.
    public let isIdentity: Bool

    private let distortion: Double
    /// Lens-corrected pixels to shown pixels, y up. Everything after the lens warp is
    /// a projection, so it folds into one matrix.
    private let projection: Homography
    private let inverse: Homography

    /// The map for a photo shown uncropped and uncorrected.
    public static func identity(size: CGSize) -> FrameMap { FrameMap(Recipe(), size: size) }

    public init(_ recipe: Recipe, size: CGSize) {
        let size = size.width >= 1 && size.height >= 1 && size.width.isFinite && size.height.isFinite ? size : CGSize(width: 1, height: 1)
        var extent = CGRect(origin: .zero, size: size)
        var total = Homography.identity
        var changed = false

        distortion = recipe.scalar(.lensDistortion) ?? 0
        if case .crop(let geometry)? = recipe[.crop], geometry.quarterTurns != 0 {
            let turn = GradeGraph.quarterTurnTransform(geometry.quarterTurns, extent: extent)
            total = total.followed(by: turn)
            extent = extent.applying(turn)
            changed = true
        }
        if case .quad(let quad)? = recipe[.perspectiveCorners], let layout = GradeGraph.cornersLayout(extent: extent, quad) {
            let from = quad.corners.map { CGPoint(x: extent.minX + $0.x * extent.width, y: extent.minY + (1 - $0.y) * extent.height) }
            total = total.followed(by: Homography(from: from, to: layout.quadRect.cornersClockwise))
                .followed(by: CGAffineTransform(translationX: -layout.output.minX, y: -layout.output.minY))
            extent = CGRect(origin: .zero, size: layout.size)
            changed = true
        }
        let vertical = (recipe.scalar(.perspectiveVertical) ?? 0) / 100, horizontal = (recipe.scalar(.perspectiveHorizontal) ?? 0) / 100
        if let corners = GradeGraph.keystoneCorners(extent: extent, vertical: vertical, horizontal: horizontal) {
            total = total.followed(by: Homography(from: extent.cornersClockwise, to: corners))
            changed = true
        }
        if let stretch = GradeGraph.stretchLayout(
            extent: extent,
            horizontal: (recipe.scalar(.perspectiveStretchHorizontal) ?? 0) / 100,
            vertical: (recipe.scalar(.perspectiveStretchVertical) ?? 0) / 100
        ) {
            total = total.followed(by: stretch.transform)
            extent = CGRect(origin: .zero, size: stretch.size)
            changed = true
        }
        if case .crop(let geometry)? = recipe[.crop], !geometry.isIdentity {
            if abs(geometry.angle) > 1e-6 {
                total = total.followed(by: GradeGraph.straightenTransform(angle: geometry.angle, extent: extent))
            }
            let rect = GradeGraph.cropRect(geometry, extent: extent)
            if rect.width >= 1, rect.height >= 1 {
                total = total.followed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
                extent = CGRect(origin: .zero, size: rect.size)
            }
            changed = true
        }
        originalSize = size
        shownSize = extent.size
        projection = total
        inverse = total.inverted
        isIdentity = !changed && distortion == 0
    }

    /// Where a point of the original shows, or nil when perspective puts it behind the viewer.
    public func shown(_ point: NormalizedPoint) -> NormalizedPoint? {
        if isIdentity { return point }
        let pixel = CGPoint(x: point.x * originalSize.width, y: (1 - point.y) * originalSize.height)
        guard let out = projection.apply(lens(pixel, correcting: true)) else { return nil }
        return NormalizedPoint(x: out.x / shownSize.width, y: 1 - out.y / shownSize.height)
    }

    /// The point of the original that shows at `point`, or nil past the horizon of a perspective.
    public func original(_ point: NormalizedPoint) -> NormalizedPoint? {
        if isIdentity { return point }
        let pixel = CGPoint(x: point.x * shownSize.width, y: (1 - point.y) * shownSize.height)
        guard let corrected = inverse.apply(pixel) else { return nil }
        let out = lens(corrected, correcting: false)
        return NormalizedPoint(x: out.x / originalSize.width, y: 1 - out.y / originalSize.height)
    }

    /// How many shown pixels one pixel of the original covers around a point of the
    /// original: 1 for a plain crop, more or less where straightening or perspective
    /// enlarges or shrinks the photo.
    public func scale(at point: NormalizedPoint) -> Double {
        if isIdentity { return 1 }
        let step = 1e-3
        guard let a = shown(NormalizedPoint(x: point.x - step, y: point.y)), let b = shown(NormalizedPoint(x: point.x + step, y: point.y)),
              let c = shown(NormalizedPoint(x: point.x, y: point.y - step)), let d = shown(NormalizedPoint(x: point.x, y: point.y + step))
        else { return 1 }
        let x = CGPoint(x: (b.x - a.x) * shownSize.width, y: (b.y - a.y) * shownSize.height)
        let y = CGPoint(x: (d.x - c.x) * shownSize.width, y: (d.y - c.y) * shownSize.height)
        let area = abs(x.x * y.y - x.y * y.x) / (4 * step * step * originalSize.width * originalSize.height)
        return area.isFinite && area > 0 ? area.squareRoot() : 1
    }

    // MARK: New masks

    /// A gradient given in the shown frame, as the same gradient on the original: new
    /// masks start in the middle of what's on screen, upright, wherever the crop is.
    public func placing(_ shape: MaskShape) -> MaskShape {
        if isIdentity { return shape }
        switch shape {
        case .linear(let start, let end):
            guard let start = original(start), let end = original(end) else { return shape }
            return .linear(start: start, end: end)
        case .radial(let center, let radiusX, let radiusY, let angle, let feather):
            // The ends of the ellipse's own axes on screen (positive angles turn counterclockwise).
            let radians = -angle * .pi / 180
            let rx = radiusX * shownSize.width, ry = radiusY * shownSize.height
            func offset(_ dx: Double, _ dy: Double) -> NormalizedPoint {
                NormalizedPoint(x: center.x + dx / shownSize.width, y: center.y + dy / shownSize.height)
            }
            guard let middle = original(center), let x = original(offset(rx * cos(radians), rx * sin(radians))),
                  let y = original(offset(-ry * sin(radians), ry * cos(radians))) else { return shape }
            let ax = CGPoint(x: (x.x - middle.x) * originalSize.width, y: (x.y - middle.y) * originalSize.height)
            let ay = CGPoint(x: (y.x - middle.x) * originalSize.width, y: (y.y - middle.y) * originalSize.height)
            var turned = -atan2(ax.y, ax.x) * 180 / .pi
            // An ellipse looks the same half a turn around; keep to the Angle slider's range.
            if turned > 90 { turned -= 180 } else if turned < -90 { turned += 180 }
            if abs(turned) < 0.05 { turned = 0 }
            return .radial(center: middle, radiusX: hypot(ax.x, ax.y) / originalSize.width, radiusY: hypot(ay.x, ay.y) / originalSize.height,
                           angle: turned, feather: feather)
        default:
            return shape
        }
    }

    // MARK: Lens

    /// Moves a pixel between the original and its lens-corrected position. The warp
    /// (`LensCorrection.warp`) knows where each corrected pixel comes from; the other
    /// way is solved. Past the corners it goes on in a straight line, so points outside
    /// the photo map both ways too. Fringing moves colors by a few pixels at most and
    /// doesn't count.
    private func lens(_ point: CGPoint, correcting: Bool) -> CGPoint {
        guard distortion != 0 else { return point }
        let mapping = LensCorrection.Mapping(distortion: distortion, red: 0, blue: 0)
        let center = CGPoint(x: originalSize.width / 2, y: originalSize.height / 2)
        let half = hypot(center.x, center.y)
        let dx = point.x - center.x, dy = point.y - center.y
        let radius = hypot(dx, dy) / half
        guard radius > 1e-9 else { return point }
        let edge = mapping.source(1), slope = mapping.scale * (1 + 3 * mapping.k)
        let moved: Double
        if correcting {
            if radius >= edge {
                moved = 1 + (radius - edge) / slope
            } else {
                var r = radius
                for _ in 0..<12 {
                    r -= (mapping.source(r) - radius) / (mapping.scale * (1 + 3 * mapping.k * r * r))
                }
                moved = r
            }
        } else {
            moved = radius <= 1 ? mapping.source(radius) : edge + (radius - 1) * slope
        }
        let ratio = moved / radius
        return CGPoint(x: center.x + dx * ratio, y: center.y + dy * ratio)
    }
}

/// The photo as it sits in a view, for tools that draw and drag on it: points of the
/// original to view points, and back.
public struct PhotoProjection: Sendable, Equatable {
    public var map: FrameMap
    /// The shown photo's rect in the view.
    public var frame: CGRect

    public init(map: FrameMap, frame: CGRect) {
        self.map = map
        self.frame = frame
    }

    /// Where a point of the original is in the view.
    public func viewPoint(_ point: NormalizedPoint) -> CGPoint? {
        map.shown(point).map { CGPoint(x: frame.minX + $0.x * frame.width, y: frame.minY + $0.y * frame.height) }
    }

    /// The point of the original at a view point, on or off the photo.
    public func original(_ point: CGPoint) -> NormalizedPoint? {
        guard frame.width > 0, frame.height > 0 else { return nil }
        return map.original(NormalizedPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height))
    }

    /// The closest point of the original that's shown: for painting and tapping, which
    /// stay on the visible photo.
    public func touched(_ point: CGPoint) -> NormalizedPoint {
        let inside = CGPoint(x: min(max(point.x, frame.minX), frame.maxX), y: min(max(point.y, frame.minY), frame.maxY))
        let found = original(inside) ?? NormalizedPoint(x: 0.5, y: 0.5)
        return NormalizedPoint(x: min(max(found.x, 0), 1), y: min(max(found.y, 0), 1))
    }

    /// A point of the original after a drag of `translation` view points.
    public func moved(_ point: NormalizedPoint, by translation: CGSize) -> NormalizedPoint? {
        guard let start = viewPoint(point) else { return nil }
        return original(CGPoint(x: start.x + translation.width, y: start.y + translation.height))
    }

    /// How long the original's long edge is in view points, around a point of it. Brush
    /// sizes are fractions of that edge.
    public func originalLongEdge(at point: NormalizedPoint) -> CGFloat {
        guard map.shownSize.width > 0 else { return 0 }
        return max(map.originalSize.width, map.originalSize.height) * map.scale(at: point) * frame.width / map.shownSize.width
    }

    /// Points of the original as lines in the view, broken where perspective loses them.
    public func path(_ points: some Sequence<NormalizedPoint>, closed: Bool = false) -> CGPath {
        let path = CGMutablePath()
        var drawing = false, broken = false
        for point in points {
            guard let place = viewPoint(point) else { drawing = false; broken = true; continue }
            if drawing { path.addLine(to: place) } else { path.move(to: place) }
            drawing = true
        }
        if closed, !broken, !path.isEmpty { path.closeSubpath() }
        return path
    }

    /// The line across a linear gradient at a point of it: everything there is masked
    /// equally. Straight on the original, so it tilts with straighten and perspective.
    public func gradientLine(through point: NormalizedPoint, start: NormalizedPoint, end: NormalizedPoint) -> CGPath {
        let size = map.originalSize
        let dx = (end.x - start.x) * size.width, dy = (end.y - start.y) * size.height
        let length = hypot(dx, dy)
        guard length > 0 else { return CGMutablePath() }
        let reach = 2 * hypot(size.width, size.height)
        return path((-64...64).map { step in
            let along = Double(step) / 64 * reach
            return NormalizedPoint(x: point.x - dy / length * along / size.width, y: point.y + dx / length * along / size.height)
        })
    }

    /// A point on a radial gradient's ellipse: `x` and `y` are along its own axes, 1 at its edge.
    public static func ellipsePoint(x: Double, y: Double, center: NormalizedPoint, radiusX: Double, radiusY: Double, angle: Double, size: CGSize) -> NormalizedPoint {
        let radians = -angle * .pi / 180  // Positive angles turn counterclockwise on screen.
        let dx = x * radiusX * size.width, dy = y * radiusY * size.height
        return NormalizedPoint(x: center.x + (dx * cos(radians) - dy * sin(radians)) / size.width,
                               y: center.y + (dx * sin(radians) + dy * cos(radians)) / size.height)
    }

    /// The outline of an ellipse on the original, `scale` times its size.
    public func ellipse(center: NormalizedPoint, radiusX: Double, radiusY: Double, angle: Double = 0, scale: Double = 1) -> CGPath {
        path((0..<96).map { step in
            let turn = Double(step) / 96 * 2 * .pi
            return Self.ellipsePoint(x: cos(turn) * scale, y: sin(turn) * scale, center: center, radiusX: radiusX, radiusY: radiusY,
                                     angle: angle, size: map.originalSize)
        }, closed: true)
    }

    /// How far a dragged edge handle now is from the center along one of the ellipse's
    /// own axes, as a fraction of the original's width (`horizontal`) or height.
    public func radius(ofHandleAt point: NormalizedPoint, center: NormalizedPoint, angle: Double, horizontal: Bool) -> Double {
        let radians = -angle * .pi / 180, size = map.originalSize
        let dx = (point.x - center.x) * size.width, dy = (point.y - center.y) * size.height
        return horizontal ? (dx * cos(radians) + dy * sin(radians)) / size.width : (dx * sin(radians) - dy * cos(radians)) / size.height
    }
}

/// A projective transform of the plane.
struct Homography: Sendable, Equatable {
    var matrix: simd_double3x3

    static let identity = Homography(matrix: matrix_identity_double3x3)

    init(matrix: simd_double3x3) { self.matrix = matrix }

    init(_ t: CGAffineTransform) {
        matrix = simd_double3x3(columns: (SIMD3(t.a, t.b, 0), SIMD3(t.c, t.d, 0), SIMD3(t.tx, t.ty, 1)))
    }

    /// The transform taking four corners to four others, both in the same order around.
    init(from: [CGPoint], to: [CGPoint]) {
        var m = Self.square(to: to) * Self.square(to: from).inverse
        // Points in front have a positive third coordinate: pin its sign (and size) at the middle.
        let middle = from.reduce(SIMD3<Double>(0, 0, 1)) { SIMD3($0.x + $1.x / 4, $0.y + $1.y / 4, 1) }
        let w = (m * middle).z
        if w != 0, w.isFinite { m = (1 / w) * m }
        matrix = m
    }

    /// The unit square's corners (0,0) (1,0) (1,1) (0,1) to `p`.
    private static func square(to p: [CGPoint]) -> simd_double3x3 {
        let d1 = CGPoint(x: p[1].x - p[2].x, y: p[1].y - p[2].y), d2 = CGPoint(x: p[3].x - p[2].x, y: p[3].y - p[2].y)
        let s = CGPoint(x: p[0].x - p[1].x + p[2].x - p[3].x, y: p[0].y - p[1].y + p[2].y - p[3].y)
        let det = d1.x * d2.y - d2.x * d1.y
        let g = (s.x * d2.y - d2.x * s.y) / det, h = (d1.x * s.y - s.x * d1.y) / det
        return simd_double3x3(columns: (
            SIMD3(p[1].x - p[0].x + g * p[1].x, p[1].y - p[0].y + g * p[1].y, g),
            SIMD3(p[3].x - p[0].x + h * p[3].x, p[3].y - p[0].y + h * p[3].y, h),
            SIMD3(p[0].x, p[0].y, 1)
        ))
    }

    var inverted: Homography { Homography(matrix: matrix.inverse) }

    func followed(by next: Homography) -> Homography { Homography(matrix: next.matrix * matrix) }
    func followed(by next: CGAffineTransform) -> Homography { followed(by: Homography(next)) }

    /// Nil for points behind the viewer, or so near the horizon they'd land nowhere useful.
    func apply(_ p: CGPoint) -> CGPoint? {
        let out = matrix * SIMD3(p.x, p.y, 1)
        guard out.z > 1e-4, out.x.isFinite, out.y.isFinite else { return nil }
        return CGPoint(x: out.x / out.z, y: out.y / out.z)
    }
}

extension CGRect {
    /// Top left, top right, bottom right, bottom left, with y up.
    var cornersClockwise: [CGPoint] {
        [CGPoint(x: minX, y: maxY), CGPoint(x: maxX, y: maxY), CGPoint(x: maxX, y: minY), CGPoint(x: minX, y: minY)]
    }
}
