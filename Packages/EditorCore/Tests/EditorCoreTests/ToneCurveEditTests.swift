import XCTest
@testable import EditorCore

final class ToneCurveEditTests: XCTestCase {
    private let curve = [CurvePoint(x: 0, y: 0), CurvePoint(x: 0.5, y: 0.6), CurvePoint(x: 1, y: 1)]

    private func grab(_ x: Double, _ y: Double, in points: [CurvePoint]) -> Int? {
        ToneCurveEdit.grabbedPoint(at: CurvePoint(x: x, y: y), in: points, width: 320, height: 200, radius: 22)
    }

    /// Only a touch on a point grabs it; anywhere else, on the line too, the panel scrolls.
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

    /// Imported curves can have points closer than the editor allows; moving one keeps the order.
    func testCrowdedPointsKeepTheirOrder() {
        let crowded = [0, 0.5, 0.51, 0.52, 1].map { CurvePoint(x: $0, y: $0) }
        let moved = ToneCurveEdit.moving(2, to: CurvePoint(x: 0.9, y: 0.3), in: crowded)
        XCTAssertEqual(moved.points.map(\.x), crowded.map(\.x))
        XCTAssertEqual(moved.points[2].y, 0.3)
    }
}
