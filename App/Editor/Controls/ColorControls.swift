import EditorCore
import SwiftUI

/// The eight HSL swatches. The selected one drives the hue/sat/lum sliders below.
struct HueSwatches: View {
    @Binding var selection: HueBand
    let model: EditorModel
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(HueBand.allCases) { band in
                let selected = band == selection
                let edited = HSLComponent.allCases.contains { model.recipe[.hsl(band, $0)] != nil }
                Button {
                    selection = band
                } label: {
                    Circle()
                        .fill(Color(hue: band.swatchHue / 360, saturation: 0.8, brightness: 0.9))
                        .frame(width: 26, height: 26)
                        .overlay(Circle().strokeBorder(Theme.textPrimary, lineWidth: selected ? 2.5 : 0).padding(-4))
                        .overlay(alignment: .bottom) {
                            if edited { Circle().fill(Theme.accent).frame(width: 5, height: 5).offset(y: 10) }
                        }
                        .frame(maxWidth: .infinity, minHeight: Theme.minTouch)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // Press and hold to see which colors in the photo this band affects.
                .onLongPressGesture(minimumDuration: 0.3, maximumDistance: 20) {
                    selection = band
                } onPressingChanged: { pressing in
                    if pressing {
                        holdTask = Task {
                            try? await Task.sleep(for: .milliseconds(300))
                            guard !Task.isCancelled else { return }
                            model.hslSelection = band
                        }
                    } else {
                        holdTask?.cancel()
                        model.hslSelection = nil
                    }
                }
                .accessibilityLabel(band.displayName)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityHint("Press and hold to show these colors in the photo")
                .accessibilityIdentifier("swatch.\(band.rawValue)")
            }
        }
    }
}

/// A point-curve editor over a histogram-free grid. Drag a point to move it; tap, or
/// touch and hold and then drag, to add one; drag a point off the top or bottom, or
/// double-tap it, to remove it. Swipes that don't start on a point scroll the panel:
/// the graph fills most of it on an iPhone, so it must not trap them.
struct ToneCurveEditor: View {
    let model: EditorModel

    /// How close a touch must be to grab a point: a full-size touch target around it.
    private static let grabRadius = Theme.minTouch / 2

    private var points: [CurvePoint] {
        if case .curve(let points)? = model.recipe[.toneCurve], points.count >= 2 { return points }
        return ToneCurveEdit.identity
    }

    private struct PointDrag {
        /// The curve when the drag began, so a point dragged off and back returns.
        var start: [CurvePoint]
        var index: Int
        /// From the finger to the point, so grabbing a point off-center doesn't move it.
        var offset: CGSize
        var removing = false
    }

