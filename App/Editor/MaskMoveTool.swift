import EditorCore
import SwiftUI

/// The move box for a brush, AI or object part (issue #9): a dashed frame around what
/// the part selects. Drag inside it, or its middle handle, to move the part; drag the
/// corner handle to resize and turn it at once (it snaps to right angles); drag the
/// right or bottom edge's handle to stretch it along that side.
///
/// Gestures are measured on the original, through `PhotoProjection`, so they follow
/// the finger however the photo is cropped, straightened, turned or zoomed.
struct MaskMoveTool: View {
    let model: EditorModel
    let viewSize: CGSize

    private struct DragStart {
        /// The part's transform, pivoting about the box's middle.
        var transform: MaskTransform
        /// Where the finger was on the original, from the box's middle, in pixel proportions.
        var finger: CGVector
    }

    private enum Grip { case move, resize, stretchWidth, stretchHeight }

    @State private var start: DragStart?
    @State private var snapped = false

    var body: some View {
        if let component = model.selectedComponent, let bounds = model.selectedPartBounds {
            let photo = model.photoProjection(in: viewSize)
            let aspect = model.originalAspect
            let middle = NormalizedPoint(x: bounds.x + bounds.width / 2, y: bounds.y + bounds.height / 2)
            // Turning and resizing go about the middle of what's selected.
            let transform = (component.transform ?? MaskTransform(pivot: middle)).repivoted(to: middle, aspect: aspect)
            let box = Box(bounds: bounds, transform: transform, aspect: aspect)
            let outline = Path(photo.path(box.outline, closed: true))
            ZStack {
                outline
                    .stroke(.white, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .shadow(color: .black.opacity(0.6), radius: 1)
                    .clipShape(Rectangle().path(in: photo.frame))
                    .allowsHitTesting(false)
                Color.clear
                    .contentShape(outline)
                    .gesture(drag(.move, transform, photo, minimumDistance: 2))
                    .accessibilityElement()
                    .accessibilityLabel("Move \(component.shape.displayName.lowercased())")
                    .accessibilityIdentifier("mask.move.box")
                knob(at: box.point(0.5, 0.5), photo: photo, id: "center", icon: "arrow.up.and.down.and.arrow.left.and.right", size: 26,
                     label: "Move", gesture: drag(.move, transform, photo))
                knob(at: box.point(1, 0.5), photo: photo, id: "width", size: 16,
                     label: "Stretch width", gesture: drag(.stretchWidth, transform, photo))
                knob(at: box.point(0.5, 1), photo: photo, id: "height", size: 16,
                     label: "Stretch height", gesture: drag(.stretchHeight, transform, photo))
                knob(at: box.point(1, 1), photo: photo, id: "corner", icon: "arrow.up.left.and.arrow.down.right", size: 24,
                     label: "Resize and rotate", gesture: drag(.resize, transform, photo))
            }
            .frame(width: viewSize.width, height: viewSize.height)
            .sensoryFeedback(.alignment, trigger: snapped) { _, new in new }
        }
    }

    /// The part's box on the original, after its transform.
    private struct Box {
        var bounds: NormalizedRect
        var transform: MaskTransform
        var aspect: Double

        /// A point of the box; (0, 0) is its top left before turning.
        func point(_ x: Double, _ y: Double) -> NormalizedPoint {
            transform.apply(NormalizedPoint(x: bounds.x + x * bounds.width, y: bounds.y + y * bounds.height), aspect: aspect)
        }

        /// Its edges, in short steps, so lens distortion bends them as it bends the photo.
        var outline: [NormalizedPoint] {
            let steps = 8
            let corners = [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0), (0.0, 0.0)]
            return zip(corners, corners.dropFirst()).flatMap { from, to in
                (0..<steps).map { step in
                    let t = Double(step) / Double(steps)
                    return point(from.0 + (to.0 - from.0) * t, from.1 + (to.1 - from.1) * t)
                }
            }
        }
    }

