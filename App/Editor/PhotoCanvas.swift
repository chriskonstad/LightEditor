import EditorCore
import MetalKit
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Hosts the `MTKView` the preview renderer draws into.
struct MetalPreview {
    let renderer: PreviewRenderer
    var background = CanvasBackground.default

    /// Sets the renderer's background; a new photo brings a new renderer.
    @MainActor func configure(_ view: MTKView) {
        renderer.background = background.ciColor
        if view.delegate !== renderer { renderer.attach(to: view) }
    }
}

#if os(macOS)
extension MetalPreview: NSViewRepresentable {
    func makeNSView(context: Context) -> MTKView {
        let view = MTKView()
        configure(view)
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        configure(view)
    }
}
#else
extension MetalPreview: UIViewRepresentable {
    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.isUserInteractionEnabled = false
        configure(view)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        configure(view)
    }
}
#endif

/// The photo with its overlays: histogram, camera badge, compare toggle and the
/// crop overlay. In every mode the photo zooms and pans: two fingers (pinch, or
/// drag together), double-tap for 100%, one finger to pan where no tool takes it,
/// and on the Mac a trackpad pinch and two-finger scroll.
struct PhotoCanvas: View {
    @Bindable var model: EditorModel
    var showOverlays = true
    /// The histogram on the photo, where no inspector shows one (the stacked editor).
    /// The camera and decoder are under the title everywhere, so they never cover it.
    var showsHistogram = true
    @Environment(\.displayScale) private var displayScale
    @Environment(\.interfaceTheme) private var interfaceTheme
    @AppStorage(CanvasBackground.defaultsKey) private var storedBackground: String?
    @State private var panStart: CGPoint?

    private var background: CanvasBackground {
        CanvasBackground.resolved(storedRawValue: storedBackground, for: interfaceTheme)
    }
    @State private var pinchStart: (rect: CGRect, scale: Double)?
    @State private var twoFingers = false
    #if os(macOS)
    @State private var hovering = false
    @State private var scrollMonitor: Any?
    #endif
    @State private var zoomLabel: String?
    @State private var zoomLabelTask: Task<Void, Never>?
    @State private var compareHold: Task<Void, Never>?
    @State private var photoCompareHeld = false

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                background.color
                MetalPreview(renderer: model.renderer, background: background)
                    .opacity(model.isFailed ? 0 : 1)
                    .accessibilityLabel("Photo")
                    .accessibilityIdentifier("photoCanvas")
                    #if DEBUG
                    .accessibilityValue(model.canvasDebugValue)
                    #endif

                // Single-tap (full screen), double-tap (zoom) and long-press (before/after)
                // live directly over the photo and behind every interactive overlay so
                // handles, buttons and painting tools keep priority.
                photoTouchLayer

                if model.isCropping, model.phase == .ready {
                    if model.editingCorners {
                        CornersOverlay(model: model, viewSize: proxy.size)
                    } else if model.drawsLevelLine {
                        LevelLineOverlay(model: model, viewSize: proxy.size)
                    } else {
                        CropOverlay(model: model, viewSize: proxy.size)
                    }
                }

                if model.isEditingMasks, model.phase == .ready {
                    MaskCanvasOverlay(model: model, viewSize: proxy.size)
                        // "Before" shows the uncropped original, where the handles don't fit.
                        .opacity(model.compare ? 0 : 1)
                }

                if model.isRetouching, model.phase == .ready {
                    RetouchCanvasOverlay(model: model, viewSize: proxy.size)
                        .opacity(model.compare ? 0 : 1)
                }

                if model.picksTone {
                    TonePickerOverlay(model: model, viewSize: proxy.size)
                }

                if model.tab == .finish, model.phase == .ready, !model.isCropping, !model.isRetouching, !model.compare,
                   !model.showsSplit, !model.fullScreen, Finishing.watermark(model.recipe) != nil {
                    WatermarkOverlay(model: model, viewSize: proxy.size)
                }

                if showOverlays && !model.fullScreen && !model.isFailed {
                    overlays(in: proxy.size)
                }

                if model.showsSplit, model.phase == .ready {
                    SplitDivider(model: model, viewSize: proxy.size)
                }

                if let notice = model.historyNotice {
                    Label(notice, systemImage: notice.hasPrefix("Undo") ? "arrow.uturn.backward" : "arrow.uturn.forward")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.black.opacity(0.7), in: Capsule())
                        .foregroundStyle(Theme.textPrimary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                        .accessibilityIdentifier("historyNotice")
                }

