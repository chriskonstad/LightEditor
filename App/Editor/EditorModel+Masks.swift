import CoreImage
import EditorCore
import Foundation

/// Mask editing: creating layers and components, painting, tapping and AI.
extension EditorModel {
    var masks: [MaskLayer] { recipe.masks }

    var selectedMask: MaskLayer? {
        guard let selectedMaskID else { return nil }
        return masks.first { $0.id == selectedMaskID }
    }

    /// Whether the selected mask tool is the brush, whose canvas zooms and pans
    /// with two fingers itself, like Retouch's.
    var maskToolPaints: Bool {
        guard isEditingMasks, !isMovingMask, case .brush? = selectedComponent?.shape else { return false }
        return true
    }

    /// Whether the selected mask tool uses one-finger touches on the photo itself
    /// (painting, or tapping to select), so a single finger can't pan.
    var maskToolTakesTouches: Bool {
        guard isEditingMasks, !isMovingMask else { return false }
        switch selectedComponent?.shape {
        case .brush, .object, .color: return true
        default: return false
        }
    }

    var selectedComponent: MaskComponent? {
        guard let mask = selectedMask else { return nil }
        return mask.components.first { $0.id == selectedComponentID } ?? mask.components.last
    }

    // MARK: Layers

    /// Creates a mask from one shape and selects it. Gradients are placed in the frame
    /// shown, so a new one is in view however the photo is cropped.
    func addMask(_ shape: MaskShape) {
        let shape = frameMap.placing(shape)
        let wasEmpty = masks.isEmpty
        let name = uniqueName(shape.displayName)
        let component = MaskComponent(shape: shape)
        let layer = MaskLayer(name: name, order: recipe.nextMaskOrder, components: [component])
        updateRecipe("Add \(name) mask") { recipe, stamp in recipe.setMask(layer, at: stamp) }
        selectedMaskID = layer.id
        selectedComponentID = component.id
        tab = .masks
        if wasEmpty { panelScrollTarget = "masks.top" }
        maskOverlay.refineSelection()
        computeAIIfNeeded(shape)
    }

    func addComponent(_ shape: MaskShape, operation: MaskComponent.Operation) {
        guard var layer = selectedMask else { return addMask(shape) }
        let shape = frameMap.placing(shape)
        let component = MaskComponent(operation: operation, shape: shape)
        layer.components.append(component)
        updateRecipe("\(operation.displayName) \(shape.displayName)") { recipe, stamp in recipe.setMask(layer, at: stamp) }
        selectedComponentID = component.id
        maskOverlay.refineSelection()
        computeAIIfNeeded(shape)
    }

    /// Edits the selected layer. Pass a label to make it a history step.
    func editSelectedMask(_ label: String? = nil, _ change: (inout MaskLayer) -> Void) {
        guard var layer = selectedMask else { return }
        change(&layer)
        updateRecipe(label) { recipe, stamp in recipe.setMask(layer, at: stamp) }
    }

    /// Edits the selected component's shape, which refines the selection.
    func editSelectedShape(_ label: String? = nil, _ change: (inout MaskShape) -> Void) {
        guard let id = selectedComponent?.id else { return }
        maskOverlay.refineSelection()
        editSelectedMask(label) { layer in
            guard let index = layer.components.firstIndex(where: { $0.id == id }) else { return }
            change(&layer.components[index].shape)
        }
    }

    /// Changes a part (invert, combine), which refines the selection.
    func editComponent(_ id: UUID, label: String, _ change: (inout MaskComponent) -> Void) {
        maskOverlay.refineSelection()
        editSelectedMask(label) { layer in
            guard let index = layer.components.firstIndex(where: { $0.id == id }) else { return }
            change(&layer.components[index])
        }
    }

    func deleteComponent(_ id: UUID) {
        guard let layer = selectedMask else { return }
        if layer.components.count <= 1 { return deleteMask(layer.id) }
        maskOverlay.refineSelection()
        editSelectedMask("Remove part of \(layer.name)") { $0.components.removeAll { $0.id == id } }
        if selectedComponentID == id { selectedComponentID = selectedMask?.components.last?.id }
    }

    func deleteMask(_ id: UUID) {
        let name = masks.first { $0.id == id }?.name ?? "mask"
        updateRecipe("Delete \(name)") { recipe, stamp in recipe.removeMask(id, at: stamp) }
        if selectedMaskID == id {
            selectedMaskID = masks.last?.id
            selectedComponentID = masks.last?.components.last?.id
        }
    }

