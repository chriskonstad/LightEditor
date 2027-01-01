import Foundation

extension Recipe {
    /// What an edit holds, for the activity trail: how many settings and which tools,
    /// each mask's shapes and adjustments, and the retouch spots by kind. After an
    /// unexpected quit, the report then shows which parts of the pipeline the photo
    /// used. Names only: nothing that identifies the photo.
    ///
    /// "17 settings: Light (Exposure, Highlights), Presence (Clarity), Masks; masks:
    /// Linear gradient (Exposure, Dehaze), Linear gradient (Shadows); retouch: 2 Heal,
    /// 1 Remove (standard)"
    public var trailSummary: String {
        guard !isIdentity else { return "no edits" }
        var parts = [editSummary.isEmpty ? "\(params.count) settings" : "\(params.count) settings: \(editSummary)"]
        let masks = self.masks
        if !masks.isEmpty {
            parts.append("masks: " + masks.map { layer in
                let shapes = layer.components.map(\.shape.displayName).joined(separator: " + ")
                let adjustments = MaskLayer.adjustmentKeys.filter { (layer.adjustments[$0] ?? 0) != 0 }.map(Self.trailName)
                let details = (adjustments.isEmpty ? ["no adjustments"] : adjustments) + (layer.isEnabled ? [] : ["off"])
                return "\(shapes.isEmpty ? "Empty" : shapes) (\(details.joined(separator: ", ")))"
            }.joined(separator: ", "))
        }
        let spots = retouches
        if !spots.isEmpty {
            let kinds = RetouchSpot.Kind.allCases.compactMap { kind -> String? in
                let ofKind = spots.filter { $0.kind == kind }
                guard !ofKind.isEmpty else { return nil }
                guard kind == .remove else { return "\(ofKind.count) \(kind.displayName)" }
                let engines = RemoveEngine.allCases.filter { engine in ofKind.contains { $0.engine == engine } }.map(\.rawValue)
                return "\(ofKind.count) \(kind.displayName) (\(engines.joined(separator: ", ")))"
            }
            parts.append("retouch: " + kinds.joined(separator: ", "))
        }
        return parts.joined(separator: "; ")
    }

    /// A mask adjustment's name, as its slider shows it.
    static func trailName(_ key: ParamKey) -> String {
        switch key {
        case .localTemperature: "Temperature"
        case .localTint: "Tint"
        default: ParamCatalog.spec(for: key)?.label ?? key.rawValue
        }
    }
}