                if let label = model.compare ? "Before" : model.hiddenLabel {
                    Text(label)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.black.opacity(0.55), in: Capsule())
                        .foregroundStyle(Theme.textPrimary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, 10)
                        .accessibilityIdentifier("beforeBadge")
                }

                if case .failed(let message) = model.phase {
                    background.color
                    failedView(message: message, minHeight: proxy.size.height)
                }
            }
            .contentShape(Rectangle())
            // Retouching and the mask brush paint with one finger and zoom with two
            // in their own canvas; elsewhere crop and mask handles take their
            // touches, and the rest of the photo pans and zooms.
            .gesture(panGesture(size: proxy.size), including: (paintsOnCanvas || model.isFailed) ? .subviews : .all)
            #if os(iOS)
            .gesture(twoFingerZoom)
            #else
            .simultaneousGesture(pinchGesture, including: paintsOnCanvas ? .subviews : .all)
            .onContinuousHover { phase in
                if case .active = phase { hovering = true } else { hovering = false }
            }
            .onAppear(perform: startScrollPanning)
            .onDisappear(perform: stopScrollPanning)
            #endif
            .onDisappear {
                if photoCompareHeld {
                    photoCompareHeld = false
                    model.compare = false
                }
            }
            .overlay(alignment: .center) {
                if let zoomLabel {
                    Text(zoomLabel)
                        .font(.headline.monospacedDigit())
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.black.opacity(0.6), in: Capsule())
                        .foregroundStyle(Theme.textPrimary)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                        .accessibilityIdentifier("zoomLabel")
                }
            }
            .animation(.easeOut(duration: 0.15), value: zoomLabel)
        }
        .clipped()
        // Crop's corner handles sit on the photo's corners, so at Fit they'd be half off
        // the screen (and under the iPhone's edge swipe); the inset keeps their whole
        // touch target on the canvas.
        .padding(model.isCropping ? Theme.minTouch / 2 : 0)
        .background(background.color)
    }

    @ViewBuilder
    private func failedView(message: String, minHeight: CGFloat) -> some View {
        let needsCard = interfaceTheme == .gray || background == .midGray || background == .lightGray || background == .white
        let retry = Button("Try Again") { model.retryOpen() }
            .buttonStyle(AccentButtonStyle())
            .accessibilityIdentifier("editor.retry")
        let compact = VStack(spacing: 10) {
            Label {
                Text("Couldn't open photo").foregroundStyle(Theme.textPrimary)
            } icon: {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.accent)
            }
            .font(.headline)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            retry
                .padding(.top, 2)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(maxWidth: needsCard ? 420 : .infinity)
        .background(needsCard ? AnyShapeStyle(Theme.panelRaised) : AnyShapeStyle(Color.clear), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(needsCard ? Theme.divider : Color.clear, lineWidth: 1))
        .padding(needsCard ? 12 : 0)

        ViewThatFits(in: .vertical) {
            ContentUnavailableView {
                Label {
                    Text("Couldn't open photo").foregroundStyle(Theme.textPrimary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.accent)
                }
            } description: {
                Text(message).foregroundStyle(Theme.textSecondary)
            } actions: {
                retry
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .background(needsCard ? AnyShapeStyle(Theme.panelRaised) : AnyShapeStyle(Color.clear), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(needsCard ? Theme.divider : Color.clear, lineWidth: 1))
            .padding(needsCard ? 16 : 0)
            .frame(maxWidth: needsCard ? 420 : .infinity)
            compact
            ScrollView {
                compact
                    .frame(maxWidth: .infinity, minHeight: minHeight)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    /// The histogram makes way for the tone picker's loupe, and for its handle when that's
    /// in the same corner.
    private func tonePickerCoversHistogram(in size: CGSize) -> Bool {
        if model.showsToneLoupe { return true }
        guard model.picksTone, let position = model.tonePick?.position else { return false }
        let frame = model.photoFrame(in: size)
        return frame.minX + position.x * frame.width > size.width - 140 && frame.minY + position.y * frame.height < 95
    }

    private func overlays(in size: CGSize) -> some View {
        ZStack {
            if showsHistogram {
                HistogramView(histogram: model.histogram)
                    .frame(width: 96, height: 48)
                    .padding(6)
                    .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
                    .opacity(tonePickerCoversHistogram(in: size) ? 0 : 1)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(10)
            }

            if model.app.remote.reconnecting, let host = model.app.remote.connectedHost {
                Label("Reconnecting to \(host) · edits are kept", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption2.weight(.medium))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.black.opacity(0.6), in: Capsule())
                    .foregroundStyle(Theme.textPrimary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(10)
                    .padding(.trailing, 118)
                    .accessibilityIdentifier("reconnectingBadge")
            }

            if model.picksTone {
                TonePickerBar(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(10)
                    .padding(.trailing, Theme.minTouch + 8)
            } else if model.drawsLevelLine {
                LevelLineBar(model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(10)
                    .padding(.trailing, Theme.minTouch + 8)
            }

            // Tap for the split before/after; press and hold to see the whole photo before.
            Image(systemName: "square.split.2x1")
                .font(.body.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .frame(width: Theme.minTouch, height: Theme.minTouch)
                .background(model.splitView || model.compare ? Theme.accent : .black.opacity(0.5), in: Circle())
                .foregroundStyle(model.splitView || model.compare ? Theme.onAccent : Theme.textPrimary)
                .contentShape(Circle())
                .gesture(compareGesture)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(8)
                .accessibilityElement()
                .accessibilityLabel("Before and after")
                .accessibilityHint("Shows a split before and after. Press and hold to see the whole photo before.")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { model.splitView.toggle() }
                .accessibilityIdentifier("compareToggle")
        }
    }

    /// Tap toggles the split; holding past 0.3 s shows the whole photo before until release.
    private var compareGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard compareHold == nil else { return }
                compareHold = Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    if !Task.isCancelled { model.compare = true }
                }
            }
            .onEnded { _ in
                compareHold?.cancel()
                compareHold = nil
                if model.compare { model.compare = false } else { model.splitView.toggle() }
            }
    }

    /// Retouch, the mask brush and the tone picker: their canvas takes every touch,
    /// painting with one finger and zooming with two itself (`CanvasInput`).
    private var paintsOnCanvas: Bool {
        #if os(iOS)
        if model.picksTone || model.drawsLevelLine { return true }
        #endif
        return model.isRetouching || model.maskToolPaints
    }

    private var allowsPhotoTapAndHold: Bool {
        model.phase == .ready && !model.isCropping && !model.isRetouching && !model.maskToolTakesTouches && !model.picksTone
    }

    private func toggleFullScreen() {
        guard allowsPhotoTapAndHold else { return }
        model.fullScreen.toggle()
    }

    private func setPhotoCompareHeld(_ held: Bool) {
        if held {
            guard allowsPhotoTapAndHold else { return }
            photoCompareHeld = true
            model.compare = true
        } else if photoCompareHeld {
            photoCompareHeld = false
            model.compare = false
        }
    }

    @ViewBuilder
    private var photoTouchLayer: some View {
        #if os(iOS)
        PhotoCanvasTouchLayer(
            allowsSingleTap: allowsPhotoTapAndHold,
            allowsDoubleTap: !model.isFailed && !model.isRetouching && !model.maskToolTakesTouches && !model.picksTone,
            allowsLongPress: allowsPhotoTapAndHold,
            onSingleTap: { toggleFullScreen() },
            onDoubleTap: { toggleZoom() },
            onLongPressChanged: { setPhotoCompareHeld($0) }
        )
        #else
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                TapGesture(count: 2).onEnded { toggleZoom() }
                    .exclusively(before: TapGesture(count: 1).onEnded { toggleFullScreen() })
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if hypot(drag.translation.width, drag.translation.height) > 4 {
                            compareHold?.cancel()
                            compareHold = nil
                            setPhotoCompareHeld(false)
                            return
                        }
                        guard allowsPhotoTapAndHold, compareHold == nil, !photoCompareHeld else { return }
                        compareHold = Task {
                            try? await Task.sleep(for: .milliseconds(350))
                            if !Task.isCancelled { setPhotoCompareHeld(true) }
                        }
                    }
                    .onEnded { _ in
                        compareHold?.cancel()
                        compareHold = nil
                        setPhotoCompareHeld(false)
                    }
            )
        #endif
    }

    private func toggleZoom() {
        // Retouching, the tone picker and the brush, object and color masks use taps themselves.
        guard !model.isRetouching, !model.maskToolTakesTouches, !model.picksTone else { return }
        if case .fit = model.zoom { model.zoom = .actual(scale: 1) } else { model.zoom = .fit }
        showZoomLabel()
    }

    /// Shows the zoom percentage while zooming and briefly after.
    private func showZoomLabel() {
        let percent = Int((model.zoomScale(drawableSize: model.renderer.lastDrawableSize) * 100).rounded())
        zoomLabel = model.zoom == .fit ? "Fit · \(percent)%" : "\(percent)%"
        zoomLabelTask?.cancel()
        zoomLabelTask = Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            zoomLabel = nil
        }
    }

    /// Pinch to any zoom between Fit and 800%, anchored under the fingers.
    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                guard !paintsOnCanvas else { return }
                let drawable = model.renderer.lastDrawableSize
                if pinchStart == nil {
                    pinchStart = (model.renderer.imageRect(in: drawable), model.zoomScale(drawableSize: drawable))
                }
                guard let start = pinchStart else { return }
                let anchor = CGPoint(x: value.startLocation.x * displayScale, y: value.startLocation.y * displayScale)
                model.zoom(to: start.scale * value.magnification, anchor: anchor, from: start.rect, startScale: start.scale, drawableSize: drawable)
                showZoomLabel()
            }
            .onEnded { _ in pinchStart = nil }
    }

    #if os(iOS)
    private var twoFingerZoom: TwoFingerZoom {
        TwoFingerZoom(
            began: { center in
                guard !paintsOnCanvas else { return }
                setPhotoCompareHeld(false)
                twoFingers = true
                panStart = nil
                model.beginCanvasZoom(at: center, displayScale: displayScale)
            },
            changed: { scale, center in
                guard twoFingers else { return }
                model.changeCanvasZoom(scale: scale, center: center, displayScale: displayScale)
                showZoomLabel()
            },
            ended: {
                guard twoFingers else { return }
                twoFingers = false
                model.endCanvasZoom()
            }
        )
    }
    #else
    /// Two-finger scrolling on a trackpad (or a scroll wheel) pans a zoomed photo.
    private func startScrollPanning() {
        guard scrollMonitor == nil else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            // Precise deltas are points; a wheel's are lines.
            let step: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
            let delta = CGSize(width: event.scrollingDeltaX * step, height: event.scrollingDeltaY * step)
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard hovering, case .actual = model.zoom else { return false }
                model.pan = CGPoint(x: model.pan.x + delta.width * displayScale, y: model.pan.y + delta.height * displayScale)
                return true
            }
            return handled ? nil : event
        }
    }

    private func stopScrollPanning() {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
    }
    #endif

    private func panGesture(size: CGSize) -> some Gesture {
        DragGesture()
            .onChanged { drag in
                guard case .actual = model.zoom, pinchStart == nil, !twoFingers, !photoCompareHeld else { return }
                let start = panStart ?? model.pan
                if panStart == nil { panStart = start }
                model.pan = CGPoint(x: start.x + drag.translation.width * displayScale, y: start.y + drag.translation.height * displayScale)
            }
            .onEnded { _ in panStart = nil }
    }
}

