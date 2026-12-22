import Foundation

/// The rules for editing a tone curve's points by hand, apart from any view: which
/// point a touch grabs, where a new one may go, and how far one can move.
public enum ToneCurveEdit {
    /// The straight line: no change.
    public static let identity = [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)]
    /// The closest two points can be horizontally.
    public static let minimumGap = 0.02
    /// How far past the top or bottom a point is dragged to remove it.
    public static let removeMargin = 0.12

    /// The point nearest to `location` within `radius`, in the units of `width` and
    /// `height`: a finger covers the same area whatever the graph's shape.
    public static func grabbedPoint(
        at location: CurvePoint, in points: [CurvePoint], width: Double, height: Double, radius: Double
    ) -> Int? {
        func distance(_ index: Int) -> Double {
            hypot((points[index].x - location.x) * width, (points[index].y - location.y) * height)
        }
        return points.indices.filter { distance($0) <= radius }.min { distance($0) < distance($1) }
    }

    /// The point an input tone already has, or nil when a new one fits there. Near an
    /// end, that's the end.
    public static func point(forInput x: Double, in points: [CurvePoint]) -> Int? {
        points.indices.filter { abs(points[$0].x - x) < minimumGap }.min { abs(points[$0].x - x) < abs(points[$1].x - x) }
    }

    /// Adds a point at `location`, between the ends. Nil when a neighbor is too close.
    public static func adding(_ location: CurvePoint, to points: [CurvePoint]) -> (points: [CurvePoint], index: Int)? {
        guard let first = points.first, let last = points.last, location.x > first.x, location.x < last.x,
              points.allSatisfy({ abs($0.x - location.x) >= minimumGap }) else { return nil }
        let index = points.firstIndex { $0.x > location.x } ?? points.count - 1
        var result = points
        result.insert(CurvePoint(x: location.x, y: min(max(location.y, 0), 1)), at: index)
        return (result, index)
    }

    /// Moves a point. The ends only move up and down; the others stay between their
    /// neighbors, and `removed` is true once one is dragged well past the top or bottom.
    public static func moving(
        _ index: Int, to location: CurvePoint, in points: [CurvePoint]
    ) -> (points: [CurvePoint], removed: Bool) {
        guard points.indices.contains(index) else { return (points, false) }
        var result = points
        let y = min(max(location.y, 0), 1)
        guard isRemovable(index, in: points) else {
            result[index].y = y
            return (result, false)
        }
        if location.y < -removeMargin || location.y > 1 + removeMargin {
            result.remove(at: index)
            return (result, true)
        }
        let lower = points[index - 1].x + minimumGap, upper = points[index + 1].x - minimumGap
        // An imported curve's points can be closer than the gap; those only move up and down.
        let x = lower <= upper ? min(max(location.x, lower), upper) : points[index].x
        result[index] = CurvePoint(x: x, y: y)
        return (result, false)
    }

    /// The ends stay; every other point can go.
    public static func isRemovable(_ index: Int, in points: [CurvePoint]) -> Bool {
        index > 0 && index < points.count - 1
    }
}
