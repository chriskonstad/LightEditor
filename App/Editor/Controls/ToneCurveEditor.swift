import EditorCore
import SwiftUI

extension ToneCurveChannel {
    /// The curve's color on the graph and in the photo's handle.
    var color: Color {
        switch self {
        case .rgb: Theme.textPrimary
        case .red: Color(hex: 0xFF6B61)
        case .green: Color(hex: 0x5AD26B)
        case .blue: Color(hex: 0x6AA5FF)
        case .luma: Color(hex: 0xE8D9A8)
        }
    }
}

/// The tone curves, one at a time: RGB, Red, Green, Blue and Luma, with the other edited
/// ones faint behind. Drag a point to move it; drag the line, tap, or touch and hold
/// and then drag, to add one; drag a point off the top or bottom, or double-tap it, to
/// remove it. Swipes that start away from the line and its points scroll the panel:
/// the graph fills most of it on an iPhone, so it must not trap them.
///
/// The button beside the channels turns on the tone picker (`TonePickerOverlay`): the
/// picked tone shows here as a line and a ring, and dragging the ring adds its point.
struct ToneCurveEditor: View {
    let model: EditorModel

    /// How close a touch must be to grab a point: a full-size touch target around it.
    private static let grabRadius = Theme.minTouch / 2
    /// How close a touch must be to the line to add a point by dragging it (issue #8):
    /// narrower than a point's, so swipes near the line still scroll the panel.
    private static let lineRadius = Theme.minTouch * 0.3

    private var channel: ToneCurveChannel { model.curveChannel }
    private var key: ParamKey { .toneCurve(channel) }
    /// While dragging, the drag's own points: the recipe drops a curve that's (still) straight.
    private var points: [CurvePoint] { drag?.current ?? model.curvePoints(channel) }

    private struct PointDrag {
        /// The curve when the drag began, so a point dragged off and back returns.
        var start: [CurvePoint]
        var current: [CurvePoint]
        var index: Int
        /// From the finger to the point, so grabbing a point off-center doesn't move it.
        var offset: CGSize
        var removing = false
    }