#if os(iOS)
/// Single-tap (full screen), double-tap (Fit / 100%) and long-press (before/after)
/// on the bare photo, working with both fingers and Apple Pencil without fighting
/// two-finger pinch or child handle overlays.
private struct PhotoCanvasTouchLayer: UIViewRepresentable {
    var allowsSingleTap: Bool
    var allowsDoubleTap: Bool
    var allowsLongPress: Bool
    var onSingleTap: () -> Void
    var onDoubleTap: () -> Void
    var onLongPressChanged: (Bool) -> Void

    func makeUIView(context: Context) -> TouchView {
        let view = TouchView()
        view.backgroundColor = .clear
        apply(to: view)
        return view
    }

    func updateUIView(_ view: TouchView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: TouchView) {
        view.allowsSingleTap = allowsSingleTap
        view.allowsDoubleTap = allowsDoubleTap
        view.allowsLongPress = allowsLongPress
        view.onSingleTap = onSingleTap
        view.onDoubleTap = onDoubleTap
        view.onLongPressChanged = onLongPressChanged
    }

    final class TouchView: UIView, UIGestureRecognizerDelegate {
        var allowsSingleTap = true
        var allowsDoubleTap = true
        var allowsLongPress = true
        var onSingleTap: (() -> Void)?
        var onDoubleTap: (() -> Void)?
        var onLongPressChanged: ((Bool) -> Void)?

