import XCTest
@testable import EditorCore

final class ToneCurveEditTests: XCTestCase {
    private let curve = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.6), CurvePoint(x: 1, y: 1)]

    private func grab(_ x: Double, _ y: Double, in points: [CurvePoint]) -> Int? {
        ToneCurveEdit.grabbedPoint(at: CurvePoint(x: x, y: y), in: points, width: 320, height: 200, radius: 22)
    }

    /// Only a touch on a point grabs it; on the line, a drag adds one (`spotOnCurve`).
    func testGrabsOnlyNearAPoint() {
        XCTAssertEqual(grab(0.5, 0.6, in: curve), 1)
        XCTAssertEqual(grab(0.55, 0.6, in: curve), 1, "16 pt to the side")
        XCTAssertEqual(grab(0.5, 0.7, in: curve), 1, "20 pt above")
        XCTAssertNil(grab(0.58, 0.6, in: curve), "26 pt to the side")
        XCTAssertNil(grab(0.5, 0.72, in: curve), "24 pt above")
        XCTAssertNil(grab(0.25, 0.3, in: curve), "on the line, between points")
    }

    func testGrabsTheNearestOfTwoPoints() {
        let close = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.5), CurvePoint(x: 0.55, y: 0.5), CurvePoint(x: 1, y: 1)]
        XCTAssertEqual(grab(0.51, 0.5, in: close), 1)
        XCTAssertEqual(grab(0.54, 0.5, in: close), 2)
    }

    func testAddsInOrder() throws {
        let added = try XCTUnwrap(ToneCurveEdit.adding(CurvePoint(x: 0.7, y: 1.4), to: curve))
        XCTAssertEqual(added.index, 2)
        XCTAssertEqual(added.points.map(\.x), [0, 0.5, 0.7, 1])
        XCTAssertEqual(added.points[2].y, 1, "clamped to the graph")
    }

    func testDoesNotAddOnTopOfAnotherPoint() {
        XCTAssertNil(ToneCurveEdit.adding(CurvePoint(x: 0.51, y: 0.1), to: curve))
        XCTAssertNil(ToneCurveEdit.adding(CurvePoint(x: 0.005, y: 0.9), to: curve))
        XCTAssertNil(ToneCurveEdit.adding(CurvePoint(x: 1.2, y: 0.9), to: curve))
    }

    func testMovesBetweenNeighbors() {
        let moved = ToneCurveEdit.moving(1, to: CurvePoint(x: 1.5, y: 0.2), in: curve)
        XCTAssertFalse(moved.removed)
        XCTAssertEqual(moved.points[1].x, 0.98, accuracy: 1e-9)
        XCTAssertEqual(moved.points[1].y, 0.2)
    }

    func testEndsOnlyMoveVertically() {
        let moved = ToneCurveEdit.moving(0, to: CurvePoint(x: 0.4, y: 3), in: curve)
        XCTAssertFalse(moved.removed, "an end can't be dragged off")
        XCTAssertEqual(moved.points[0], CurvePoint(x: 0, y: 1))
        XCTAssertEqual(moved.points.count, 3)
    }

    func testDraggingOffTheGraphRemoves() {
        XCTAssertFalse(ToneCurveEdit.moving(1, to: CurvePoint(x: 0.5, y: 1.1), in: curve).removed)
        for y in [1.2, -0.2] {
            let moved = ToneCurveEdit.moving(1, to: CurvePoint(x: 0.5, y: y), in: curve)
            XCTAssertTrue(moved.removed)
            XCTAssertEqual(moved.points, ToneCurveEdit.identity)
        }
    }

    private func spot(_ x: Double, _ y: Double, in points: [CurvePoint]) -> CurvePoint? {
        ToneCurveEdit.spotOnCurve(near: CurvePoint(x: x, y: y), in: points, width: 320, height: 200, radius: 13)
    }

    /// A drag that starts on the line adds a point there (issue #8); one a little away scrolls.
    func testFindsTheLineUnderAFinger() throws {
        let line = ToneCurveEdit.identity
        let on = try XCTUnwrap(spot(0.3, 0.3, in: line))
        XCTAssertEqual(on.x, 0.3, accuracy: 0.005)
        XCTAssertEqual(on.y, 0.3, accuracy: 0.005)
        // 10 pt above the diagonal is 8.5 pt from it; the spot is on the line, not under the finger.
        let above = try XCTUnwrap(spot(0.3, 0.35, in: line))
        XCTAssertEqual(above.y, above.x, accuracy: 0.003)
        XCTAssertNil(spot(0.3, 0.4, in: line), "20 pt above: 17 pt from the line")
        XCTAssertNil(spot(0.7, 0.2, in: line), "far below the line")
    }

    /// On a steep part, what counts is the distance to the line, not straight up and down.
    func testFindsASteepLineFromTheSide() throws {
        let steep = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.3, y: 0.9), CurvePoint(x: 1, y: 1)]
        let samples = ToneCurveSampler.sample(steep, count: 512)
        let x = 0.15, y = Double(samples[Int((x * 511).rounded())])
        let beside = try XCTUnwrap(spot(x + 10.0 / 320, y, in: steep), "10 pt to the side of a steep line")
        XCTAssertLessThan(beside.x, x + 10.0 / 320)
        let added = try XCTUnwrap(ToneCurveEdit.adding(beside, to: steep))
        XCTAssertEqual(added.index, 1)
    }

    /// The ends are points of their own, so the line's spot never lands on one.
    func testTheLineStopsShortOfTheEnds() {
        let line = ToneCurveEdit.identity
        if let near = spot(0, 0, in: line) { XCTAssertGreaterThan(near.x, 0) }
        if let near = spot(1, 1, in: line) { XCTAssertLessThan(near.x, 1) }
    }

    /// Imported curves can have points closer than the editor allows; moving one keeps the order.
    func testCrowdedPointsKeepTheirOrder() {
        let crowded = [0, 0.5, 0.51, 0.52, 1].map { CurvePoint(x: $0, y: $0) }
        let moved = ToneCurveEdit.moving(2, to: CurvePoint(x: 0.9, y: 0.3), in: crowded)
        XCTAssertEqual(moved.points.map(\.x), crowded.map(\.x))
        XCTAssertEqual(moved.points[2].y, 0.3)
    }
}
