import EditorCore
import SwiftUI

/// On-photo tools for the selected mask part: gradient handles, the radial ellipse,
/// brush painting, tap-to-select, and the move box (`MaskMoveTool`). Masks are stored
/// on the original, uncropped image, while the canvas shows it cropped and straightened;
/// `PhotoProjection` goes between the two. The photo can be zoomed and panned under them: pinch, or drag the
/// photo away from the handles; while painting, two fingers zoom and pan.
struct MaskCanvasOverlay: View {
    let model: EditorModel
    let viewSize: CGSize
    @State private var dragStart: MaskShape?
    @State private var brushCursor: CGPoint?
    @State private var zoomStart: (rect: CGRect, scale: Double, center: CGPoint)?
    @Environment(\.displayScale) private var displayScale

    /// The photo on screen, following zoom and pan.
    private var photo: PhotoProjection { model.photoProjection(in: viewSize) }

    /// How long the original's long edge is on screen at a point, relative to the shown photo's at Fit.
    private func zoomFactor(at point: NormalizedPoint) -> CGFloat {
        photo.originalLongEdge(at: point) / max(model.fitLongEdge(in: viewSize), 1)
    }

    var body: some View {
        ZStack {
            if model.movesSelectedPart {
                MaskMoveTool(model: model, viewSize: viewSize)
            } else {
                tool
            }
        }
        .frame(width: viewSize.width, height: viewSize.height)
    }

    @ViewBuilder
    private var tool: some View {
        switch model.selectedComponent?.shape {
        case .linear(let start, let end): linearTool(start: start, end: end)
        case .radial(let center, let rx, let ry, let angle, let feather): radialTool(center: center, rx: rx, ry: ry, angle: angle, feather: feather)
        case .brush: brushTool
        case .object(let seeds): tapTool(seeds: seeds)
        case .color, .luminance, .depth: tapTool(seeds: [])
        default: EmptyView()
        }
    }

    // MARK: Linear