        private weak var singleTap: UITapGestureRecognizer?
        private weak var doubleTap: UITapGestureRecognizer?
        private weak var longPress: UILongPressGestureRecognizer?
        private var holding = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap))
            doubleTap.numberOfTapsRequired = 2
            doubleTap.numberOfTouchesRequired = 1
            doubleTap.delegate = self
            addGestureRecognizer(doubleTap)
            self.doubleTap = doubleTap

            let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap))
            singleTap.numberOfTapsRequired = 1
            singleTap.numberOfTouchesRequired = 1
            singleTap.require(toFail: doubleTap)
            singleTap.delegate = self
            addGestureRecognizer(singleTap)
            self.singleTap = singleTap

            let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress))
            longPress.minimumPressDuration = 0.35
            longPress.allowableMovement = 10
            longPress.numberOfTouchesRequired = 1
            longPress.delegate = self
            addGestureRecognizer(longPress)
            self.longPress = longPress
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        @objc private func handleSingleTap() {
            onSingleTap?()
        }

        @objc private func handleDoubleTap() {
            onDoubleTap?()
        }

        @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began:
                holding = true
                onLongPressChanged?(true)
            case .ended, .cancelled, .failed:
                if holding {
                    holding = false
                    onLongPressChanged?(false)
                }
            default:
                break
            }
        }

        override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            if recognizer === singleTap { return allowsSingleTap }
            if recognizer === doubleTap { return allowsDoubleTap }
            if recognizer === longPress { return allowsLongPress }
            return true
        }
    }
}
#endif