    func duplicateMask(_ id: UUID) {
        guard var copy = masks.first(where: { $0.id == id }) else { return }
        copy.id = UUID()
        copy.name = uniqueName(copy.name)
        copy.order = recipe.nextMaskOrder
        copy.components = copy.components.map { var c = $0; c.id = UUID(); return c }
        let layer = copy
        updateRecipe("Duplicate \(layer.name)") { recipe, stamp in recipe.setMask(layer, at: stamp) }
        selectedMaskID = layer.id
        selectedComponentID = layer.components.last?.id
        maskOverlay.refineSelection()
    }

    /// Picking a mask shows its overlay, so it's clear what it covers.
    func selectMask(_ id: UUID?) {
        selectedMaskID = id
        selectedComponentID = masks.first { $0.id == id }?.components.last?.id
        maskOverlay.refineSelection()
    }

    /// Picking a part goes back to refining the selection.
    func selectComponent(_ id: UUID) {
        selectedComponentID = id
        maskOverlay.refineSelection()
    }

    /// Shows a mask's overlay while its row is held, whatever the toggle says.
    func peekMask(_ id: UUID?) {
        maskOverlay.peek(id)
    }

    func setMaskEnabled(_ id: UUID, _ enabled: Bool) {
        guard var layer = masks.first(where: { $0.id == id }) else { return }
        layer.isEnabled = enabled
        let updated = layer
        updateRecipe(enabled ? "Show \(layer.name)" : "Hide \(layer.name)") { recipe, stamp in recipe.setMask(updated, at: stamp) }
    }

    private func uniqueName(_ base: String) -> String {
        let names = Set(masks.map(\.name))
        guard names.contains(base) else { return base }
        var index = 2
        while names.contains("\(base) \(index)") { index += 1 }
        return "\(base) \(index)"
    }

    // MARK: Moving parts

    /// Whether the photo shows the move box for the selected part.
    var movesSelectedPart: Bool {
        isEditingMasks && isMovingMask && selectedComponent?.shape.isMovable == true
    }

    /// The original's width over its height: mask transforms turn in its pixels.
    var originalAspect: Double {
        let size = frameMap.originalSize
        return size.height > 0 ? size.width / size.height : 1
    }

    /// The box around what the selected part selects, before it's moved; nil while an
    /// AI mask is still being computed or a brush has nothing painted.
    var selectedPartBounds: NormalizedRect? {
        guard let shape = selectedComponent?.shape else { return nil }
        return MaskRenderer.bounds(of: shape, aspect: originalAspect, ai: aiStore)
    }

    /// Places the selected part live, during a drag of the move box; `pushHistory`
    /// makes the step when it ends. A transform that changes nothing is dropped.
    func setSelectedTransform(_ transform: MaskTransform) {
        guard let id = selectedComponent?.id else { return }
        maskOverlay.refineSelection()
        editSelectedMask { layer in
            guard let index = layer.components.firstIndex(where: { $0.id == id }) else { return }
            layer.components[index].transform = transform.isIdentity ? nil : transform
        }
    }

    /// Puts the selected part back where it was made.
    func resetSelectedTransform() {
        guard let component = selectedComponent, component.transform != nil else { return }
        editComponent(component.id, label: "Reset \(component.shape.displayName.lowercased()) position") { $0.transform = nil }
    }

    /// The point of the selected part that's shown at a point of the photo, so paint
    /// and taps land under the finger after the part was moved.
    private func partPoint(_ point: NormalizedPoint) -> NormalizedPoint {
        selectedComponent?.placement?.inverse(point, aspect: originalAspect) ?? point
    }

    // MARK: Local adjustments

    func maskValue(_ key: ParamKey) -> Double { selectedMask?.adjustments[key] ?? 0 }

    /// A local slider moved. The first adjustment hides the overlay so its effect shows.
    func setMaskValueLive(_ key: ParamKey, _ value: Double) {
        maskOverlay.adjust()
        editSelectedMask { layer in
            let range = MaskLayer.range(for: key)
            let clamped = min(max(value, range.lowerBound), range.upperBound)
            layer.adjustments[key] = abs(clamped) < 1e-9 ? nil : clamped
        }
    }

    func setMaskAmountLive(_ amount: Double, label: String? = nil) {
        maskOverlay.adjust()
        editSelectedMask(label) { $0.amount = amount }
    }

    func commitMaskValue(_ key: ParamKey) {
        guard let layer = selectedMask else { return }
        let label = key == .localTemperature ? "Temperature" : key == .localTint ? "Tint" : ParamCatalog.spec(for: key)?.label ?? key.rawValue
        pushHistory(label: "\(layer.name): \(label)")
    }

    // MARK: Painting and tapping (normalized points on the original image)

