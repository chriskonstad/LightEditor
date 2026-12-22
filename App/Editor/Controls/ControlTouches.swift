import SwiftUI
#if os(iOS)
import UIKit
import UIKit.UIGestureRecognizerSubclass
#else
import AppKit
#endif

/// Touch callbacks shared by the fine slider, the color wheels and the tone curve.
struct ControlTouchHandlers {
    /// A drag started at a point in the control's coordinates.
    var began: (CGPoint) -> Void
    /// The drag moved. `fine` is true while a modifier asks for fine steps (Option on the Mac).
    var moved: (CGPoint, _ fine: Bool) -> Void
    var ended: () -> Void
    /// Press and hold without moving: true on hold, false on release. Not called for
    /// `.handles`, where a hold starts a drag.
    var hold: (Bool) -> Void = { _ in }
    var doubleTap: (CGPoint) -> Void
    /// A single tap, once it's clear it isn't a double-tap. Color wheels use it to open.
    var tap: ((CGPoint) -> Void)? = nil
}

enum ControlTouchShape {
    /// Only horizontal drags start an adjustment; vertical swipes scroll the panel.
    case horizontalSlider
    /// Drags in any direction adjust (color wheels); the panel doesn't scroll from here.
    case freeform
    /// Small handles on a larger surface (the tone curve). A drag that starts on a
    /// handle, or after a press and hold anywhere, adjusts in any direction; any other
    /// swipe scrolls the panel. The closure says whether a point is on a handle. A mouse
    /// has no swipes to tell apart, so on the Mac every drag adjusts.
    case handles((CGPoint) -> Bool)

    fileprivate var isHorizontal: Bool {
        if case .horizontalSlider = self { true } else { false }
    }

    fileprivate var isHandles: Bool {
        if case .handles = self { true } else { false }
    }
}

extension View {
    /// Adds drag, hold and double-tap handling that cooperates with scroll views.
    func controlTouches(_ shape: ControlTouchShape, _ handlers: ControlTouchHandlers) -> some View {
        #if os(iOS)
        overlay(TouchLayer(shape: shape, handlers: handlers))
        #else
        modifier(MacControlTouches(shape: shape, handlers: handlers))
        #endif
    }
}

#if os(iOS)
/// UIKit recognizers, because SwiftUI's DragGesture inside a ScrollView either
/// blocks scrolling or scrolls along with the drag.
private struct TouchLayer: UIViewRepresentable {
    let shape: ControlTouchShape
    let handlers: ControlTouchHandlers

    func makeUIView(context: Context) -> TouchView {
        let view = TouchView()
        view.backgroundColor = .clear
        view.shape = shape
        view.handlers = handlers
        return view
    }

    func updateUIView(_ view: TouchView, context: Context) {
        view.shape = shape
        view.handlers = handlers
    }

    final class TouchView: UIView, UIGestureRecognizerDelegate {
        var shape: ControlTouchShape = .horizontalSlider {
            didSet { pan?.horizontalOnly = shape.isHorizontal }
        }
        var handlers: ControlTouchHandlers?
        private weak var pan: DirectionalPan?
        /// Anchored on pan begin so any vertical layout shift of an ancestor cannot
        /// falsely push `point.y` off-track into fine precision mode.
        private var panOrigin: CGPoint?

        override init(frame: CGRect) {
            super.init(frame: frame)
            let pan = DirectionalPan(target: self, action: #selector(handlePan))
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            addGestureRecognizer(pan)
            self.pan = pan

            let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleHold))
            hold.minimumPressDuration = 0.4
            hold.allowableMovement = 8
            hold.delegate = self
            addGestureRecognizer(hold)

            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
            doubleTap.numberOfTapsRequired = 2
            doubleTap.delegate = self
            addGestureRecognizer(doubleTap)
            self.doubleTap = doubleTap

            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
            tap.require(toFail: doubleTap)
            tap.delegate = self
            addGestureRecognizer(tap)
            self.tap = tap
        }

        private weak var tap: UITapGestureRecognizer?
        private weak var doubleTap: UITapGestureRecognizer?

        required init?(coder: NSCoder) { fatalError("not used") }

        @objc private func handlePan(_ pan: DirectionalPan) {
            if shape.isHandles {
                // From where the finger came down, not where the pan was recognized about
                // 10 pt later: that can already be off the handle it grabbed.
                let location = pan.location(in: self)
                switch pan.state {
                case .began:
                    handlers?.began(pan.start ?? location)
                    handlers?.moved(location, false)
                case .changed: handlers?.moved(location, false)
                case .ended, .cancelled, .failed: handlers?.ended()
                default: break
                }
                return
            }
            let translation = pan.translation(in: self)
            switch pan.state {
            case .began:
                let location = pan.location(in: self)
                let origin = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
                panOrigin = origin
                handlers?.began(origin)
                handlers?.moved(CGPoint(x: origin.x + translation.x, y: origin.y + translation.y), false)
            case .changed:
                let origin = panOrigin ?? CGPoint(x: pan.location(in: self).x - translation.x, y: pan.location(in: self).y - translation.y)
                handlers?.moved(CGPoint(x: origin.x + translation.x, y: origin.y + translation.y), false)
            case .ended, .cancelled, .failed:
                panOrigin = nil
                handlers?.ended()
            default:
                break
            }
        }