/// Crop rectangle with corner handles over the straightened, uncropped frame.
/// Zoomed in, it follows the photo, and drags move it by finer steps.
struct CropOverlay: View {
    let model: EditorModel
    let viewSize: CGSize
    @State private var startRect: NormalizedRect?

    /// The image's rect in view points, following zoom and pan.
    private var frame: CGRect { model.photoFrame(in: viewSize) }

    var body: some View {
        let frame = self.frame
        let rect = model.crop.rect
        let crop = CGRect(x: frame.minX + rect.x * frame.width, y: frame.minY + rect.y * frame.height, width: rect.width * frame.width, height: rect.height * frame.height)
        ZStack {
            // Dim everything outside the crop with four bands.
            Path { path in
                path.addRect(CGRect(x: 0, y: 0, width: viewSize.width, height: crop.minY))
                path.addRect(CGRect(x: 0, y: crop.maxY, width: viewSize.width, height: viewSize.height - crop.maxY))
                path.addRect(CGRect(x: 0, y: crop.minY, width: crop.minX, height: crop.height))
                path.addRect(CGRect(x: crop.maxX, y: crop.minY, width: viewSize.width - crop.maxX, height: crop.height))
            }
            .fill(.black.opacity(0.6))
            .allowsHitTesting(false)

            // A fine square grid for leveling against, with the thirds on top.
            Path { path in
                let step = max(min(crop.width, crop.height) / 8, 12)
                var x = crop.minX + step
                while x < crop.maxX - 1 {
                    path.move(to: CGPoint(x: x, y: crop.minY)); path.addLine(to: CGPoint(x: x, y: crop.maxY))
                    x += step
                }
                var y = crop.minY + step
                while y < crop.maxY - 1 {
                    path.move(to: CGPoint(x: crop.minX, y: y)); path.addLine(to: CGPoint(x: crop.maxX, y: y))
                    y += step
                }
            }
            .stroke(.white.opacity(0.16), lineWidth: 0.5)
            .allowsHitTesting(false)

            Path { path in
                for i in 1..<3 {
                    let fx = crop.minX + crop.width * CGFloat(i) / 3, fy = crop.minY + crop.height * CGFloat(i) / 3
                    path.move(to: CGPoint(x: fx, y: crop.minY)); path.addLine(to: CGPoint(x: fx, y: crop.maxY))
                    path.move(to: CGPoint(x: crop.minX, y: fy)); path.addLine(to: CGPoint(x: crop.maxX, y: fy))
                }
            }
            .stroke(.white.opacity(0.45), lineWidth: 0.75)
            .allowsHitTesting(false)

            Rectangle()
                .strokeBorder(.white, lineWidth: 1.5)
                .frame(width: crop.width, height: crop.height)
                .position(x: crop.midX, y: crop.midY)
                .contentShape(Rectangle())
                .gesture(drag(frame: frame) { start, dx, dy in CropMath.move(start, dx: dx, dy: dy) })
                .accessibilityIdentifier("cropRect")

            ForEach(Corner.allCases, id: \.self) { corner in
                Circle()
                    .fill(.white)
                    .frame(width: 18, height: 18)
                    .frame(width: Theme.minTouch, height: Theme.minTouch)
                    .contentShape(Rectangle())
                    .position(corner.point(in: crop))
                    .gesture(drag(frame: frame) { start, dx, dy in resize(start, corner: corner, dx: dx, dy: dy) })
                    .accessibilityIdentifier("cropHandle.\(corner)")
            }
        }
    }