    /// `zoomFactor` is how long the original's long edge is on screen, relative to the
    /// shown photo's at Fit: the brush keeps its size on screen, so zooming in or
    /// cropping paints finer detail.
    func beginStroke(at point: NormalizedPoint, zoomFactor: CGFloat = 1) {
        // A resized brush part scales its strokes too, so paint into it at the size it will show.
        let scale = selectedComponent?.placement?.averageScale ?? 1
        paintingStroke = BrushStroke(points: [partPoint(point)], radius: brushSize / max(zoomFactor, 0.05) / scale,
                                     feather: brushFeather, flow: brushFlow, erase: brushErase)
        applyPaintingStroke()
    }

    func extendStroke(to point: NormalizedPoint) {
        guard var stroke = paintingStroke else { return }
        let point = partPoint(point)
        if let last = stroke.points.last, hypot(point.x - last.x, point.y - last.y) < stroke.radius * 0.1 { return }
        stroke.points.append(point)
        paintingStroke = stroke
        applyPaintingStroke()
    }

    func endStroke() {
        guard let stroke = paintingStroke else { return }
        paintingStroke = nil
        let simplified = stroke.simplified()
        editSelectedShape(stroke.erase ? "Erase" : "Brush") { shape in
            guard case .brush(var strokes) = shape else { return }
            // Replace the live stroke (last) with its simplified version.
            if !strokes.isEmpty { strokes.removeLast() }
            strokes.append(simplified)
            shape = .brush(strokes: strokes)
        }
    }

    /// Drops a stroke in progress, e.g. when a second finger starts a pinch. The
    /// live copy comes back out of the recipe, with no history step.
    func cancelStroke() {
        guard let stroke = paintingStroke else { return }
        paintingStroke = nil
        editSelectedShape { shape in
            guard case .brush(var strokes) = shape, let last = strokes.last,
                  last.points.first == stroke.points.first, last.erase == stroke.erase, last.radius == stroke.radius else { return }
            strokes.removeLast()
            shape = .brush(strokes: strokes)
        }
    }

    /// Puts the in-progress stroke into the recipe so it renders live.
    private func applyPaintingStroke() {
        guard let stroke = paintingStroke else { return }
        editSelectedShape { shape in
            guard case .brush(var strokes) = shape else { return }
            if let last = strokes.last, last.points.first == stroke.points.first, last.erase == stroke.erase, last.radius == stroke.radius {
                strokes[strokes.count - 1] = stroke
            } else {
                strokes.append(stroke)
            }
            shape = .brush(strokes: strokes)
        }
    }

    /// A tap on the photo while an object or color component is selected.
    func tapForMask(at point: NormalizedPoint) {
        guard let component = selectedComponent else { return }
        switch component.shape {
        case .object(let seeds):
            let shape = MaskShape.object(seeds: seeds + [partPoint(point)])
            editSelectedShape("Add to selection") { $0 = shape }
            computeAIIfNeeded(shape)
        case .color(_, _, _, let range):
            guard let lab = sampleColor(at: point) else { return }
            editSelectedShape("Pick color") { $0 = .color(l: lab.L, a: lab.a, b: lab.b, range: range) }
        case .luminance(let low, let high, let feather):
            guard let rgb = sampleLinearRGB(at: point) else { return }
            // The same gamma-encoded luminance the mask kernel measures.
            let tone = pow(min(max(0.2126 * rgb.r + 0.7152 * rgb.g + 0.0722 * rgb.b, 0), 1), 1 / 2.2)
            let (from, to) = Self.centered(on: tone, width: high - low)
            editSelectedShape("Pick tone") { $0 = .luminance(low: from, high: to, feather: feather) }
        case .depth(let near, let far, let feather):
            guard let distance = aiStore?.distance(at: point) else {
                app.showToast(computingAI.contains(.depthMap) ? "Still measuring depth. Tap again in a moment." : "This photo's depth isn't ready.")
                computeAIIfNeeded(.depthMap)
                return
            }
            let (from, to) = Self.centered(on: distance, width: far - near)
            editSelectedShape("Pick distance") { $0 = .depth(near: from, far: to, feather: feather) }
        default:
            break
        }
    }

    /// A range of `width` (at least 0.1) centered on `value`, kept inside 0...1.
    static func centered(on value: Double, width: Double) -> (Double, Double) {
        let width = min(max(width, 0.1), 1)
        let low = min(max(value - width / 2, 0), 1 - width)
        return (low, low + width)
    }

