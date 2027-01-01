import EditorCore
import SwiftUI

/// The Masks tab: the mask list, the selected mask's parts and its local settings.
struct MasksPanel: View {
    @Bindable var model: EditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.masks.isEmpty {
                PanelHeader(title: "Create a mask")
                NewMaskGrid(model: model)
            } else {
                HStack {
                    PanelHeader(title: "Masks")
                    Menu {
                        NewMaskMenuItems(canCreate: model.canCreate) { model.addMask($0) }
                    } label: {
                        Label("New", systemImage: "plus")
                            .font(.caption.weight(.semibold))
                            .frame(minWidth: Theme.minTouch, minHeight: Theme.minTouch, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    #if os(iOS)
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.accent)
                    #endif
                    .accessibilityIdentifier("mask.new")
                }
                .id("masks.top")
                ForEach(model.masks) { layer in
                    MaskRow(model: model, layer: layer)
                }
                if let layer = model.selectedMask {
                    SelectedMaskEditor(model: model, layer: layer)
                }
            }
        }
    }
}

/// The shapes a new mask can start from, AI first.
struct NewMaskMenuItems: View {
    let canCreate: (MaskShape) -> Bool
    let action: (MaskShape) -> Void

    var body: some View {
        Section("AI") {
            ForEach([AIMaskKind.subject, .sky, .people, .background].filter { canCreate(.ai(kind: $0)) }) { kind in
                Button(kind.displayName, systemImage: kind.systemImage) { action(.ai(kind: kind)) }
            }
            if canCreate(.object(seeds: [])) {
                Button("Object (tap to select)", systemImage: "hand.tap") { action(.object(seeds: [])) }
            }
        }
        Section("Draw") {
            ForEach(NewMaskGrid.drawShapes, id: \.displayName) { shape in
                Button(shape.displayName, systemImage: shape.systemImage) { action(shape) }
            }
        }
        Section("Range") {
            ForEach(NewMaskGrid.rangeShapes, id: \.displayName) { shape in
                Button(shape.displayName, systemImage: shape.systemImage) { action(shape) }
            }
        }
    }
}

/// Big buttons for the first mask.
struct NewMaskGrid: View {
    let model: EditorModel

    static let drawShapes: [MaskShape] = [
        .brush(strokes: []),
        .linear(start: NormalizedPoint(x: 0.5, y: 0.1), end: NormalizedPoint(x: 0.5, y: 0.5)),
        .radial(center: NormalizedPoint(x: 0.5, y: 0.5), radiusX: 0.25, radiusY: 0.25, angle: 0, feather: 0.5),
    ]
    static var rangeShapes: [MaskShape] {
        [.luminance(low: 0.6, high: 1, feather: 0.1), .color(l: 0.6, a: -0.03, b: -0.1, range: 0.4)]
            // Starts on the nearest third; a tap on the photo moves it.
            + (DepthEstimator.shared.isAvailable ? [.depth(near: 0, far: 0.3, feather: 0.08)] : [])
    }