    typealias Corner = CropMath.Corner


    private func drag(frame: CGRect, update: @escaping (NormalizedRect, Double, Double) -> NormalizedRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                let start = startRect ?? model.crop.rect
                if startRect == nil { startRect = start }
                var geometry = model.crop
                let rect = update(start, drag.translation.width / frame.width, drag.translation.height / frame.height)
                // Cropping keeps the ratio shown: Original for a photo not cropped yet.
                if rect != geometry.rect { geometry.aspect = model.effectiveCropAspect }
                geometry.rect = rect
                model.setCropLive(geometry)
            }
            .onEnded { _ in
                startRect = nil
                model.commitCrop()
            }
    }

    private func resize(_ start: NormalizedRect, corner: Corner, dx: Double, dy: Double) -> NormalizedRect {
        CropMath.resize(start, dragging: corner, dx: dx, dy: dy, aspect: model.effectiveCropAspect?.value, frameAspect: model.frameAspect)
    }
}

/// The draggable before/after divider for split view. It sits at a fraction of
/// the view's width, so it stays put while the photo zooms and pans under it.
struct SplitDivider: View {
    let model: EditorModel
    let viewSize: CGSize

    /// The photo's on-screen rect at Fit; zoomed in, the photo fills the view.
    private var photoRect: CGRect {
        let size = model.displayedImageSize
        guard case .fit = model.zoom, size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: viewSize) }
        let scale = min(viewSize.width / size.width, viewSize.height / size.height)
        return CGRect(
            x: (viewSize.width - size.width * scale) / 2, y: (viewSize.height - size.height * scale) / 2,
            width: size.width * scale, height: size.height * scale
        )
    }

    var body: some View {
        let rect = photoRect
        let x = viewSize.width * model.splitPosition
        ZStack {
            Rectangle()
                .fill(.white)
                .allowsHitTesting(false)
                .frame(width: 2, height: rect.height)
                .shadow(color: .black.opacity(0.5), radius: 2)
                .position(x: x, y: rect.midY)
            Image(systemName: "chevron.left.chevron.right")
                .font(.caption.weight(.bold))
                .frame(width: 34, height: 34)
                .background(.white, in: Circle())
                .foregroundStyle(.black)
                .shadow(radius: 3)
                .position(x: x, y: rect.midY)
            label("Before").position(x: max(rect.minX, 0) + 36, y: max(rect.minY, 0) + 16)
            label("After").position(x: min(rect.maxX, viewSize.width) - 32, y: max(rect.minY, 0) + 16)
            // Only a strip around the line takes touches, so the rest of the
            // photo still pans, pinches and double-taps to zoom.
            Color.clear
                .frame(width: Theme.minTouch, height: rect.height)
                .contentShape(Rectangle())
                .position(x: x, y: rect.midY)
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("splitDivider")).onChanged { drag in
                        model.splitPosition = clamped(drag.location.x / viewSize.width, in: rect)
                    }
                )
        }
        .coordinateSpace(name: "splitDivider")
        .accessibilityElement()
        .accessibilityLabel("Before and after divider")
        .accessibilityValue("\(Int(model.splitPosition * 100)) percent")
        .accessibilityAdjustableAction { direction in
            model.splitPosition = clamped(model.splitPosition + (direction == .increment ? 0.05 : -0.05), in: rect)
        }
        .accessibilityIdentifier("splitDivider")
    }

    /// Keeps the divider on the photo.
    private func clamped(_ fraction: Double, in rect: CGRect) -> Double {
        let low = max(rect.minX / viewSize.width, 0) + 0.02, high = min(rect.maxX / viewSize.width, 1) - 0.02
        return min(max(fraction, low), high)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(.black.opacity(0.55), in: Capsule())
            .foregroundStyle(Theme.textPrimary)
    }
}