    @State private var drag: PointDrag?
    /// Counts grabs, for the haptic tap that says a point is held.
    @State private var grabs = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            graph
            HStack {
                let removing = drag?.removing == true
                // The hint keeps its space, so the panel doesn't jump during a drag.
                Text(Self.hint)
                    .foregroundStyle(Theme.textSecondary)
                    .opacity(removing ? 0 : 1)
                    .accessibilityHidden(removing)
                    .overlay(alignment: .topLeading) {
                        if removing { Text("Release to remove the point").foregroundStyle(Theme.accent) }
                    }
                    .font(.caption)
                Spacer()
                Button("Reset curve") { model.reset(.toneCurve) }
                    .font(.caption)
                    .disabled(model.recipe[.toneCurve] == nil)
                    .accessibilityIdentifier("toneCurve.reset")
            }
        }
    }

    #if os(iOS)
    private static let hint = "Tap to add a point, then drag it. Drag one off the graph or double-tap it to remove it."
    #else
    private static let hint = "Drag to add or move a point. Drag one off the graph or double-click it to remove it."
    #endif

    private var graph: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let samples = ToneCurveSampler.sample(points, count: 64)
            ZStack {
                Rectangle().fill(Theme.panelRaised)
                Path { path in
                    for i in 1..<4 {
                        let f = CGFloat(i) / 4
                        path.move(to: CGPoint(x: f * size.width, y: 0)); path.addLine(to: CGPoint(x: f * size.width, y: size.height))
                        path.move(to: CGPoint(x: 0, y: f * size.height)); path.addLine(to: CGPoint(x: size.width, y: f * size.height))
                    }
                }
                .stroke(Theme.divider, lineWidth: 1)
                Path { path in
                    for (index, value) in samples.enumerated() {
                        let point = CGPoint(x: CGFloat(index) / CGFloat(samples.count - 1) * size.width, y: (1 - CGFloat(value)) * size.height)
                        if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                }
                .stroke(Theme.textPrimary, lineWidth: 1.5)
                ForEach(points.indices, id: \.self) { index in
                    let held = drag?.index == index && drag?.removing == false
                    Circle()
                        .fill(held ? Theme.accent : Theme.textPrimary)
                        .frame(width: held ? 18 : 12, height: held ? 18 : 12)
                        .position(x: points[index].x * size.width, y: (1 - points[index].y) * size.height)
                }
            }
            .contentShape(Rectangle())
            .controlTouches(.handles { grabbed(at: $0, size) != nil }, ControlTouchHandlers(
                began: { begin(at: $0, size) },
                moved: { location, _ in move(to: location, size) },
                ended: end,
                doubleTap: { remove(at: $0, size) },
                tap: { add(at: $0, size) }
            ))
        }
        .aspectRatio(1.6, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .sensoryFeedback(.selection, trigger: grabs)
        .accessibilityElement()
        .accessibilityLabel("Tone curve")
        .accessibilityValue("\(points.count) points")
        .accessibilityIdentifier("toneCurve")
    }

    // MARK: Touches

    private func normalized(_ location: CGPoint, _ size: CGSize) -> CurvePoint {
        CurvePoint(x: location.x / max(size.width, 1), y: 1 - location.y / max(size.height, 1))
    }

    private func grabbed(at location: CGPoint, _ size: CGSize) -> Int? {
        ToneCurveEdit.grabbedPoint(
            at: normalized(location, size), in: points, width: size.width, height: size.height, radius: Self.grabRadius
        )
    }

    private func begin(at location: CGPoint, _ size: CGSize) {
        let touch = normalized(location, size)
        let current = points
        if let index = grabbed(at: location, size) {
            let offset = CGSize(width: current[index].x - touch.x, height: current[index].y - touch.y)
            drag = PointDrag(start: current, index: index, offset: offset)
        } else if let added = ToneCurveEdit.adding(touch, to: current) {
            drag = PointDrag(start: added.points, index: added.index, offset: .zero)
            model.setLive(.toneCurve, .curve(added.points))
        } else {
            return
        }
        grabs += 1
    }

    private func move(to location: CGPoint, _ size: CGSize) {
        guard var current = drag else { return }
        let touch = normalized(location, size)
        let target = CurvePoint(x: touch.x + current.offset.width, y: touch.y + current.offset.height)
        let moved = ToneCurveEdit.moving(current.index, to: target, in: current.start)
        current.removing = moved.removed
        drag = current
        // The recipe stores a straight line as no curve.
        model.setLive(.toneCurve, .curve(moved.points))
    }

    private func end() {
        guard drag != nil else { return }
        drag = nil
        model.commit(.toneCurve)
    }

    private func add(at location: CGPoint, _ size: CGSize) {
        guard grabbed(at: location, size) == nil,
              let added = ToneCurveEdit.adding(normalized(location, size), to: points) else { return }
        grabs += 1
        model.set(.toneCurve, .curve(added.points))
    }

    private func remove(at location: CGPoint, _ size: CGSize) {
        var current = points
        guard let index = grabbed(at: location, size), ToneCurveEdit.isRemovable(index, in: current) else { return }
        current.remove(at: index)
        model.set(.toneCurve, .curve(current))
    }
}

/// Small RGB + luma histogram for the photo overlay and the Mac inspector.
struct HistogramView: View {
    let histogram: Histogram

    var body: some View {
        Canvas { context, size in
            func draw(_ bins: [Float], _ color: Color) {
                guard bins.count > 1 else { return }
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for (index, value) in bins.enumerated() {
                    path.addLine(to: CGPoint(x: CGFloat(index) / CGFloat(bins.count - 1) * size.width, y: size.height * (1 - CGFloat(min(value, 1)))))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                context.fill(path, with: .color(color))
            }
            context.blendMode = .plusLighter
            draw(histogram.red, .red.opacity(0.55))
            draw(histogram.green, .green.opacity(0.55))
            draw(histogram.blue, .blue.opacity(0.6))
            context.blendMode = .normal
            draw(histogram.luma, .white.opacity(0.18))
        }
        .accessibilityHidden(true)
    }
}