        @objc private func handleHold(_ hold: UILongPressGestureRecognizer) {
            if shape.isHandles {
                // The hold becomes the drag: it has already won over the scroll view.
                switch hold.state {
                case .began: handlers?.began(hold.location(in: self))
                case .changed: handlers?.moved(hold.location(in: self), false)
                case .ended, .cancelled, .failed: handlers?.ended()
                default: break
                }
                return
            }
            switch hold.state {
            case .began: handlers?.hold(true)
            case .ended, .cancelled, .failed: handlers?.hold(false)
            default: break
            }
        }

        @objc private func handleDoubleTap(_ doubleTap: UITapGestureRecognizer) {
            handlers?.doubleTap(doubleTap.location(in: self))
        }

        @objc private func handleTap(_ tap: UITapGestureRecognizer) {
            handlers?.tap?(tap.location(in: self))
        }

        /// With `.handles`, a touch elsewhere never reaches the pan, so the scroll view
        /// doesn't wait for it, nor the double-tap, so a single tap there acts at once.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard case .handles(let isHandle) = shape, recognizer === pan || recognizer === doubleTap else { return true }
            return isHandle(touch.location(in: self))
        }

        override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            // Without a tap handler, don't hold up taps meant for views underneath.
            if recognizer === tap { return handlers?.tap != nil }
            guard shape.isHandles || (recognizer is UIPanGestureRecognizer && shape.isHorizontal) else { return true }
            // A touch that stops a scrolling panel shouldn't change a value.
            if let scrollView = enclosingScrollView, scrollView.isDecelerating || scrollView.isDragging { return false }
            return true
        }

        private var enclosingScrollView: UIScrollView? {
            var view = superview
            while let current = view {
                if let scrollView = current as? UIScrollView { return scrollView }
                view = current.superview
            }
            return nil
        }

        /// Wheels and handles win over the enclosing scroll view; sliders let it have vertical swipes.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            recognizer === pan && !shape.isHorizontal && other.view is UIScrollView
        }
    }
}
/// A pan that waits until the finger has clearly moved, then claims only
/// horizontal drags. Anything else fails at once, so the enclosing scroll view
/// scrolls even when the swipe starts on a slider.
private final class DirectionalPan: UIPanGestureRecognizer {
    var horizontalOnly = true
    /// How far the finger moves before the direction is decided, in points.
    static let decisionDistance: CGFloat = 10
    /// Horizontal must beat vertical by this factor (about 27° from horizontal).
    static let horizontalBias: CGFloat = 2
    /// Where the finger came down.
    private(set) var start: CGPoint?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if start == nil { start = touches.first?.location(in: view) }
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if horizontalOnly, state == .possible, let start, let point = touches.first?.location(in: view) {
            let dx = abs(point.x - start.x), dy = abs(point.y - start.y)
            // Undecided: hold back so the pan can't begin on a slightly sideways start.
            guard hypot(dx, dy) >= Self.decisionDistance else { return }
            guard dx > dy * Self.horizontalBias else {
                state = .failed
                return
            }
        }
        super.touchesMoved(touches, with: event)
    }

    override func reset() {
        super.reset()
        start = nil
    }
}
#else
/// Mouse handling: drag to adjust (hold Option for fine steps), press and hold
/// without moving to preview, double-click to reset.
private struct MacControlTouches: ViewModifier {
    let shape: ControlTouchShape
    let handlers: ControlTouchHandlers
    @State private var start: CGPoint?
    @State private var dragging = false
    @State private var holding = false
    @State private var holdTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if start == nil {
                            start = drag.startLocation
                            // Handles have no hold preview: a drag after a pause still drags.
                            if !shape.isHandles {
                                holdTask = Task { @MainActor in
                                    try? await Task.sleep(for: .milliseconds(400))
                                    guard !Task.isCancelled, !dragging else { return }
                                    holding = true
                                    handlers.hold(true)
                                }
                            }
                        }
                        let moved = hypot(drag.translation.width, drag.translation.height)
                        if !dragging && !holding && moved > 3 {
                            dragging = true
                            holdTask?.cancel()
                            handlers.began(drag.startLocation)
                        }
                        if dragging {
                            handlers.moved(drag.location, NSEvent.modifierFlags.contains(.option))
                        }
                    }
                    .onEnded { _ in
                        holdTask?.cancel()
                        if holding { handlers.hold(false) }
                        if dragging { handlers.ended() }
                        start = nil
                        dragging = false
                        holding = false
                    }
            )
            .simultaneousGesture(
                SpatialTapGesture(count: 2).onEnded { handlers.doubleTap($0.location) }
                    .exclusively(before: SpatialTapGesture(count: 1).onEnded { handlers.tap?($0.location) })
            )
    }
}
#endif