    private func knob(at point: NormalizedPoint, photo: PhotoProjection, id: String, icon: String? = nil, size: CGFloat,
                      label: String, gesture: some Gesture) -> some View {
        let place = photo.viewPoint(point).map { model.reachable($0, in: viewSize) }
        return Circle()
            .fill(.white)
            .overlay {
                if let icon { Image(systemName: icon).font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(.black) }
            }
            .overlay(Circle().strokeBorder(Theme.ground, lineWidth: 1.5))
            .shadow(radius: 2)
            .frame(width: size, height: size)
            .frame(width: Theme.minTouch, height: Theme.minTouch)
            .contentShape(Rectangle())
            .position(place ?? .zero)
            .opacity(place == nil ? 0 : 1)
            .allowsHitTesting(place != nil)
            .gesture(gesture)
            .accessibilityLabel(label)
            .accessibilityIdentifier("mask.move.\(id)")
    }

    // MARK: Dragging

    private func drag(_ grip: Grip, _ transform: MaskTransform, _ photo: PhotoProjection, minimumDistance: CGFloat = 0) -> some Gesture {
        DragGesture(minimumDistance: minimumDistance)
            .onChanged { value in
                if start == nil {
                    start = DragStart(transform: transform, finger: offset(of: value.startLocation, from: transform.center, photo) ?? CGVector())
                }
                guard let start, let updated = self.updated(grip, start, translation: value.translation, location: value.location, photo) else { return }
                model.setSelectedTransform(updated)
            }
            .onEnded { _ in
                guard start != nil else { return }
                start = nil
                snapped = false
                guard let name = model.selectedMask?.name else { return }
                let what = switch grip {
                case .move: "move"
                case .resize: "resize"
                case .stretchWidth, .stretchHeight: "stretch"
                }
                model.pushHistory(label: "\(name): \(what)")
            }
    }

    private func updated(_ grip: Grip, _ start: DragStart, translation: CGSize, location: CGPoint, _ photo: PhotoProjection) -> MaskTransform? {
        var transform = start.transform
        if grip == .move {
            guard let to = photo.moved(start.transform.center, by: translation) else { return nil }
            transform.center = NormalizedPoint(x: min(max(to.x, -0.5), 1.5), y: min(max(to.y, -0.5), 1.5))
            return transform
        }
        guard let finger = offset(of: location, from: start.transform.center, photo) else { return nil }
        let range = MaskTransform.scaleRange
        func clamped(_ scale: Double) -> Double { min(max(scale, range.lowerBound), range.upperBound) }
        switch grip {
        case .resize:
            let from = hypot(start.finger.dx, start.finger.dy), to = hypot(finger.dx, finger.dy)
            guard from > 1e-6 else { return nil }
            let ratio = to / from
            transform.scaleX = clamped(start.transform.scaleX * ratio)
            transform.scaleY = clamped(start.transform.scaleY * ratio)
            // Top-down angles grow clockwise; the transform's grow counterclockwise.
            let turned = (atan2(finger.dy, finger.dx) - atan2(start.finger.dy, start.finger.dx)) * 180 / .pi
            transform.angle = snappedAngle(start.transform.angle - turned)
        case .stretchWidth, .stretchHeight:
            // How far along the part's own axis the finger is, then and now.
            let radians = -start.transform.angle * .pi / 180
            let axis = grip == .stretchWidth ? CGVector(dx: cos(radians), dy: sin(radians)) : CGVector(dx: -sin(radians), dy: cos(radians))
            let from = start.finger.dx * axis.dx + start.finger.dy * axis.dy
            let to = finger.dx * axis.dx + finger.dy * axis.dy
            guard from > 1e-6 else { return nil }
            if grip == .stretchWidth {
                transform.scaleX = clamped(start.transform.scaleX * to / from)
            } else {
                transform.scaleY = clamped(start.transform.scaleY * to / from)
            }
        case .move:
            break
        }
        return transform
    }

    /// From a point of the original to where the finger is, in the original's pixel
    /// proportions (both axes in units of its height), so angles and lengths are true.
    private func offset(of location: CGPoint, from center: NormalizedPoint, _ photo: PhotoProjection) -> CGVector? {
        guard let point = photo.original(location) else { return nil }
        return CGVector(dx: (point.x - center.x) * model.originalAspect, dy: point.y - center.y)
    }

    /// Kept in -180...180, and snapped to right angles within 4°.
    private func snappedAngle(_ degrees: Double) -> Double {
        var angle = degrees.truncatingRemainder(dividingBy: 360)
        if angle > 180 { angle -= 360 }
        if angle < -180 { angle += 360 }
        let right = (angle / 90).rounded() * 90
        let snap = abs(angle - right) < 4
        snapped = snap
        return snap ? (right == -180 ? 180 : right) : angle
    }
}
