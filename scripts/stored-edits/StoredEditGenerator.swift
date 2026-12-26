// Writes one edit using everything this version of the recipe can hold, the way the app
// stores it, for scripts/freeze-stored-edits.sh. Built against the tagged version's own
// EditorCore, so the files are what that release really wrote into people's photos.
// StoredEditGenerator-<tag>.swift variants serve older recipe code.
import Foundation
import Testing
@testable import EditorCore

@Test func writeStoredEdit() throws {
    guard let out = ProcessInfo.processInfo.environment["STORED_EDIT_OUT"] else { return }
    var recipe = Recipe(photoID: PhotoID(rawValue: "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"), decoder: .raw9)
    var tick: Int64 = 0
    func stamp() -> HLCStamp {
        tick += 1
        return HLCStamp(millis: 1_760_000_000_000 + tick, counter: 0, node: "stored")
    }
    func uuid(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012X", n))! }

    // Every parameter this version knows, each set away from its default.
    for (index, spec) in ParamCatalog.all.enumerated() {
        switch spec.kind {
        case .scalar(let range, let defaultValue):
            let fraction = [0.2, 0.35, 0.65, 0.8][index % 4]
            var value = ((range.lowerBound + (range.upperBound - range.lowerBound) * fraction) * 1000).rounded() / 1000
            if value == defaultValue { value = range.upperBound }
            recipe.setScalar(spec.key, value, at: stamp())
        case .point:
            recipe.set(spec.key, .point(x: -0.25, y: 0.125), at: stamp())
        case .curve:
            recipe.set(spec.key, .curve([CurvePoint(x: 0, y: 0.05), CurvePoint(x: 0.5, y: 0.55), CurvePoint(x: 1, y: 0.95)]), at: stamp())
        case .lut:
            recipe.set(spec.key, .lut(LUTRef(hash: "abc123", name: "Portra"), amount: 0.75), at: stamp())
        case .crop:
            recipe.set(spec.key, .crop(CropGeometry(
                rect: NormalizedRect(x: 0.05, y: 0.1, width: 0.9, height: 0.8), angle: 1.5, aspect: AspectRatio(3, 2),
                auto: AutoStraighten(method: .horizon, detected: 1.25, tweak: 0.25), quarterTurns: 1
            )), at: stamp())
        case .color:
            recipe.set(spec.key, .color(SRGBColor(red: 1, green: 0.5, blue: 0.25)), at: stamp())
        case .aspect:
            recipe.set(spec.key, .aspect(AspectRatio(4, 5)), at: stamp())
        case .watermark:
            recipe.set(spec.key, .watermark(Watermark(
                text: "© Stored", logo: WatermarkLogo(hash: "5e1f", name: "Studio", format: "pdf"), position: .bottomLeft,
                color: .black, center: NormalizedPoint(x: 0.7, y: 0.85), rotation: -12.5
            )), at: stamp())
        case .quad:
            recipe.set(spec.key, .quad(PerspectiveQuad(
                topLeft: NormalizedPoint(x: 0.05, y: 0.1), topRight: NormalizedPoint(x: 0.9, y: 0.05),
                bottomRight: NormalizedPoint(x: 0.95, y: 0.9), bottomLeft: NormalizedPoint(x: 0.1, y: 0.95)
            )), at: stamp())
        case .mask, .retouch:
            break
        }
    }

    let point = NormalizedPoint(x: 0.25, y: 0.75)
    let stroke = BrushStroke(points: [point, NormalizedPoint(x: 0.5, y: 0.5)], radius: 0.05, feather: 0.25, flow: 0.5, erase: true)
    let shapes: [MaskShape] = [
        .linear(start: point, end: NormalizedPoint(x: 0.75, y: 0.25)),
        .radial(center: point, radiusX: 0.25, radiusY: 0.125, angle: 30, feather: 0.5),
        .brush(strokes: [stroke]),
        .luminance(low: 0.25, high: 0.75, feather: 0.125),
        .color(l: 0.5, a: 0.125, b: -0.0625, range: 0.25),
        .depth(near: 0.2, far: 0.6, feather: 0.15),
    ] + AIMaskKind.allCases.map { .ai(kind: $0) } + [.object(seeds: [point])]
    let components = shapes.enumerated().map { index, shape in
        MaskComponent(
            id: uuid(0x100 + index), operation: index.isMultiple(of: 2) ? .add : .subtract, inverted: index == 1, shape: shape,
            transform: shape.isMovable ? MaskTransform(
                pivot: NormalizedPoint(x: 0.5, y: 0.5), center: NormalizedPoint(x: 0.625, y: 0.375), scaleX: 1.5, scaleY: 0.75, angle: 30
            ) : nil
        )
    }
    recipe.setMask(MaskLayer(
        id: uuid(1), name: "Everything", order: 1, components: components,
        adjustments: Dictionary(uniqueKeysWithValues: MaskLayer.adjustmentKeys.enumerated().map { ($1, Double($0 + 1)) }),
        amount: 0.75, isEnabled: false
    ), at: stamp())
    for (index, kind) in RetouchSpot.Kind.allCases.enumerated() {
        recipe.setRetouch(RetouchSpot(
            id: uuid(0x200 + index), order: Double(index + 1), kind: kind, strokes: [stroke],
            sourceOffset: kind.needsSource ? NormalizedPoint(x: 0.125, y: -0.125) : nil,
            opacity: 0.75, engine: RemoveEngine.allCases[index % RemoveEngine.allCases.count], variation: index
        ), at: stamp())
    }
    // A reset: a stamp and no value.
    let reset = ParamCatalog.all.first { $0.range != nil }!.key
    recipe.set(reset, nil, at: stamp())

    // Each parameter's default then: an edit that never touched a slider relies on it.
    var defaults: [String: Any] = [:]
    for spec in ParamCatalog.all {
        if case .scalar(_, let value) = spec.kind { defaults[spec.key.rawValue] = value.map { $0 as Any } ?? NSNull() }
    }
    let catalog: [String: Any] = [
        "scalarDefaults": defaults,
        "parameters": ParamCatalog.all.map(\.key.rawValue).sorted(),
        "maskAdjustments": MaskLayer.adjustmentKeys.map(\.rawValue).sorted(),
    ]
    try JSONSerialization.data(withJSONObject: catalog, options: [.sortedKeys, .prettyPrinted])
        .write(to: URL(fileURLWithPath: out).appending(path: "catalog.json"))

    let json = try RecipeCodec.encode(recipe)
    try json.write(to: URL(fileURLWithPath: out).appending(path: "everything.json"))
    try AdjustmentFormat.encode(recipe).write(to: URL(fileURLWithPath: out).appending(path: "everything.adjustmentdata"))
    try "\(AdjustmentFormat.identifier) \(AdjustmentFormat.version)\n".write(
        to: URL(fileURLWithPath: out).appending(path: "format.txt"), atomically: true, encoding: .utf8)
}