    var body: some View {
        let shapes: [MaskShape] = ([.ai(kind: .subject), .ai(kind: .sky), .ai(kind: .people), .ai(kind: .background), .object(seeds: [])]
            + Self.drawShapes + Self.rangeShapes).filter(model.canCreate)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
            ForEach(shapes, id: \.displayName) { shape in
                Button { model.addMask(shape) } label: {
                    VStack(spacing: 6) {
                        Image(systemName: shape.systemImage).font(.title3)
                        // Two lines rather than shrinking: "Luminance range" doesn't fit one in a narrow grid.
                        Text(shape.displayName).font(.caption).lineLimit(2).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(shape.isAI ? Theme.accent : Theme.textPrimary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("mask.create.\(shape.displayName)")
            }
        }
        Text("AI masks run on this device and re-detect on each photo they're pasted to.")
            .font(.caption2).foregroundStyle(Theme.textSecondary)
    }
}

/// One mask in the list: select, show or hide, and a menu. Press and hold
/// the row to see the mask's overlay until release.
struct MaskRow: View {
    let model: EditorModel
    let layer: MaskLayer
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        let selected = layer.id == model.selectedMaskID
        HStack(spacing: 6) {
            Image(systemName: layer.components.first?.shape.systemImage ?? "circle.dashed")
                .frame(width: 22)
                .foregroundStyle(selected ? Theme.onAccent : Theme.textSecondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(layer.name).font(.subheadline.weight(.medium))
                let summary = layer.adjustments.isEmpty ? "No adjustments yet" : "\(layer.adjustments.count) adjustment\(layer.adjustments.count == 1 ? "" : "s")"
                Text(layer.components.count > 1 ? "\(layer.components.count) parts · \(summary)" : summary)
                    .font(.caption2)
                    .foregroundStyle(selected ? Theme.onAccent.opacity(0.8) : Theme.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 6)
            Spacer(minLength: 2)
            HStack(spacing: 0) {
                Button {
                    model.setMaskEnabled(layer.id, !layer.isEnabled)
                } label: {
                    Image(systemName: layer.isEnabled ? "eye" : "eye.slash")
                        .frame(width: Theme.minTouch, height: Theme.minTouch)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(layer.isEnabled ? "Hide \(layer.name)" : "Show \(layer.name)")
                Menu {
                    Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicateMask(layer.id) }
                    Button("Delete", systemImage: "trash", role: .destructive) { model.deleteMask(layer.id) }
                } label: {
                    Image(systemName: "ellipsis").frame(width: Theme.minTouch, height: Theme.minTouch).contentShape(Rectangle())
                }
                #if os(iOS)
                .menuStyle(.button)
                .buttonStyle(.plain)
                #endif
                .accessibilityLabel("\(layer.name) options")
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 2)
        .frame(minHeight: Theme.minTouch)
        .foregroundStyle(selected ? Theme.onAccent : Theme.textPrimary)
        .background(selected ? Theme.accent : Theme.panelRaised, in: RoundedRectangle(cornerRadius: 8))
        .opacity(layer.isEnabled ? 1 : 0.6)
        .contentShape(Rectangle())
        .onTapGesture { model.selectMask(layer.id) }
        .onLongPressGesture(minimumDuration: 0.3, maximumDistance: 20) {
        } onPressingChanged: { pressing in
            holdTask?.cancel()
            if pressing {
                holdTask = Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    guard !Task.isCancelled else { return }
                    model.peekMask(layer.id)
                }
            } else {
                model.peekMask(nil)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mask.row.\(layer.name)")
    }
}

/// Parts, shape settings, amount and local sliders for the selected mask.
struct SelectedMaskEditor: View {
    @Bindable var model: EditorModel
    let layer: MaskLayer

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                PanelHeader(title: "\(layer.name) · parts")
                Menu {
                    ForEach(MaskComponent.Operation.allCases, id: \.self) { operation in
                        Menu(operation.displayName) {
                            NewMaskMenuItems(canCreate: model.canCreate) { model.addComponent($0, operation: operation) }
                        }
                    }
                } label: {
                    Label("Add", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                        .frame(minWidth: Theme.minTouch, minHeight: Theme.minTouch, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                #if os(iOS)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
                #endif
                .accessibilityIdentifier("mask.addPart")
            }
            ForEach(layer.components) { component in
                ComponentRow(model: model, component: component, isOnly: layer.components.count == 1)
            }
            if let component = model.selectedComponent {
                ComponentSettings(model: model, component: component)
            }
            Toggle("Show overlay", isOn: $model.showMaskOverlay)
                .font(.subheadline)
                .tint(Theme.accent)
                .accessibilityIdentifier("mask.overlay")

            PanelHeader(title: "Adjustments")
            AmountSlider(model: model, layer: layer)
            ForEach(MaskLayer.adjustmentKeys, id: \.self) { key in
                LocalAdjustmentSlider(model: model, key: key)
            }
        }
    }
}

private struct AmountSlider: View {
    let model: EditorModel
    let layer: MaskLayer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Amount").foregroundStyle(Theme.textPrimary)
                Spacer()
                Text("\(Int((layer.amount * 100).rounded()))%").valueStyle()
            }
            .font(.subheadline)
            FineSlider(
                position: layer.amount,
                onChange: { model.setMaskAmountLive($0) },
                onEditingChanged: { if !$0 { model.pushHistory(label: "\(layer.name): amount") } },
                onReset: { model.setMaskAmountLive(1, label: "\(layer.name): amount") }
            )
            .accessibilityLabel("Mask amount")
        }
    }
}

/// A local setting inside the selected mask, with the same gestures as global sliders.
struct LocalAdjustmentSlider: View {
    let model: EditorModel
    let key: ParamKey

