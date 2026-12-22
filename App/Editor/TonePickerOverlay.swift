import EditorCore
import SwiftUI

/// The tone picker on the photo. Drag over the photo to find a tone, with a loupe
/// beside the finger and a marker following on the graph; lift, then drag the handle
/// left there up or down to brighten or darken that tone on the current curve.
/// Two fingers zoom and pan, as when painting.
struct TonePickerOverlay: View {
    let model: EditorModel
    let viewSize: CGSize
    @Environment(\.displayScale) private var displayScale

    private enum Touch {
        case picking(CGPoint)
        /// Dragging the handle, from this height.
        case adjusting(from: CGFloat)
    }

    @State private var touch: Touch?

    private static let loupeSize: CGFloat = 104
    private static let loupeZoom: CGFloat = 2.5
    /// How far a finger travels for the curve's full height. Longer than the graph is
    /// tall on an iPhone, so the photo gives finer steps than the graph.
    private static let fullTravel: CGFloat = 320

    private var frame: CGRect { model.photoFrame(in: viewSize) }

    private var handlePosition: CGPoint? {
        guard let position = model.tonePick?.position else { return nil }
        return CGPoint(x: frame.minX + position.x * frame.width, y: frame.minY + position.y * frame.height)
    }

    var body: some View {
        ZStack {
            input
                .accessibilityLabel("Tone picker. Drag over the photo to pick a tone.")
                .accessibilityIdentifier("tonePicker.canvas")
            if case .picking(let point) = touch {
                loupe(at: point)
            } else if let handlePosition, let picked = model.pickedCurvePoint {
                handle(picked).position(handlePosition)
            }
        }
        .frame(width: viewSize.width, height: viewSize.height)
        .sensoryFeedback(.selection, trigger: isAdjusting) { _, new in new }
    }

    private var isAdjusting: Bool {
        if case .adjusting = touch { true } else { false }
    }

    // MARK: Touches

    private func began(_ point: CGPoint) {
        if let handlePosition, hypot(point.x - handlePosition.x, point.y - handlePosition.y) <= 32 {
            touch = .adjusting(from: point.y)
            model.beginToneDrag()
        } else {
            moved(point)
        }
    }

    private func moved(_ point: CGPoint) {
        if case .adjusting(let start) = touch {
            model.moveToneDrag(by: (start - point.y) / Self.fullTravel)
        } else {
            touch = .picking(point)
            if !model.showsToneLoupe { model.showsToneLoupe = true }
            pick(point, loupe: true)
        }
    }

    private func ended() {
        if isAdjusting { model.endToneDrag() }
        touch = nil
        model.showsToneLoupe = false
    }

    private func pick(_ point: CGPoint, loupe: Bool) {
        guard frame.width > 0, frame.height > 0, frame.contains(point) else { return }
        let position = NormalizedPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height)
        model.pickTone(at: position, pointsWide: frame.width, loupeSpan: loupe ? Self.loupeSize / Self.loupeZoom : nil)
    }

    @ViewBuilder
    private var input: some View {
        #if os(iOS)
        CanvasInput(handlers: CanvasInputHandlers(
            paintBegan: began,
            paintMoved: moved,
            paintEnded: { _ in ended() },
            paintCancelled: ended,
            tapped: { pick($0, loupe: false) },
            zoomBegan: { model.beginCanvasZoom(at: $0, displayScale: displayScale) },
            zoomChanged: { model.changeCanvasZoom(scale: $0, center: $1, displayScale: displayScale) },
            zoomEnded: { model.endCanvasZoom() },
            paintsOnHold: true
        ))
        #else
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if touch == nil { began(drag.startLocation) }
                        moved(drag.location)
                    }
                    .onEnded { _ in ended() }
            )
        #endif
    }

    // MARK: Loupe

    /// The photo around the finger, magnified, beside the finger so it isn't covered.
    private func loupe(at point: CGPoint) -> some View {
        let half = Self.loupeSize / 2
        var center = CGPoint(x: point.x, y: point.y - half - 44)
        if center.y < half + 4 {
            center.x = point.x + (point.x > viewSize.width / 2 ? -1 : 1) * (half + 44)
            center.y = point.y
        }
        center.x = min(max(center.x, half + 4), max(viewSize.width - half - 4, half + 4))
        center.y = min(max(center.y, half + 4), max(viewSize.height - half - 4, half + 4))
        return ZStack {
            Circle().fill(.black)
            if let image = model.toneLoupe?.image {
                Image(decorative: image, scale: 1).resizable().interpolation(.medium)
            }
            Circle().strokeBorder(.white, lineWidth: 1.5).frame(width: 16, height: 16).shadow(color: .black, radius: 1)
            if let picked = model.pickedCurvePoint {
                Text(Self.percent(picked.x))
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black.opacity(0.65), in: Capsule())
                    .foregroundStyle(.white)
                    .offset(y: half - 18)
            }
        }
        .frame(width: Self.loupeSize, height: Self.loupeSize)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(.white, lineWidth: 2))
        .shadow(color: .black.opacity(0.5), radius: 6, y: 2)
        .position(center)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: Handle

    private func handle(_ picked: CurvePoint) -> some View {
        let color = model.curveChannel.color
        return VStack(spacing: 1) {
            Image(systemName: "chevron.up")
            Circle()
                .strokeBorder(isAdjusting ? Theme.accent : .white, lineWidth: 3)
                .background(Circle().fill(color.opacity(0.35)))
                .frame(width: 24, height: 24)
            Image(systemName: "chevron.down")
        }
        .font(.system(size: 11, weight: .bold))
        .foregroundStyle(isAdjusting ? Theme.accent : .white)
        .shadow(color: .black.opacity(0.8), radius: 1.5)
        .overlay {
            if isAdjusting {
                Text("\(Self.percent(picked.x)) → \(Self.percent(picked.y))")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .fixedSize()
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.black.opacity(0.65), in: Capsule())
                    .foregroundStyle(.white)
                    // Toward the middle of the photo, so it stays on screen.
                    .offset(x: (handlePosition?.x ?? 0) > viewSize.width / 2 ? -76 : 76)
            }
        }
        // The canvas under it takes the touches (it also needs two fingers for zoom).
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("Picked tone, \(model.curveChannel.displayName) curve")
        .accessibilityValue("\(Self.percent(picked.x)), now \(Self.percent(picked.y))")
        .accessibilityAdjustableAction { direction in
            model.beginToneDrag()
            model.moveToneDrag(by: direction == .increment ? 0.02 : -0.02)
            model.endToneDrag()
        }
        .accessibilityIdentifier("tonePicker.handle")
    }

    private static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
}

/// Says what the tone picker does next, with the way out of it. Stands in for the
/// camera badge while the picker is on.
struct TonePickerBar: View {
    let model: EditorModel

    var body: some View {
        HStack(spacing: 8) {
            Text(model.tonePick == nil || model.showsToneLoupe ? "Drag to pick a tone" : "Drag the handle up or down")
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(.white)
            Button { model.isPickingTone = false } label: {
                Text("Done").fontWeight(.semibold).foregroundStyle(Theme.accent).touchTarget(layoutHeight: 28)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("tonePicker.done")
        }
        .font(.caption.weight(.medium))
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.leading, 12).padding(.trailing, 6)
        .background(.black.opacity(0.65), in: Capsule())
    }
}
