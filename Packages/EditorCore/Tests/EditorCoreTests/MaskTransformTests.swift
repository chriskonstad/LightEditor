import CoreImage
import Foundation
import Testing
@testable import EditorCore

/// Moving, resizing and turning brush, AI and object mask parts (issue #9).
@Suite struct MaskTransformTests {
    /// `maskValue` renders a 200 × 100 frame.
    static let aspect = 2.0

    private func close(_ a: NormalizedPoint, _ b: NormalizedPoint, _ tolerance: Double = 1e-9) -> Bool {
        abs(a.x - b.x) < tolerance && abs(a.y - b.y) < tolerance
    }

    @Test func inverseUndoesApply() {
        let transform = MaskTransform(pivot: NormalizedPoint(x: 0.3, y: 0.6), center: NormalizedPoint(x: 0.55, y: 0.4),
                                      scaleX: 1.7, scaleY: 0.6, angle: 33)
        for point in [NormalizedPoint(x: 0, y: 0), NormalizedPoint(x: 0.9, y: 0.2), NormalizedPoint(x: 0.4, y: 1.3)] {
            #expect(close(transform.inverse(transform.apply(point, aspect: Self.aspect), aspect: Self.aspect), point))
        }
    }

    @Test func positiveAnglesTurnCounterclockwiseOnScreen() {
        let quarter = MaskTransform(pivot: NormalizedPoint(x: 0.5, y: 0.5), angle: 90)
        // 50 px right of the middle of a 200 × 100 frame goes 50 px up, to the top edge:
        // a turn in pixels, not in the stretched normalized square.
        #expect(close(quarter.apply(NormalizedPoint(x: 0.75, y: 0.5), aspect: Self.aspect), NormalizedPoint(x: 0.5, y: 0)))
    }

    @Test func stretchingFollowsThePartsOwnAxes() {
        let turnedAndStretched = MaskTransform(pivot: NormalizedPoint(x: 0.5, y: 0.5), scaleX: 2, angle: 90)
        // The part's x axis now points up, so stretching x doubles distances upward.
        #expect(close(turnedAndStretched.apply(NormalizedPoint(x: 0.55, y: 0.5), aspect: Self.aspect), NormalizedPoint(x: 0.5, y: 0.3)))
        // The y axis points right, unscaled: 10 px down becomes 10 px right.
        #expect(close(turnedAndStretched.apply(NormalizedPoint(x: 0.5, y: 0.6), aspect: Self.aspect), NormalizedPoint(x: 0.55, y: 0.5)))
    }

    @Test func repivotingKeepsThePlacement() {
        let transform = MaskTransform(pivot: NormalizedPoint(x: 0.2, y: 0.2), center: NormalizedPoint(x: 0.6, y: 0.3),
                                      scaleX: 1.4, scaleY: 0.8, angle: -20)
        let moved = transform.repivoted(to: NormalizedPoint(x: 0.7, y: 0.9), aspect: Self.aspect)
        #expect(close(moved.pivot, NormalizedPoint(x: 0.7, y: 0.9)))
        for point in [NormalizedPoint(x: 0.1, y: 0.8), NormalizedPoint(x: 0.5, y: 0.5)] {
            #expect(close(moved.apply(point, aspect: Self.aspect), transform.apply(point, aspect: Self.aspect)))
        }
    }

    @Test func aMovedBrushRendersWhereItWasMovedTo() {
        let stroke = BrushStroke(points: [NormalizedPoint(x: 0.25, y: 0.1), NormalizedPoint(x: 0.25, y: 0.9)], radius: 0.03, feather: 0)
        let moved = MaskTransform(pivot: NormalizedPoint(x: 0.25, y: 0.5), center: NormalizedPoint(x: 0.75, y: 0.5))
        let brush = layer([MaskComponent(shape: .brush(strokes: [stroke]), transform: moved)])
        #expect(maskValue(brush, x: 150, yFromTop: 50) > 0.9)
        #expect(maskValue(brush, x: 50, yFromTop: 50) < 0.05)
    }

    @Test func theRenderTurnsTheWayApplyDoes() {
        let dot = BrushStroke(points: [NormalizedPoint(x: 0.6, y: 0.5)], radius: 0.03, feather: 0)
        let quarter = MaskTransform(pivot: NormalizedPoint(x: 0.5, y: 0.5), angle: 90)
        let turned = layer([MaskComponent(shape: .brush(strokes: [dot]), transform: quarter)])
        let landed = quarter.apply(NormalizedPoint(x: 0.6, y: 0.5), aspect: Self.aspect)
        #expect(close(landed, NormalizedPoint(x: 0.5, y: 0.3)))
        #expect(maskValue(turned, x: landed.x * 200, yFromTop: landed.y * 100) > 0.9)
        #expect(maskValue(turned, x: 120, yFromTop: 50) < 0.05)
    }

    @Test func aScaledBrushGrowsAboutItsPivot() {
        let dot = BrushStroke(points: [NormalizedPoint(x: 0.5, y: 0.5)], radius: 0.02, feather: 0)
        let doubled = MaskTransform(pivot: NormalizedPoint(x: 0.5, y: 0.5), scaleX: 3, scaleY: 3)
        let plain = layer([MaskComponent(shape: .brush(strokes: [dot]))])
        let grown = layer([MaskComponent(shape: .brush(strokes: [dot]), transform: doubled)])
        // The dot is 4 px across; scaled three times, 8 px from its middle is inside it.
        #expect(maskValue(plain, x: 108, yFromTop: 50) < 0.05)
        #expect(maskValue(grown, x: 108, yFromTop: 50) > 0.9)
    }

