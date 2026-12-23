import EditorCore
import SwiftUI

/// Tools shown while retouching: Remove, Heal or Clone, brush size and the selected spot.
struct RetouchTools: View {
    @Bindable var model: EditorModel
    var onDone: () -> Void
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    @AppStorage(DiffusionTerms.defaultsKey) private var diffusionAccepted = false
    /// The engine choice waiting for the diffusion license to be accepted.
    @State private var pendingDiffusion: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Tool", selection: $model.retouchKind) {
                ForEach(RetouchSpot.Kind.allCases) { kind in
                    Label(kind.displayName, systemImage: kind.systemImage).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("retouch.tool")
            Text(hint)
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Brush size").foregroundStyle(Theme.textPrimary)
                    Spacer()
                    Text("\(Int((model.retouchBrushSize * 1000).rounded()))").valueStyle()
                }
                .font(.subheadline)
                FineSlider(
                    position: (model.retouchBrushSize - 0.005) / 0.145,
                    onChange: { model.retouchBrushSize = 0.005 + $0 * 0.145 },
                    onReset: { model.retouchBrushSize = 0.03 }
                )
                .accessibilityLabel("Brush size")
            }

            if model.retouchKind == .remove, model.selectedSpot?.kind != .remove {
                engineMenu(title: "New removals", selection: model.removeEngine) { model.removeEngine = $0 }
            }

            if let spot = model.selectedSpot {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        Image(systemName: spot.kind.systemImage)
                        Picker("Spot", selection: Binding(get: { spot.kind }, set: { model.setSpotKind(spot.id, $0) })) {
                            ForEach(RetouchSpot.Kind.allCases) { Text($0.displayName).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Spacer()
                        Button("Delete", systemImage: "trash", role: .destructive) { model.deleteSpot(spot.id) }
                            .labelStyle(.iconOnly)
                            .themedDestructive(compact: true)
                            .accessibilityIdentifier("retouch.delete")
                    }
                    if spot.kind == .remove {
                        let engine = engineMenu(title: "Filled with", selection: spot.engine) { model.setSpotEngine(spot.id, $0) }
                        if spot.engine == .diffusion {
                            let tryAnother = Button("Try another", systemImage: "arrow.trianglehead.2.clockwise") { model.tryAnotherFill(spot.id) }
                                .font(.subheadline)
                                .disabled(model.inpainting.contains(spot.id))
                                .accessibilityIdentifier("retouch.tryAnother")
                            ViewThatFits(in: .horizontal) {
                                HStack { engine.fixedSize(); Spacer(minLength: 4); tryAnother.fixedSize() }
                                VStack(alignment: .leading, spacing: 4) { engine; tryAnother }
                            }
                        } else {
                            engine
                        }
                    }
                    if let status = model.spotStatus(spot) {
                        HStack(spacing: 6) {
                            if model.inpainting.contains(spot.id) { ProgressView().controlSize(.small) }
                            Text(status).font(.caption).foregroundStyle(Theme.textSecondary).lineLimit(2)
                        }
                        .accessibilityIdentifier("retouch.status")
                    }
                }
                .font(.subheadline)
            }

            let showSpots = Toggle("Show spots", isOn: $model.showSpots)
                .themedToggleButton()
                .font(.subheadline)
            let spotCount = Text("\(model.retouches.count) spot\(model.retouches.count == 1 ? "" : "s")")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
            let clearAll = Button("Clear all") { model.clearRetouches() }
                .disabled(model.retouches.isEmpty)
            let done = Button("Done", action: onDone)
                .buttonStyle(AccentButtonStyle())
                .accessibilityIdentifier("retouch.done")
            ViewThatFits(in: .horizontal) {
                HStack {
                    showSpots.fixedSize()
                    spotCount.fixedSize()
                    Spacer(minLength: 4)
                    clearAll.fixedSize()
                    done.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack { showSpots; spotCount; Spacer(minLength: 0) }
                    HStack { clearAll; Spacer(minLength: 8); done }
                }
            }
        }
        .sheet(isPresented: Binding(get: { pendingDiffusion != nil }, set: { if !$0 { pendingDiffusion = nil } })) {
            DiffusionTermsSheet { pendingDiffusion?() }
        }
    }

    /// iPhone landscape: the engine's caption sits above its menu, so the row fits the
    /// narrow tools column.
    private var stacksEngineCaption: Bool {
        #if os(iOS)
        verticalSizeClass == .compact
        #else
        false
        #endif
    }

    /// Picks how Remove fills: LaMa at full resolution, fast LaMa, or diffusion.
    @ViewBuilder
    private func engineMenu(title: String?, selection: RemoveEngine, set: @escaping (RemoveEngine) -> Void) -> some View {
        let stacked = stacksEngineCaption && title != nil
        let menu = Menu {
            ForEach(RemoveEngine.allCases) { engine in
                let available = engine != .diffusion || DiffusionInpainter.shared.isAvailable
                Button {
                    if engine == .diffusion && !diffusionAccepted {
                        pendingDiffusion = { set(engine) }
                    } else {
                        set(engine)
                    }
                } label: {
                    if engine == selection {
                        Label(engine.displayName, systemImage: "checkmark")
                    } else {
                        Text(engine.displayName)
                    }
                    Text(available ? engine.detail : "Not in this build yet.")
                }
                .disabled(!available)
            }
        } label: {
            HStack(spacing: 4) {
                if !stacked, let title { Text(title + ":").foregroundStyle(Theme.textSecondary) }
                Text(selection.displayName)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .font(.subheadline)
            .frame(minHeight: Theme.minTouch, alignment: .leading)
            .contentShape(Rectangle())
        }
        #if os(iOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .foregroundStyle(Theme.accent)
        #endif
        .accessibilityIdentifier("retouch.engine")

        if stacked, let title {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.caption).foregroundStyle(Theme.textSecondary)
                menu
            }
        } else {
            menu
        }
    }

    private var hint: String {
        switch model.retouchKind {
        case .remove:
            Inpainter.shared.isAvailable
                ? "Paint over what to remove. AI fills it from the surroundings, on this device."
                : "AI removal isn't in this build. Run scripts/fetch-models.sh, then rebuild."
        case .heal: "Paint over a blemish. Texture comes from a nearby area, matched to the spot's tone. Drag the dashed circle to change the source."
        case .clone: "Paint over an area to copy another part of the photo onto it. Drag the dashed circle to change the source."
        }
    }
}

