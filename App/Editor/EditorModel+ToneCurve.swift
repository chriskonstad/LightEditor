import EditorCore
import SwiftUI

/// A tone picked on the photo for the tone curve. View state, not part of the recipe:
/// a pick changes nothing until its handle, or its marker on the graph, is dragged.
struct TonePick {
    /// Where on the displayed photo, border included, so the handle follows zoom and pan.
    var position: NormalizedPoint
    var sample: ToneCurveSample
}

/// The tone curves and the tone picker.
extension EditorModel {
    /// Whether the tone picker is on and has the photo: a finger then picks instead of
    /// panning or opening full screen.
    var picksTone: Bool {
        isPickingTone && tab == .light && phase == .ready && !isCropping && !isRetouching && !compare && !fullScreen
    }

    /// The curve's points; a straight line when the recipe has none.
    func curvePoints(_ channel: ToneCurveChannel) -> [CurvePoint] {
        if case .curve(let points)? = recipe[.toneCurve(channel)], points.count >= 2 { return points }
        return ToneCurveEdit.identity
    }

    /// Where the picked tone sits on the current curve: its input and the curve's output.
    var pickedCurvePoint: CurvePoint? {
        guard picksTone, let input = tonePick?.sample.input(to: curveChannel, in: recipe) else { return nil }
        return CurvePoint(x: input, y: ToneCurveTable(curvePoints(curveChannel)).value(at: input))
    }

    func toggleTonePicker() {
        isPickingTone.toggle()
        if isPickingTone { splitView = false }
    }

    // MARK: Picking

    /// Measures the tone under `point` of the displayed photo and refreshes the loupe.
    /// The work runs off the main thread, one at a time, and only the latest point waits.
    /// - Parameters:
    ///   - pointsWide: how wide the photo is on screen, in points.
    ///   - loupeSpan: how much of the photo the loupe shows, in points; nil for no loupe.
    func pickTone(at point: NormalizedPoint, pointsWide: CGFloat, loupeSpan: CGFloat?) {
        tonePickWaiting = (point, pointsWide, loupeSpan)
        guard tonePickTask == nil else { return }
        tonePickTask = Task { [weak self] in
            while let self, let next = self.tonePickWaiting {
                self.tonePickWaiting = nil
                await self.measureTone(at: next.point, pointsWide: next.pointsWide, loupeSpan: next.loupeSpan)
            }
            self?.tonePickTask = nil
        }
    }

    private func measureTone(at point: NormalizedPoint, pointsWide: CGFloat, loupeSpan: CGFloat?) async {
        guard let source = tonePickSource, let shown = renderer.image, pointsWide > 0 else { return }
        let input = GradeGraph.toneCurveInput(recipe, base: source.image, inputs: source.inputs)
        // The displayed image has the border around it; the curves' input doesn't.
        let layout = Finishing.layout(photo: input.extent.size, recipe: recipe)
        let center = CGPoint(x: input.extent.minX + point.x * layout.canvas.width - layout.photo.minX,
                             y: input.extent.minY + (1 - point.y) * layout.canvas.height - layout.photo.minY)
        // About a fingertip's center on screen, so it samples what looks like one tone.
        let side = Int((layout.canvas.width / pointsWide * 6).rounded())
        let extent = shown.extent
        let magnified = loupeSpan.map { span -> CGRect in
            let size = span / pointsWide * extent.width
            return CGRect(x: extent.minX + point.x * extent.width - size / 2,
                          y: extent.minY + (1 - point.y) * extent.height - size / 2, width: size, height: size)
        }
        let inputImage = UncheckedImage(input), shownImage = UncheckedImage(shown)
        let (sample, loupe) = await Task.detached(priority: .userInitiated) { () -> (ToneCurveSample?, SendableImage?) in
            let sample = ToneCurveSample.measure(inputImage.image, around: center, side: max(side, 3))
            let loupe = magnified.flatMap {
                RenderContext.shared.createCGImage(PreviewRenderer.limitedToOutputRange(shownImage.image), from: $0,
                                                   format: .RGBA8, colorSpace: RenderContext.displayP3)
            }
            return (sample, loupe.map(SendableImage.init))
        }.value
        guard isPickingTone else { return }
        // Off the photo (on its border, or past a straightened edge) the last pick stays.
        if let sample { tonePick = TonePick(position: point, sample: sample) }
        if let loupe { toneLoupe = loupe }
    }

    // MARK: Adjusting the picked tone

    /// Starts moving the picked tone's point on the current curve, adding it if needed.
    func beginToneDrag() {
        guard let picked = pickedCurvePoint else { return }
        let points = curvePoints(curveChannel)
        if let index = ToneCurveEdit.point(forInput: picked.x, in: points) {
            toneDrag = (points, index)
        } else if let added = ToneCurveEdit.adding(picked, to: points) {
            toneDrag = (added.points, added.index)
        }
    }

    /// Raises (or lowers) the picked tone by `amount` of the curve's height from where
    /// the drag began. It can't leave the graph, so a long drag never removes the point.
    func moveToneDrag(by amount: Double) {
        guard let drag = toneDrag else { return }
        let start = drag.points[drag.index]
        let moved = ToneCurveEdit.moving(drag.index, to: CurvePoint(x: start.x, y: min(max(start.y + amount, 0), 1)), in: drag.points)
        setLive(.toneCurve(curveChannel), .curve(moved.points))
    }

    func endToneDrag() {
        guard toneDrag != nil else { return }
        toneDrag = nil
        commit(.toneCurve(curveChannel))
    }

    /// A pick measured the photo going into the curves. When anything but the curves
    /// changes, that tone is out of date.
    func dropStaleTonePick(since old: Recipe) {
        guard tonePick != nil else { return }
        let curves = Set(ToneCurveChannel.allCases.map(ParamKey.toneCurve))
        func rest(_ recipe: Recipe) -> [ParamKey: ParamValue] { recipe.params.filter { !curves.contains($0.key) } }
        if rest(old) != rest(recipe) { tonePick = nil }
    }
}