    @Test func aMovedAIMaskContinuesItsEdge() {
        // The left half is selected; moved 50 px left, the selection ends at x = 50.
        let left = MaskTransform(pivot: NormalizedPoint(x: 0.5, y: 0.5), center: NormalizedPoint(x: 0.25, y: 0.5))
        let subject = layer([MaskComponent(shape: .ai(kind: .subject), transform: left)])
        #expect(maskValue(subject, x: 25, yFromTop: 50, ai: FixedAIMasks()) > 0.95)
        #expect(maskValue(subject, x: 75, yFromTop: 50, ai: FixedAIMasks()) < 0.05)
        // Moved right instead, what comes in at the left edge stays selected, as the frame cut it.
        let right = MaskTransform(pivot: NormalizedPoint(x: 0.5, y: 0.5), center: NormalizedPoint(x: 0.75, y: 0.5))
        let shifted = layer([MaskComponent(shape: .ai(kind: .subject), transform: right)])
        #expect(maskValue(shifted, x: 10, yFromTop: 50, ai: FixedAIMasks()) > 0.95)
        #expect(maskValue(shifted, x: 140, yFromTop: 50, ai: FixedAIMasks()) > 0.95)
        #expect(maskValue(shifted, x: 160, yFromTop: 50, ai: FixedAIMasks()) < 0.05)
    }

    @Test func invertingAppliesAfterTheMove() {
        let left = MaskTransform(pivot: NormalizedPoint(x: 0.5, y: 0.5), center: NormalizedPoint(x: 0.25, y: 0.5))
        let inverted = layer([MaskComponent(inverted: true, shape: .ai(kind: .subject), transform: left)])
        #expect(maskValue(inverted, x: 25, yFromTop: 50, ai: FixedAIMasks()) < 0.05)
        #expect(maskValue(inverted, x: 75, yFromTop: 50, ai: FixedAIMasks()) > 0.95)
    }

    @Test func gradientsAndRangesIgnoreATransform() {
        let shape = MaskShape.radial(center: NormalizedPoint(x: 0.25, y: 0.5), radiusX: 0.2, radiusY: 0.4, angle: 0, feather: 0.3)
        let moved = MaskTransform(pivot: NormalizedPoint(x: 0.25, y: 0.5), center: NormalizedPoint(x: 0.75, y: 0.5))
        let radial = layer([MaskComponent(shape: shape, transform: moved)])
        #expect(MaskComponent(shape: shape, transform: moved).placement == nil)
        #expect(maskValue(radial, x: 50, yFromTop: 50) > 0.95)
        #expect(maskValue(radial, x: 150, yFromTop: 50) < 0.02)
    }

    @Test func boundsAreMeasuredFromTheTop() throws {
        let stroke = BrushStroke(points: [NormalizedPoint(x: 0.1, y: 0.2), NormalizedPoint(x: 0.3, y: 0.2)], radius: 0.02, feather: 0)
        let bounds = try #require(MaskRenderer.bounds(of: .brush(strokes: [stroke]), aspect: Self.aspect, ai: nil))
        // The radius is 2% of the long edge: 0.02 of the width, 0.04 of the height.
        #expect(abs(bounds.x - 0.08) < 0.015)
        #expect(abs(bounds.x + bounds.width - 0.32) < 0.015)
        #expect(abs(bounds.y - 0.16) < 0.02)
        #expect(abs(bounds.y + bounds.height - 0.24) < 0.02)
    }

    @Test func boundsWaitForTheAIMask() throws {
        #expect(MaskRenderer.bounds(of: .ai(kind: .subject), aspect: Self.aspect, ai: nil) == nil)
        let subject = try #require(MaskRenderer.bounds(of: .ai(kind: .subject), aspect: Self.aspect, ai: FixedAIMasks()))
        #expect(abs(subject.x) < 0.01 && abs(subject.width - 0.5) < 0.02 && abs(subject.height - 1) < 0.01)
        let background = try #require(MaskRenderer.bounds(of: .ai(kind: .background), aspect: Self.aspect, ai: FixedAIMasks()))
        #expect(abs(background.x - 0.5) < 0.02 && abs(background.width - 0.5) < 0.02)
        #expect(MaskRenderer.bounds(of: .brush(strokes: []), aspect: Self.aspect, ai: nil) == nil)
        #expect(MaskRenderer.bounds(of: .luminance(low: 0, high: 1, feather: 0.1), aspect: Self.aspect, ai: nil) == nil)
    }

    @Test func anUnmovedPartEncodesAsBefore() throws {
        let component = MaskComponent(id: UUID(uuidString: "00000000-0000-0000-0000-000000000009")!, shape: .ai(kind: .subject))
        let json = String(decoding: try JSONEncoder().encode(component), as: UTF8.self)
        #expect(!json.contains("transform"))
        // And what versions before 1.0.16 stored decodes with no transform.
        let decoded = try JSONDecoder().decode(MaskComponent.self, from: Data(json.utf8))
        #expect(decoded.transform == nil)
        #expect(decoded == component)
    }

    @Test func aMovedPartRoundTrips() throws {
        var recipe = Recipe()
        let transform = MaskTransform(pivot: NormalizedPoint(x: 0.3, y: 0.4), center: NormalizedPoint(x: 0.5, y: 0.45),
                                      scaleX: 1.25, scaleY: 0.75, angle: 12.5)
        let mask = MaskLayer(name: "Subject", order: 1, components: [MaskComponent(shape: .ai(kind: .subject), transform: transform)],
                             adjustments: [.exposure: 0.5])
        recipe.setMask(mask, at: testClock.now())
        let decoded = try RecipeCodec.decode(try RecipeCodec.encode(recipe))
        #expect(decoded == recipe)
        #expect(decoded.masks.first?.components.first?.transform == transform)
    }
}