/// On-photo retouch: paint spots, tap to select, drag a heal or clone source.
struct RetouchCanvasOverlay: View {
    let model: EditorModel
    let viewSize: CGSize
    /// Where the source's center was, on the original, when its drag began.
    @State private var sourceDragStart: NormalizedPoint?
    @State private var brushCursor: CGPoint?
    @State private var paintStart: CGPoint?
    @State private var zoomStart: (rect: CGRect, scale: Double, center: CGPoint)?
    @Environment(\.displayScale) private var displayScale

    /// The photo on screen, following zoom and pan. Spots are stored on the original,
    /// while the canvas shows it cropped and straightened.
    private var photo: PhotoProjection { model.photoProjection(in: viewSize) }

    /// The oval around a spot, or around its source with an offset.
    private func outline(_ spot: RetouchSpot, offset: NormalizedPoint = NormalizedPoint(x: 0, y: 0)) -> Path {
        let bounds = spot.bounds, center = Self.center(of: spot)
        return Path(photo.ellipse(center: NormalizedPoint(x: center.x + offset.x, y: center.y + offset.y),
                                  radiusX: bounds.width / 2, radiusY: bounds.height / 2))
    }

    private static func center(of spot: RetouchSpot) -> NormalizedPoint {
        let bounds = spot.bounds
        return NormalizedPoint(x: bounds.x + bounds.width / 2, y: bounds.y + bounds.height / 2)
    }

    private func beginStroke(at point: CGPoint) {
        let start = photo.touched(point)
        model.beginRetouchStroke(at: start, zoomFactor: photo.originalLongEdge(at: start) / max(model.fitLongEdge(in: viewSize), 1))
    }