    var body: some View {
        let range = MaskLayer.range(for: key)
        let value = model.maskValue(key)
        let title = key == .localTemperature ? "Temperature" : key == .localTint ? "Tint" : ParamCatalog.spec(for: key)?.label ?? key.rawValue
        let formatted = key == .exposure ? ValueFormat.signed(value, decimals: 2) : ValueFormat.signed(value, decimals: 0)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).foregroundStyle(value != 0 ? Theme.textPrimary : Theme.textSecondary)
                Spacer()
                Text(formatted).valueStyle().foregroundStyle(value != 0 ? Theme.accent : Theme.textSecondary)
            }
            .font(.subheadline)
            FineSlider(
                position: (value - range.lowerBound) / (range.upperBound - range.lowerBound),
                origin: 0.5,
                trackGradient: SliderTracks.gradient(for: key),
                onChange: { position in
                    var raw = range.lowerBound + position * (range.upperBound - range.lowerBound)
                    if abs(raw) < (range.upperBound - range.lowerBound) * 0.006 { raw = 0 }
                    model.setMaskValueLive(key, key == .exposure ? (raw * 100).rounded() / 100 : raw.rounded())
                },
                onEditingChanged: { if !$0 { model.commitMaskValue(key) } },
                onReset: {
                    model.setMaskValueLive(key, 0)
                    model.commitMaskValue(key)
                },
                onHold: { holding in
                    if let id = model.selectedMaskID { model.setHidden([.mask(id)], hidden: holding, label: "this mask") }
                }
            )
            .accessibilityLabel("Mask \(title)")
            .accessibilityValue(formatted)
            .accessibilityIdentifier("mask.slider.\(key.rawValue)")
        }
    }
}

/// One part of the mask: select it, change how it combines, invert or delete it.
struct ComponentRow: View {
    let model: EditorModel
    let component: MaskComponent
    let isOnly: Bool