    private func linearTool(start: NormalizedPoint, end: NormalizedPoint) -> some View {
        let photo = self.photo
        let middle = NormalizedPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        // Everything along a line across the gradient is masked equally.
        func across(_ point: NormalizedPoint) -> Path { Path(photo.gradientLine(through: point, start: start, end: end)) }
        return ZStack {
            ZStack {
                across(start).stroke(.white, lineWidth: 1.5)
                across(middle).stroke(.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
                across(end).stroke(.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                Path(photo.path([start, middle, end])).stroke(.white.opacity(0.8), lineWidth: 1)
            }
            .clipShape(Rectangle().path(in: photo.frame))
            .allowsHitTesting(false)
            handle(at: start, id: "start") { translation in
                guard case .linear(let s, let e) = dragStart, let s = moved(s, translation) else { return nil }
                return .linear(start: s, end: e)
            }
            handle(at: end, id: "end") { translation in
                guard case .linear(let s, let e) = dragStart, let e = moved(e, translation) else { return nil }
                return .linear(start: s, end: e)
            }
            handle(at: middle, id: "move", size: 22) { translation in
                guard case .linear(let s, let e) = dragStart else { return nil }
                // Both ends move together on the original, so the gradient keeps its length and direction.
                let middle = NormalizedPoint(x: (s.x + e.x) / 2, y: (s.y + e.y) / 2)
                guard let to = moved(middle, translation) else { return nil }
                let dx = to.x - middle.x, dy = to.y - middle.y
                return .linear(start: NormalizedPoint(x: s.x + dx, y: s.y + dy), end: NormalizedPoint(x: e.x + dx, y: e.y + dy))
            }
        }
    }

    // MARK: Radial

    private func radialTool(center: NormalizedPoint, rx: Double, ry: Double, angle: Double, feather: Double) -> some View {
        let photo = self.photo
        func edge(_ x: Double, _ y: Double, center: NormalizedPoint, rx: Double, ry: Double, angle: Double) -> NormalizedPoint {
            PhotoProjection.ellipsePoint(x: x, y: y, center: center, radiusX: rx, radiusY: ry, angle: angle, size: photo.map.originalSize)
        }
        // With the center cropped out of reach, only its handle waits at the view's edge.
        let centered = photo.viewPoint(center).map { CGRect(origin: .zero, size: viewSize).contains($0) } ?? false
        return ZStack {
            Path(photo.ellipse(center: center, radiusX: rx, radiusY: ry, angle: angle))
                .stroke(.white, lineWidth: 1.5)
                .allowsHitTesting(false)
            Path(photo.ellipse(center: center, radiusX: rx, radiusY: ry, angle: angle, scale: 1 - feather))
                .stroke(.white.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .allowsHitTesting(false)
            handle(at: center, id: "center", size: 22) { translation in
                guard case .radial(let center, let rx, let ry, let angle, let feather) = dragStart, let to = moved(center, translation) else { return nil }
                return .radial(center: to, radiusX: rx, radiusY: ry, angle: angle, feather: feather)
            }
            // The edge handles only move along the ellipse's own axes.
            handle(at: edge(1, 0, center: center, rx: rx, ry: ry, angle: angle), id: "rx", reachable: centered) { translation in
                guard case .radial(let center, let rx, let ry, let angle, let feather) = dragStart,
                      let to = photo.moved(edge(1, 0, center: center, rx: rx, ry: ry, angle: angle), by: translation) else { return nil }
                let radius = photo.radius(ofHandleAt: to, center: center, angle: angle, horizontal: true)
                return .radial(center: center, radiusX: max(radius, 0.01), radiusY: ry, angle: angle, feather: feather)
            }
            handle(at: edge(0, -1, center: center, rx: rx, ry: ry, angle: angle), id: "ry", reachable: centered) { translation in
                guard case .radial(let center, let rx, let ry, let angle, let feather) = dragStart,
                      let to = photo.moved(edge(0, -1, center: center, rx: rx, ry: ry, angle: angle), by: translation) else { return nil }
                let radius = photo.radius(ofHandleAt: to, center: center, angle: angle, horizontal: false)
                return .radial(center: center, radiusX: rx, radiusY: max(radius, 0.01), angle: angle, feather: feather)
            }
        }
    }

    // MARK: Brush

    private var brushTool: some View {
        // The same size on screen at any zoom; zoomed in, it paints finer.
        let radius = model.brushSize * model.fitLongEdge(in: viewSize)
        return ZStack {
            brushInput
                .accessibilityLabel("Paint mask. Pinch or drag with two fingers to zoom and move.")
                .accessibilityIdentifier("mask.brushCanvas")
            if let brushCursor {
                Circle()
                    .strokeBorder(model.brushErase ? Color.red : .white, lineWidth: 1.5)
                    .frame(width: radius * 2, height: radius * 2)
                    .position(brushCursor)
                    .allowsHitTesting(false)
            }
        }
    }

    private func beginStroke(at point: CGPoint) {
        let start = photo.touched(point)
        model.beginStroke(at: start, zoomFactor: zoomFactor(at: start))
    }

    /// One finger paints; two fingers zoom and pan, and cancel a stroke just begun.
    @ViewBuilder
    private var brushInput: some View {
        #if os(iOS)
        CanvasInput(handlers: CanvasInputHandlers(
            paintBegan: { point in
                brushCursor = point
                beginStroke(at: point)
            },
            paintMoved: { point in
                brushCursor = point
                model.extendStroke(to: photo.touched(point))
            },
            paintEnded: { _ in
                brushCursor = nil
                model.endStroke()
            },
            paintCancelled: {
                brushCursor = nil
                model.cancelStroke()
            },
            tapped: { point in
                beginStroke(at: point)
                model.endStroke()
            },
            zoomBegan: { model.beginCanvasZoom(at: $0, displayScale: displayScale) },
            zoomChanged: { model.changeCanvasZoom(scale: $0, center: $1, displayScale: displayScale) },
            zoomEnded: { model.endCanvasZoom() }
        ))
        #else
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        brushCursor = drag.location
                        if model.paintingStroke == nil {
                            beginStroke(at: drag.startLocation)
                        }
                        model.extendStroke(to: photo.touched(drag.location))
                    }
                    .onEnded { _ in
                        model.endStroke()
                        brushCursor = nil
                    }
            )
            .simultaneousGesture(
                // Trackpad pinch zooms around the pointer.
                MagnifyGesture()
                    .onChanged { value in
                        model.cancelStroke()
                        let drawable = model.renderer.lastDrawableSize
                        if zoomStart == nil {
                            zoomStart = (model.renderer.imageRect(in: drawable), model.zoomScale(drawableSize: drawable),
                                         CGPoint(x: value.startLocation.x * displayScale, y: value.startLocation.y * displayScale))
                        }
                        guard let start = zoomStart else { return }
                        model.zoom(to: start.scale * value.magnification, anchor: start.center, from: start.rect, startScale: start.scale, drawableSize: drawable)
                    }
                    .onEnded { _ in zoomStart = nil }
            )
        #endif
    }

    // MARK: Tap

    private func tapTool(seeds: [NormalizedPoint]) -> some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { location in
                    guard photo.frame.contains(location) else { return }
                    model.tapForMask(at: photo.touched(location))
                }
                .accessibilityLabel("Tap to select")
                .accessibilityIdentifier("mask.tapCanvas")
            ForEach(Array(seeds.enumerated()), id: \.offset) { _, seed in
                // Taps on a part that was cropped away since still count, unseen. A moved
                // object shows its taps where they went with it.
                let shown = model.selectedComponent?.placement?.apply(seed, aspect: model.originalAspect) ?? seed
                if let place = photo.viewPoint(shown), photo.frame.contains(place) {
                    Circle()
                        .fill(Theme.accent)
                        .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                        .frame(width: 14, height: 14)
                        .position(place)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    // MARK: Helpers

    private func moved(_ point: NormalizedPoint, _ translation: CGSize) -> NormalizedPoint? {
        photo.moved(point, by: translation).map { NormalizedPoint(x: min(max($0.x, -0.5), 1.5), y: min(max($0.y, -0.5), 1.5)) }
    }

    /// A draggable handle. `update` maps the drag translation onto a new shape,
    /// starting from the shape at the start of the drag.
    @ViewBuilder
    private func handle(at point: NormalizedPoint, id: String, size: CGFloat = 18, reachable: Bool = true,
                        update: @escaping (CGSize) -> MaskShape?) -> some View {
        if let place = photo.viewPoint(point) {
            knob(at: reachable ? model.reachable(place, in: viewSize) : place, id: id, size: size, update: update)
        }
    }

    private func knob(at point: CGPoint, id: String, size: CGFloat, update: @escaping (CGSize) -> MaskShape?) -> some View {
        Circle()
            .fill(.white)
            .overlay(Circle().strokeBorder(Theme.ground, lineWidth: 1.5))
            .shadow(radius: 2)
            .frame(width: size, height: size)
            .frame(width: Theme.minTouch, height: Theme.minTouch)
            .contentShape(Rectangle())
            .position(point)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if dragStart == nil { dragStart = model.selectedComponent?.shape }
                        if let shape = update(drag.translation) {
                            model.editSelectedShape { $0 = shape }
                        }
                    }
                    .onEnded { _ in
                        dragStart = nil
                        if let name = model.selectedMask?.name { model.pushHistory(label: "\(name): move") }
                    }
            )
            .accessibilityIdentifier("mask.handle.\(id)")
    }
}