    @State private var drag: PointDrag?
    /// Counts grabs, for the haptic tap that says a point is held.
    @State private var grabs = 0
    @State private var width: CGFloat = 340

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    ToneCurveChannelChips(model: model)
                    ToneCurveChannelMenu(model: model)
                }
                Spacer(minLength: 0)
                pickerButton
            }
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
                Button("Reset curve") { model.reset(key) }
                    .font(.caption)
                    .disabled(model.recipe[key] == nil)
                    .accessibilityLabel("Reset \(channel.displayName) curve")
                    .accessibilityIdentifier("toneCurve.reset")
            }
        }
    }

    #if os(iOS)
    private static let hint = "Drag the line or tap to add a point. Drag one off the graph or double-tap it to remove it."
    #else
    private static let hint = "Drag to add or move a point. Drag one off the graph or double-click it to remove it."
    #endif

    private var pickerButton: some View {
        Button { model.toggleTonePicker() } label: {
            Image(systemName: "scope")
                .font(.body.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .foregroundStyle(model.isPickingTone ? Theme.onAccent : Theme.textPrimary)
                .frame(width: 34, height: 34)
                .background(model.isPickingTone ? Theme.accent : Theme.panelRaised, in: Circle())
                .frame(minWidth: Theme.minTouch, minHeight: Theme.minTouch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.phase != .ready)
        .help("Pick a tone on the photo")
        .accessibilityLabel("Pick a tone on the photo")
        .accessibilityAddTraits(model.isPickingTone ? .isSelected : [])
        .accessibilityIdentifier("toneCurve.pick")
    }

    private static func path(_ points: [CurvePoint], in size: CGSize) -> Path {
        let samples = ToneCurveSampler.sample(points, count: 128)
        return Path { path in
            for (index, value) in samples.enumerated() {
                let point = CGPoint(x: CGFloat(index) / CGFloat(samples.count - 1) * size.width, y: (1 - CGFloat(value)) * size.height)
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        }
    }

    /// Where the tone picked on the photo sits on this curve.
    @ViewBuilder
    private func pickedMarker(in size: CGSize) -> some View {
        if let picked = model.pickedCurvePoint {
            let x = picked.x * size.width
            Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) }
                .stroke(Theme.accent.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            Circle()
                .strokeBorder(Theme.accent, lineWidth: 2.5)
                .frame(width: 20, height: 20)
                .position(x: x, y: (1 - picked.y) * size.height)
        }
    }

    private var graph: some View {
        GeometryReader { proxy in
            let size = proxy.size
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
                Path { $0.move(to: CGPoint(x: 0, y: size.height)); $0.addLine(to: CGPoint(x: size.width, y: 0)) }
                    .stroke(Theme.divider, lineWidth: 1)
                ForEach(ToneCurveChannel.allCases.filter { $0 != channel && model.recipe[.toneCurve($0)] != nil }) { other in
                    Self.path(model.curvePoints(other), in: size).stroke(other.color.opacity(0.4), lineWidth: 1)
                }
                Self.path(points, in: size).stroke(channel.color, lineWidth: 1.5)
                ForEach(points.indices, id: \.self) { index in
                    let held = drag?.index == index && drag?.removing == false
                    Circle()
                        .fill(held ? Theme.accent : channel.color)
                        .frame(width: held ? 18 : 12, height: held ? 18 : 12)
                        .position(x: points[index].x * size.width, y: (1 - points[index].y) * size.height)
                }
                pickedMarker(in: size)
            }
            .contentShape(Rectangle())
            .controlTouches(.handles { grabbed(at: $0, size) != nil || isOnMarker($0, size) || spotOnLine($0, size) != nil }, ControlTouchHandlers(
                began: { begin(at: $0, size) },
                moved: { location, _ in move(to: location, size) },
                ended: end,
                doubleTap: { remove(at: $0, size) },
                tap: { add(at: $0, size) }
            ))
        }
        // 1.6 wide to 1 high, but never taller than the panel leaves beside the channel row,
        // so the whole curve shows at once: an iPhone SE's or a portrait iPad's is short.
        .containerRelativeFrame(.vertical) { panel, _ in min(width / 1.6, max(panel - Theme.minTouch - 16, 130)) }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .sensoryFeedback(.selection, trigger: grabs)
        .accessibilityElement()
        .accessibilityLabel(channel == .rgb ? "Tone curve" : "\(channel.displayName) tone curve")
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

    /// Where on the line a touch is, if it's on it: a drag from there adds a point.
    private func spotOnLine(_ location: CGPoint, _ size: CGSize) -> CurvePoint? {
        ToneCurveEdit.spotOnCurve(
            near: normalized(location, size), in: points, width: size.width, height: size.height, radius: Self.lineRadius
        )
    }

    /// Whether a touch is on the picked tone's ring.
    private func isOnMarker(_ location: CGPoint, _ size: CGSize) -> Bool {
        guard let picked = model.pickedCurvePoint else { return false }
        return hypot(picked.x * size.width - location.x, (1 - picked.y) * size.height - location.y) <= Self.grabRadius
    }

    private func begin(at location: CGPoint, _ size: CGSize) {
        let touch = normalized(location, size)
        let current = points
        if let index = grabbed(at: location, size) {
            let offset = CGSize(width: current[index].x - touch.x, height: current[index].y - touch.y)
            drag = PointDrag(start: current, current: current, index: index, offset: offset)
        } else if isOnMarker(location, size), let picked = model.pickedCurvePoint, let added = ToneCurveEdit.adding(picked, to: current) {
            // The picked tone's point starts on the curve, so grabbing it changes nothing yet.
            drag = PointDrag(start: added.points, current: added.points, index: added.index, offset: CGSize(width: picked.x - touch.x, height: picked.y - touch.y))
        } else if let spot = spotOnLine(location, size), let added = ToneCurveEdit.adding(spot, to: current) {
            // Dragging the line: the new point starts on it, under the finger, so the curve doesn't jump.
            drag = PointDrag(start: added.points, current: added.points, index: added.index, offset: CGSize(width: spot.x - touch.x, height: spot.y - touch.y))
            model.setLive(key, .curve(added.points))
        } else if let added = ToneCurveEdit.adding(touch, to: current) {
            drag = PointDrag(start: added.points, current: added.points, index: added.index, offset: .zero)
            model.setLive(key, .curve(added.points))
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
        current.current = moved.points
        drag = current
        // The recipe stores a straight line as no curve.
        model.setLive(key, .curve(moved.points))
    }

    private func end() {
        guard drag != nil else { return }
        drag = nil
        model.commit(key)
    }

    private func add(at location: CGPoint, _ size: CGSize) {
        guard grabbed(at: location, size) == nil, !isOnMarker(location, size),
              let added = ToneCurveEdit.adding(normalized(location, size), to: points) else { return }
        grabs += 1
        model.set(key, .curve(added.points))
    }

    private func remove(at location: CGPoint, _ size: CGSize) {
        var current = points
        guard let index = grabbed(at: location, size), ToneCurveEdit.isRemovable(index, in: current) else { return }
        current.remove(at: index)
        model.set(key, .curve(current))
    }
}

/// Chips to switch curves. An edited curve's chip has a dot.
private struct ToneCurveChannelChips: View {
    let model: EditorModel

    var body: some View {
        HStack(spacing: 0) {
            ForEach(ToneCurveChannel.allCases) { channel in chip(channel) }
        }
    }

    private func chip(_ channel: ToneCurveChannel) -> some View {
        let selected = channel == model.curveChannel
        return Button { model.curveChannel = channel } label: {
            Text(channel.displayName)
                .font(.footnote.weight(selected ? .semibold : .regular))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(selected ? channel.color : Theme.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(selected ? Theme.panelRaised : .clear, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? Theme.divider : .clear, lineWidth: 1))
                .overlay(alignment: .bottom) {
                    if model.recipe[.toneCurve(channel)] != nil {
                        Circle().fill(channel.color).frame(width: 5, height: 5).offset(y: 6)
                    }
                }
                .frame(minWidth: Theme.minTouch, minHeight: Theme.minTouch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(channel.displayName) curve")
        .accessibilityValue(model.recipe[.toneCurve(channel)] != nil ? "Edited" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("toneCurve.channel.\(channel.rawValue)")
    }
}

/// The chips as a menu, for when they don't fit (narrow panels, large text sizes).
private struct ToneCurveChannelMenu: View {
    @Bindable var model: EditorModel

    var body: some View {
        // A Menu, not a menu-style Picker: only a label's own frame grows the hit area.
        Menu {
            Picker("Curve", selection: $model.curveChannel) {
                ForEach(ToneCurveChannel.allCases) { Text($0.displayName).tag($0) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(model.curveChannel.displayName)
                Image(systemName: "chevron.up.chevron.down").imageScale(.small)
            }
            .foregroundStyle(Theme.accent)
            .touchTarget()
        }
        .accessibilityIdentifier("toneCurve.channelMenu")
    }
}
