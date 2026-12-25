import Foundation

/// Turning a photo a quarter turn, as the Rotate button in Crop does.
///
/// The turn is applied right after lens correction (`CropGeometry.quarterTurns`), so
/// four corners, keystone, stretch and the crop rect all live in the turned frame.
/// Turning an edit therefore moves each of them along with the photo, so the result
/// is the previous one turned, crop and all: nothing jumps or gets lost.
public enum QuarterTurn {
    /// The values that turn `recipe`'s edit a quarter turn counter-clockwise (or
    /// clockwise), for one history step. Nil values clear a parameter.
    public static func turning(_ recipe: Recipe, clockwise: Bool = false) -> [ParamKey: ParamValue?] {
        var changes: [ParamKey: ParamValue?] = [:]

        var geometry = CropGeometry()
        if case .crop(let current)? = recipe[.crop] { geometry = current }
        geometry.quarterTurns += clockwise ? -1 : 1
        geometry.rect = turn(geometry.rect, clockwise: clockwise)
        if let aspect = geometry.aspect { geometry.aspect = AspectRatio(aspect.height, aspect.width) }
        // Straightening turns about the middle and scales the same way either way up,
        // so its angle (and auto straighten's) stays as it is.
        changes[.crop] = .crop(geometry)

        if case .quad(let quad)? = recipe[.perspectiveCorners] {
            changes[.perspectiveCorners] = .quad(turn(quad, clockwise: clockwise))
        }

        // Keystone: what widened the top now widens a side, and the other way round.
        // Counter-clockwise, the top becomes the left edge and the right edge the top.
        let vertical = recipe.scalar(.perspectiveVertical), horizontal = recipe.scalar(.perspectiveHorizontal)
        if vertical != nil || horizontal != nil {
            let v = vertical ?? 0, h = horizontal ?? 0
            changes[.perspectiveVertical] = scalar(clockwise ? -h : h)
            changes[.perspectiveHorizontal] = scalar(clockwise ? v : -v)
        }

        // Stretch swaps axes.
        let stretchH = recipe.scalar(.perspectiveStretchHorizontal), stretchV = recipe.scalar(.perspectiveStretchVertical)
        if stretchH != nil || stretchV != nil {
            changes[.perspectiveStretchHorizontal] = scalar(stretchV ?? 0)
            changes[.perspectiveStretchVertical] = scalar(stretchH ?? 0)
        }
        return changes
    }

    private static func scalar(_ value: Double) -> ParamValue? { value == 0 ? nil : .scalar(value) }

    /// A normalized point (from the top left) after the frame turns.
    static func turn(_ point: NormalizedPoint, clockwise: Bool) -> NormalizedPoint {
        clockwise ? NormalizedPoint(x: 1 - point.y, y: point.x) : NormalizedPoint(x: point.y, y: 1 - point.x)
    }

    static func turn(_ rect: NormalizedRect, clockwise: Bool) -> NormalizedRect {
        clockwise
            ? NormalizedRect(x: 1 - rect.y - rect.height, y: rect.x, width: rect.height, height: rect.width)
            : NormalizedRect(x: rect.y, y: 1 - rect.x - rect.width, width: rect.height, height: rect.width)
    }

    /// The same four points after the frame turns, renamed for the corners they become.
    static func turn(_ quad: PerspectiveQuad, clockwise: Bool) -> PerspectiveQuad {
        func t(_ point: NormalizedPoint) -> NormalizedPoint { turn(point, clockwise: clockwise) }
        if clockwise {
            // The old bottom left becomes the top left.
            return PerspectiveQuad(topLeft: t(quad.bottomLeft), topRight: t(quad.topLeft), bottomRight: t(quad.topRight),
                                   bottomLeft: t(quad.bottomRight), crop: quad.crop)
        }
        // The old top right becomes the top left.
        return PerspectiveQuad(topLeft: t(quad.topRight), topRight: t(quad.bottomRight), bottomRight: t(quad.bottomLeft),
                               bottomLeft: t(quad.topLeft), crop: quad.crop)
    }
}