    var body: some View {
        let selected = component.id == model.selectedComponent?.id
        HStack(spacing: 8) {
            Text(symbol)
                .font(.caption.weight(.bold).monospaced())
                .foregroundStyle(Theme.textPrimary)
                .frame(width: 22, height: 22)
                .background(Theme.controlWell, in: RoundedRectangle(cornerRadius: 4))
            Image(systemName: component.shape.systemImage)
            Text(component.shape.displayName + (component.inverted ? " (inverted)" : ""))
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let status = model.aiStatus(component.shape) {
                if model.computingAI.contains(AIMaskStore.canonical(component.shape)) {
                    ProgressView().controlSize(.small)
                }
                Text(status).font(.caption2).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Menu {
                Picker("Combine", selection: Binding(
                    get: { component.operation },
                    set: { op in model.editComponent(component.id, label: "\(op.displayName) part") { $0.operation = op } }
                )) {
                    ForEach(MaskComponent.Operation.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                Button(component.inverted ? "Don't invert" : "Invert", systemImage: "circle.righthalf.filled") {
                    model.editComponent(component.id, label: "Invert part") { $0.inverted.toggle() }
                }
                Button(isOnly ? "Delete mask" : "Delete part", systemImage: "trash", role: .destructive) {
                    model.deleteComponent(component.id)
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .frame(width: Theme.minTouch, height: Theme.minTouch)
                    .contentShape(Rectangle())
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 2)
        .frame(minHeight: Theme.minTouch)
        .background(selected ? Theme.panelRaised : .clear, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected ? Theme.accent.opacity(0.7) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { model.selectComponent(component.id) }
        .accessibilityIdentifier("mask.part.\(component.shape.displayName)")
    }

    private var symbol: String {
        switch component.operation {
        case .add: "+"
        case .subtract: "−"
        case .intersect: "∩"
        }
    }
}

/// Settings for the selected part: brush, gradient and range controls.
struct ComponentSettings: View {
    @Bindable var model: EditorModel
    let component: MaskComponent

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch component.shape {
            case .brush:
                hint(model.isMovingMask ? Self.moveHint : "Paint on the photo. Pull away from a slider for fine control.")
                Picker("Brush", selection: brushMode) {
                    Label("Paint", systemImage: "paintbrush.pointed").tag(BrushMode.paint)
                    Label("Erase", systemImage: "eraser").tag(BrushMode.erase)
                    Label("Move", systemImage: "arrow.up.and.down.and.arrow.left.and.right").tag(BrushMode.move)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("brush.mode")
                resetPositionButton
                settingSlider("Size", value: model.brushSize, range: 0.005...0.2, format: "\(Int((model.brushSize * 1000).rounded()))") { model.brushSize = $0 }
                settingSlider("Feather", value: model.brushFeather, range: 0...1, format: "\(Int((model.brushFeather * 100).rounded()))%") { model.brushFeather = $0 }
                settingSlider("Flow", value: model.brushFlow, range: 0.05...1, format: "\(Int((model.brushFlow * 100).rounded()))%") { model.brushFlow = $0 }
            case .linear:
                hint("Drag the end points on the photo. The effect is strongest at the solid line.")
            case .radial(let center, let rx, let ry, let angle, let feather):
                hint("Drag the center to move, the edge handles to resize.")
                settingSlider("Feather", value: feather, range: 0...1, format: "\(Int((feather * 100).rounded()))%", commit: "Feather") { value in
                    model.editSelectedShape { $0 = .radial(center: center, radiusX: rx, radiusY: ry, angle: angle, feather: value) }
                }
                settingSlider("Angle", value: angle, range: -90...90, format: "\(Int(angle.rounded()))°", commit: "Angle") { value in
                    model.editSelectedShape { $0 = .radial(center: center, radiusX: rx, radiusY: ry, angle: value, feather: feather) }
                }
            case .luminance(let low, let high, let feather):
                hint("Tap the photo to pick a tone, or set the range below.")
                LuminanceRangeBar(low: low, high: high, onChange: { from, to in
                    model.editSelectedShape { $0 = .luminance(low: from, high: to, feather: feather) }
                }, onEnd: { commitRange("Luminance range") })
                settingSlider("Dark end", value: low, range: 0...1, format: "\(Int((low * 100).rounded()))", commit: "Luminance range") { value in
                    model.editSelectedShape { $0 = .luminance(low: min(value, high - 0.02), high: high, feather: feather) }
                }
                settingSlider("Bright end", value: high, range: 0...1, format: "\(Int((high * 100).rounded()))", commit: "Luminance range") { value in
                    model.editSelectedShape { $0 = .luminance(low: low, high: max(value, low + 0.02), feather: feather) }
                }
                settingSlider("Smoothness", value: feather, range: 0.01...0.5, format: "\(Int((feather * 100).rounded()))", commit: "Luminance smoothness") { value in
                    model.editSelectedShape { $0 = .luminance(low: low, high: high, feather: value) }
                }
            case .color(let l, let a, let b, let range):
                HStack {
                    hint("Tap the photo to pick a color.")
                    Spacer()
                    Circle().fill(swatch(l: l, a: a, b: b)).frame(width: 24, height: 24)
                        .overlay(Circle().strokeBorder(Theme.divider))
                }
                settingSlider("Range", value: range, range: 0.05...1, format: "\(Int((range * 100).rounded()))", commit: "Color range") { value in
                    model.editSelectedShape { $0 = .color(l: l, a: a, b: b, range: value) }
                }
            case .depth(let near, let far, let feather):
                hint("Tap the photo to pick a distance, or set the range below.")
                LuminanceRangeBar(low: near, high: far, colors: [.white, Color(white: 0.15)], labels: ("Near", "Far"), onChange: { from, to in
                    model.editSelectedShape { $0 = .depth(near: from, far: to, feather: feather) }
                }, onEnd: { commitRange("Depth range") })
                settingSlider("Near", value: near, range: 0...1, format: "\(Int((near * 100).rounded()))", commit: "Depth range") { value in
                    model.editSelectedShape { $0 = .depth(near: min(value, far - 0.02), far: far, feather: feather) }
                }
                settingSlider("Far", value: far, range: 0...1, format: "\(Int((far * 100).rounded()))", commit: "Depth range") { value in
                    model.editSelectedShape { $0 = .depth(near: near, far: max(value, near + 0.02), feather: feather) }
                }
                settingSlider("Smoothness", value: feather, range: 0.01...0.5, format: "\(Int((feather * 100).rounded()))", commit: "Depth smoothness") { value in
                    model.editSelectedShape { $0 = .depth(near: near, far: far, feather: value) }
                }
            case .object:
                hint(model.isMovingMask ? Self.moveHint : "Tap the photo to select an object. Tap again to add more of it.")
                moveControls
            case .ai:
                if model.isMovingMask, model.selectedPartBounds == nil {
                    hint("It can be moved once it's analyzed.")
                } else if model.isMovingMask {
                    hint(Self.moveHint)
                }
                moveControls
            }
        }
        .padding(.vertical, 4)
    }

    private static let moveHint = "Drag the box to move it. Drag the corner to resize and turn it, or a side to stretch it."

    private enum BrushMode { case paint, erase, move }

    private var brushMode: Binding<BrushMode> {
        Binding(
            get: { model.isMovingMask ? .move : model.brushErase ? .erase : .paint },
            set: { mode in
                model.isMovingMask = mode == .move
                if mode != .move { model.brushErase = mode == .erase }
            }
        )
    }

    /// The switch between the part's own tool and its move box, for AI and object parts.
    @ViewBuilder
    private var moveControls: some View {
        Toggle(isOn: $model.isMovingMask) {
            Label("Move and resize", systemImage: "arrow.up.and.down.and.arrow.left.and.right")
        }
        .font(.subheadline)
        .tint(Theme.accent)
        .accessibilityIdentifier("mask.move")
        resetPositionButton
    }

    @ViewBuilder
    private var resetPositionButton: some View {
        if component.placement != nil {
            Button("Reset position and size", systemImage: "arrow.uturn.backward") { model.resetSelectedTransform() }
                .font(.subheadline)
                .frame(minHeight: Theme.minTouch)
                .accessibilityIdentifier("mask.move.reset")
        }
    }

    private func commitRange(_ what: String) {
        if let name = model.selectedMask?.name { model.pushHistory(label: "\(name): \(what.lowercased())") }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(Theme.textSecondary)
    }

    private func swatch(l: Double, a: Double, b: Double) -> Color {
        // Oklab back to sRGB for a preview dot.
        let lp = l + 0.3963377774 * a + 0.2158037573 * b
        let mp = l - 0.1055613458 * a - 0.0638541728 * b
        let sp = l - 0.0894841775 * a - 1.2914855480 * b
        let (L, M, S) = (lp * lp * lp, mp * mp * mp, sp * sp * sp)
        let r = 4.0767416621 * L - 3.3077115913 * M + 0.2309699292 * S
        let g = -1.2684380046 * L + 2.6097574011 * M - 0.3413193965 * S
        let bl = -0.0041960863 * L - 0.7034186147 * M + 1.7076147010 * S
        func encode(_ v: Double) -> Double { let c = min(max(v, 0), 1); return c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055 }
        return Color(.sRGB, red: encode(r), green: encode(g), blue: encode(bl))
    }

    private func settingSlider(_ title: String, value: Double, range: ClosedRange<Double>, format: String, commit: String? = nil, set: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).foregroundStyle(Theme.textPrimary)
                Spacer()
                Text(format).valueStyle()
            }
            .font(.subheadline)
            FineSlider(
                position: (value - range.lowerBound) / (range.upperBound - range.lowerBound),
                onChange: { set(range.lowerBound + $0 * (range.upperBound - range.lowerBound)) },
                onEditingChanged: { editing in
                    if !editing, let commit, let name = model.selectedMask?.name { model.pushHistory(label: "\(name): \(commit.lowercased())") }
                }
            )
            .accessibilityLabel(title)
        }
    }
}

/// A gradient bar with the selected luminance band highlighted.
/// A range on a gradient bar (dark to bright, or near to far). With `onChange`, its
/// ends drag to set the range and its middle drags to move it.
struct LuminanceRangeBar: View {
    let low: Double
    let high: Double
    var colors: [Color] = [.black, .white]
    /// Captions under the two ends, e.g. Near and Far.
    var labels: (String, String)?
    var onChange: ((Double, Double) -> Void)?
    var onEnd: () -> Void = {}

    private enum Part { case low, high, both }
    @State private var drag: (part: Part, low: Double, high: Double)?

    var body: some View {
        VStack(spacing: 2) {
            GeometryReader { proxy in
                let width = proxy.size.width
                ZStack(alignment: .leading) {
                    LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                        .frame(height: 14)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                    Rectangle()
                        .strokeBorder(Theme.accent, lineWidth: 2)
                        .frame(width: max((high - low) * width, 2), height: 14)
                        .offset(x: low * width)
                    if onChange != nil {
                        ForEach([low, high], id: \.self) { end in
                            Capsule().fill(.white)
                                .overlay(Capsule().strokeBorder(.black.opacity(0.3), lineWidth: 0.5))
                                .frame(width: 8, height: 24)
                                .offset(x: end * width - 4)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(onChange == nil ? nil : rangeDrag(width: width))
            }
            .frame(height: onChange == nil ? 14 : Theme.minTouch)
            if let labels {
                HStack {
                    Text(labels.0)
                    Spacer()
                    Text(labels.1)
                }
                .font(.caption2)
                .foregroundStyle(Theme.textSecondary)
            }
        }
        // Read-only, it's just a picture of the sliders below; draggable, it's a control.
        .accessibilityHidden(onChange == nil)
        .accessibilityElement()
        .accessibilityLabel(labels.map { "\($0.0) to \($0.1) range" } ?? "Range")
        .accessibilityValue("\(Int((low * 100).rounded())) to \(Int((high * 100).rounded()))")
        .accessibilityIdentifier("mask.rangeBar")
    }

    /// Grabs whichever end is nearer the touch, or the middle to slide the range.
    private func rangeDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard width > 0, let onChange else { return }
                if drag == nil {
                    let x = value.startLocation.x / width
                    let grab = 16 / width
                    let part: Part = abs(x - low) <= grab && abs(x - low) <= abs(x - high) ? .low
                        : abs(x - high) <= grab ? .high
                        : x > low && x < high ? .both
                        : (abs(x - low) < abs(x - high) ? .low : .high)
                    drag = (part, low, high)
                }
                guard let drag else { return }
                let dx = value.translation.width / width
                let gap = 0.02
                switch drag.part {
                case .low: onChange(min(max(drag.low + dx, 0), drag.high - gap), drag.high)
                case .high: onChange(drag.low, max(min(drag.high + dx, 1), drag.low + gap))
                case .both:
                    let span = drag.high - drag.low
                    let from = min(max(drag.low + dx, 0), 1 - span)
                    onChange(from, from + span)
                }
            }
            .onEnded { _ in
                drag = nil
                onEnd()
            }
    }
}