    /// The color the selected layer's ranges measure at a point.
    func sampleColor(at point: NormalizedPoint) -> (L: Double, a: Double, b: Double)? {
        guard let rgb = sampleLinearRGB(at: point) else { return nil }
        return ColorMath.linearToOklab(max(rgb.r, 0), max(rgb.g, 0), max(rgb.b, 0))
    }

    /// Linear sRGB at a point, averaged over 5 × 5 pixels, of what the selected layer's
    /// ranges measure (`GradeGraph.maskInput`): the photo before the film LUT, glow,
    /// vignette and grain, with the layers before this one applied. Sampling the
    /// finished photo picked a different value from the one the mask then looked for.
    func sampleLinearRGB(at point: NormalizedPoint) -> (r: Double, g: Double, b: Double)? {
        guard let source = tonePickSource, let layer = selectedMaskID else { return nil }
        let image = GradeGraph.maskInput(recipe, layer: layer, base: source.image, inputs: source.inputs)
        let extent = image.extent
        let rect = CGRect(x: extent.minX + point.x * extent.width - 2, y: extent.minY + (1 - point.y) * extent.height - 2, width: 5, height: 5)
        var pixels = [Float](repeating: 0, count: 25 * 4)
        pixels.withUnsafeMutableBytes { raw in
            RenderContext.shared.render(image, toBitmap: raw.baseAddress!, rowBytes: 5 * 16, bounds: rect, format: .RGBAf,
                                        colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        }
        let r = (0..<25).map { Double(pixels[$0 * 4]) }.reduce(0, +) / 25
        let g = (0..<25).map { Double(pixels[$0 * 4 + 1]) }.reduce(0, +) / 25
        let b = (0..<25).map { Double(pixels[$0 * 4 + 2]) }.reduce(0, +) / 25
        return (r, g, b)
    }

    // MARK: AI

    func computeMissingAIMasks() {
        for shape in Set(masks.flatMap(\.components).map(\.shape).filter(\.isAI)) { computeAIIfNeeded(shape) }
    }

    func computeAIIfNeeded(_ shape: MaskShape) {
        // Every depth range shares one depth map, so track the map, not the range.
        let shape = AIMaskStore.canonical(shape)
        guard shape.isAI, let store = aiStore, !store.hasMask(for: shape), !computingAI.contains(shape) else { return }
        // Empty object selections wait for a tap.
        if case .object(let seeds) = shape, seeds.isEmpty { return }
        guard let session else { return }
        computingAI.insert(shape)
        aiFailures[shape] = nil
        let source = session.original
        let analysisStage = recipe.analysisStage
        let label = shape == .depthMap ? "Measuring depth" : shape.isAIKind ? "Finding \(shape.displayName.lowercased())" : "Selecting object"
        let remote = app.remoteLibrary, recipe = self.recipe
        let task = app.jobs.run(label, detail: remote.map { "On \($0.displayName)" } ?? filename) { _ in
            if let remote {
                // The device with the photo runs Vision and sends the mask back.
                try await remote.computeAIMasks(session, recipe: recipe, into: store)
                return
            }
            let decoded = try await RawDecoder.shared.decode(source, rawStage: analysisStage, longEdge: 2560)
            try await store.compute(shape, base: decoded.image)
        }
        aiMaskTasks[shape] = task
        Task {
            var computed = false
            do {
                try await task.value
                computed = true
            } catch is CancellationError {
            } catch {
                aiFailures[shape] = error.localizedDescription
                app.showToast(error.localizedDescription)
            }
            aiMaskTasks.removeValue(forKey: shape)
            computingAI.remove(shape)
            requestRender()
            // Lens corrections changed while this ran: it went into the old geometry's
            // store, and the shape was skipped for the new one as already computing.
            if computed { computeMissingAIMasks() }
        }
    }

    /// Whether a new mask can start from `shape` here. Sky and object masks are left out
    /// where their model runs out of memory (`ModelGuard`), unless a remote library's
    /// device computes them.
    func canCreate(_ shape: MaskShape) -> Bool {
        app.remoteLibrary != nil || AIMaskStore.canCompute(shape)
    }

    func aiStatus(_ shape: MaskShape) -> String? {
        guard shape.isAI else { return nil }
        let shape = AIMaskStore.canonical(shape)
        if computingAI.contains(shape) { return "Analyzing…" }
        if let failure = aiFailures[shape] { return failure }
        if case .object(let seeds) = shape, seeds.isEmpty { return "Tap the photo to select an object" }
        return aiStore?.hasMask(for: shape) == true ? nil : "Not analyzed yet"
    }
}

extension MaskShape {
    var isAIKind: Bool {
        if case .ai = self { return true }
        return false
    }

    var isBrush: Bool {
        if case .brush = self { return true }
        return false
    }
}