    var body: some View {
        ZStack {
            input
                .accessibilityLabel("Paint to retouch. Pinch or drag with two fingers to zoom and move.")
                .accessibilityIdentifier("retouch.canvas")

            if model.showSpots {
                ForEach(model.retouches) { spot in
                    let selected = spot.id == model.selectedSpotID
                    outline(spot)
                        .stroke(selected ? Theme.accent : .white.opacity(0.7), lineWidth: selected ? 2 : 1)
                        .overlay {
                            if model.inpainting.contains(spot.id), let center = photo.viewPoint(Self.center(of: spot)) {
                                ProgressView().controlSize(.small).position(center)
                            }
                        }
                        .allowsHitTesting(false)
                }
            }

            if let spot = model.selectedSpot, spot.kind.needsSource, let offset = spot.sourceOffset {
                sourceHandle(spot: spot, offset: offset)
            }

            if let stroke = model.paintingStroke, let start = stroke.points.first {
                Path(photo.path(stroke.points))
                    .stroke(.white.opacity(0.45), style: StrokeStyle(lineWidth: stroke.radius * 2 * photo.originalLongEdge(at: start), lineCap: .round, lineJoin: .round))
                    .allowsHitTesting(false)
            }
            if let brushCursor {
                Circle()
                    .strokeBorder(.white, lineWidth: 1.5)
                    // Same size on screen at any zoom.
                    .frame(width: model.retouchBrushSize * 2 * model.fitLongEdge(in: viewSize),
                           height: model.retouchBrushSize * 2 * model.fitLongEdge(in: viewSize))
                    .position(brushCursor)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: viewSize.width, height: viewSize.height)
    }

    // MARK: Input

    @ViewBuilder
    private var input: some View {
        #if os(iOS)
        CanvasInput(handlers: CanvasInputHandlers(
            paintBegan: { point in
                paintStart = point
                brushCursor = point
                beginStroke(at: point)
            },
            paintMoved: { point in
                brushCursor = point
                model.extendRetouchStroke(to: photo.touched(point))
            },
            paintEnded: { point in
                brushCursor = nil
                paintStart = nil
                model.endRetouchStroke()
            },
            paintCancelled: {
                brushCursor = nil
                paintStart = nil
                model.cancelRetouchStroke()
            },
            tapped: { point in
                // Tap a spot to select it; elsewhere, a tap paints a dot.
                if !selectSpot(at: point) {
                    beginStroke(at: point)
                    model.endRetouchStroke()
                }
            },
            zoomBegan: { model.beginCanvasZoom(at: $0, displayScale: displayScale) },
            zoomChanged: { model.changeCanvasZoom(scale: $0, center: $1, displayScale: displayScale) },
            zoomEnded: { model.endCanvasZoom() }
        ))
        #else
        Color.clear
            .contentShape(Rectangle())
            .gesture(paintGesture)
            .simultaneousGesture(magnifyGesture)
        #endif
    }

    /// Selects the topmost spot under `point`, if any.
    private func selectSpot(at point: CGPoint) -> Bool {
        let tapped = photo.touched(point)
        guard let hit = model.retouches.last(where: { spot in
            let b = spot.bounds
            return tapped.x >= b.x && tapped.x <= b.x + b.width && tapped.y >= b.y && tapped.y <= b.y + b.height
        }) else { return false }
        model.cancelRetouchStroke()
        model.selectedSpotID = hit.id
        return true
    }

    #if os(macOS)
    /// Paint a new spot, or click an existing one to select it.
    private var paintGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                brushCursor = drag.location
                if model.paintingStroke == nil { beginStroke(at: drag.startLocation) }
                model.extendRetouchStroke(to: photo.touched(drag.location))
            }
            .onEnded { drag in
                brushCursor = nil
                if hypot(drag.translation.width, drag.translation.height) < 4, selectSpot(at: drag.startLocation) { return }
                model.endRetouchStroke()
            }
    }

    /// Trackpad pinch to zoom around the pointer.
    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                model.cancelRetouchStroke()
                let drawable = model.renderer.lastDrawableSize
                if zoomStart == nil {
                    zoomStart = (model.renderer.imageRect(in: drawable), model.zoomScale(drawableSize: drawable),
                                 CGPoint(x: value.startLocation.x * displayScale, y: value.startLocation.y * displayScale))
                }
                guard let start = zoomStart else { return }
                model.zoom(to: start.scale * value.magnification, anchor: start.center, from: start.rect, startScale: start.scale, drawableSize: drawable)
            }
            .onEnded { _ in zoomStart = nil }
    }
    #endif

    /// The dashed source circle with a line to the spot; drag to move the source. A
    /// source on a part that was cropped away waits at the view's edge.
    @ViewBuilder
    private func sourceHandle(spot: RetouchSpot, offset: NormalizedPoint) -> some View {
        let center = Self.center(of: spot)
        let sourceCenter = NormalizedPoint(x: center.x + offset.x, y: center.y + offset.y)
        if let target = photo.viewPoint(center), let place = photo.viewPoint(sourceCenter) {
            let reached = model.reachable(place, in: viewSize)
            let shape = sourceShape(spot, offset: offset, center: place).offsetBy(dx: reached.x - place.x, dy: reached.y - place.y)
            ZStack {
                Path { path in
                    path.move(to: target)
                    path.addLine(to: reached)
                }
                .stroke(.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                .allowsHitTesting(false)
                sourceCircle(spot: spot, offset: offset, center: sourceCenter, shape: shape)
            }
        }
    }

    /// The source's outline, or a circle big enough to touch when it's small.
    private func sourceShape(_ spot: RetouchSpot, offset: NormalizedPoint, center: CGPoint) -> Path {
        let outline = outline(spot, offset: offset), box = outline.boundingRect
        guard box.width < Theme.minTouch || box.height < Theme.minTouch else { return outline }
        let width = max(box.width, Theme.minTouch), height = max(box.height, Theme.minTouch)
        return Path(ellipseIn: CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height))
    }

    private func sourceCircle(spot: RetouchSpot, offset: NormalizedPoint, center: NormalizedPoint, shape: Path) -> some View {
        let box = shape.boundingRect
        let local = shape.offsetBy(dx: -box.minX, dy: -box.minY)
        return local
            .stroke(.white, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            .background(local.fill(.white.opacity(0.08)))
            .frame(width: box.width, height: box.height)
            .contentShape(local)
            .position(x: box.midX, y: box.midY)
            .highPriorityGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let start = sourceDragStart ?? center
                        if sourceDragStart == nil { sourceDragStart = center }
                        guard let to = photo.moved(start, by: drag.translation) else { return }
                        let target = Self.center(of: spot)
                        model.moveSpotSource(spot.id, to: NormalizedPoint(x: to.x - target.x, y: to.y - target.y), commit: false)
                    }
                    .onEnded { _ in
                        sourceDragStart = nil
                        if let offset = model.selectedSpot?.sourceOffset { model.moveSpotSource(spot.id, to: offset, commit: true) }
                    }
            )
            .accessibilityLabel("Source area")
            .accessibilityIdentifier("retouch.source")
    }
}
