import Foundation

extension SourceInfo {
    /// The preset matching how the photo was shot: its Sony Creative Look with the
    /// camera's own adjustments on top, or its Fujifilm film simulation.
    public var cameraLook: Preset? {
        if let sonyLook, let preset = SonyLooks.cameraPreset(for: sonyLook) { return preset }
        return filmSimulation.flatMap(FilmSimulations.preset(named:))
    }

    /// The built-in look the camera used, to badge its tile.
    public var cameraLookTile: Preset.ID? {
        if let look = sonyLook?.look { return SonyLooks.preset(code: look)?.id }
        return filmSimulation.flatMap(FilmSimulations.preset(named:))?.id
    }
}

/// Sony Creative Looks: built-in presets with the same names, and the look an ARW was
/// shot with, read from Sony's maker notes, so an edit can start from the camera's look.
///
/// The presets are approximations built from this app's own controls, fitted to what the
/// cameras make of the same RAWs (see `CameraLook`). They are not Sony's rendering.
public enum SonyLooks {
    public static let collection = "Sony"

    private static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0002-%012d", n))! }

    private static func preset(_ n: Int, _ code: String, _ look: CameraLook) -> Preset {
        var preset = Preset(id: id(n), name: code, groups: [.light, .color, .grade, .effects], params: look.params, isBuiltIn: true)
        preset.collection = collection
        return preset
    }

    /// In the order the camera lists them, named by the camera's codes.
    public static let presets: [Preset] = [
        preset(1, "ST", CameraLook(
            light: .init(exposure: 0, contrast: -14, highlights: 1, shadows: 10, whites: -2, blacks: 4),
            curves: .init(
                main: [0.028, 0.086, 0.17, 0.308, 0.456, 0.614, 0.78, 0.888, 1],
                red: [0, 0.088, 0.184, 0.33, 0.476, 0.626, 0.78, 0.876, 0.966],
                green: [0.006, 0.094, 0.19, 0.338, 0.488, 0.638, 0.79, 0.888, 0.98],
                blue: [0.006, 0.096, 0.194, 0.344, 0.494, 0.65, 0.806, 0.906, 1],
                luma: [0, 0.108, 0.204, 0.34, 0.476, 0.63, 0.798, 0.9, 1]
            ),
            saturation: -7, vibrance: -15,
            hues: [-4, -15, -11, -4, -9, -21, -9, -26],
            saturations: [-3, 15, 25, 8, 12, 15, 1, -6],
            luminances: [-8, -7, -8, -12, 7, 5, 10, 10],
            wheels: .init(shadows: .init(0.03, -0.006, -25), midtones: .init(0.078, 0.02, 62), highlights: .init(0.066, 0.052, 9),
                          blending: 48, balance: -18)
        )),
        preset(2, "PT", CameraLook(
            light: .init(exposure: 0, contrast: -15, highlights: -6, shadows: 18, whites: -7, blacks: 2),
            curves: .init(
                main: [0.024, 0.084, 0.166, 0.314, 0.468, 0.624, 0.782, 0.898, 1],
                red: [0.002, 0.094, 0.196, 0.34, 0.482, 0.626, 0.79, 0.89, 0.974],
                green: [0.004, 0.096, 0.196, 0.344, 0.488, 0.634, 0.796, 0.898, 0.986],
                blue: [0.002, 0.094, 0.196, 0.346, 0.488, 0.638, 0.808, 0.914, 1],
                luma: [0.006, 0.108, 0.196, 0.33, 0.474, 0.642, 0.81, 0.908, 0.998]
            ),
            saturation: -9, vibrance: -8,
            hues: [-1, -10, -6, -6, -6, -18, -12, -22],
            saturations: [-6, 15, 29, 5, 12, 16, -12, -13],
            luminances: [-5, -5, -5, -6, 6, 5, 9, 9],
            wheels: .init(shadows: .init(0.006, -0.016, -25), midtones: .init(0.052, -0.012, 51), highlights: .init(0.056, 0.04, 6),
                          blending: 47, balance: -24)
        )),
        preset(3, "NT", CameraLook(
            light: .init(exposure: -0.03, contrast: -8, highlights: -6, shadows: 11, whites: -4, blacks: 0),
            curves: .init(
                main: [0.028, 0.094, 0.2, 0.336, 0.476, 0.628, 0.79, 0.894, 1],
                red: [0.004, 0.094, 0.178, 0.332, 0.486, 0.64, 0.796, 0.898, 1],
                green: [0.014, 0.104, 0.188, 0.342, 0.496, 0.646, 0.794, 0.892, 0.99],
                blue: [0.008, 0.098, 0.182, 0.338, 0.492, 0.644, 0.798, 0.898, 0.998],
                luma: [0, 0.102, 0.198, 0.34, 0.488, 0.648, 0.802, 0.898, 1]
            ),
            saturation: -17, vibrance: -21,
            hues: [8, -5, -20, -6, -5, -11, 11, -24],
            saturations: [-10, 13, 25, 6, 4, 0, -3, -11],
            luminances: [-1, -3, -5, -11, 7, 11, 13, 12],
            wheels: .init(shadows: .init(0.036, -0.038, -33), midtones: .init(0.048, -0.03, 39), highlights: .init(-0.024, 0.016, 10),
                          blending: 54, balance: -40)
        )),
        preset(4, "VV", CameraLook(
            light: .init(exposure: -0.09, contrast: -17, highlights: -2, shadows: 0, whites: 6, blacks: 4),
            curves: .init(
                main: [0.024, 0.1, 0.166, 0.294, 0.462, 0.632, 0.794, 0.9, 1],
                red: [0, 0.038, 0.152, 0.322, 0.468, 0.63, 0.788, 0.882, 0.95],
                green: [0.004, 0.05, 0.162, 0.332, 0.478, 0.64, 0.8, 0.894, 0.966],
                blue: [0.004, 0.052, 0.17, 0.352, 0.502, 0.668, 0.832, 0.928, 1],
                luma: [0.006, 0.134, 0.236, 0.36, 0.482, 0.632, 0.798, 0.902, 1]
            ),
            saturation: -1, vibrance: -18,
            hues: [-10, -24, -6, -3, -10, -16, -12, -37],
            saturations: [-2, 8, 21, 16, 19, 14, 1, 6],
            luminances: [-9, -10, -10, -7, 11, 6, 6, 9],
            wheels: .init(shadows: .init(0.084, -0.018, -29), midtones: .init(0.098, 0.072, 69), highlights: .init(0.1, 0.09, 14),
                          blending: 41, balance: -26)
        )),
        preset(5, "VV2", CameraLook(
            light: .init(exposure: -0.19, contrast: -14, highlights: 1, shadows: -4, whites: 7, blacks: 5),
            curves: .init(
                main: [0.024, 0.106, 0.194, 0.39, 0.546, 0.68, 0.798, 0.878, 1],
                red: [0.01, 0.084, 0.192, 0.338, 0.5, 0.648, 0.79, 0.862, 0.946],
                green: [0.014, 0.086, 0.202, 0.36, 0.532, 0.684, 0.826, 0.9, 0.986],
                blue: [0.002, 0.072, 0.194, 0.358, 0.53, 0.688, 0.84, 0.918, 1],
                luma: [0, 0.158, 0.262, 0.376, 0.482, 0.62, 0.814, 0.928, 1]
            ),
            saturation: 0, vibrance: -22,
            hues: [4, -5, -9, -4, 23, -16, -39, -45],
            saturations: [-1, 24, 32, 23, 16, 23, -9, 2],
            luminances: [-10, -10, -8, -1, 7, 11, 12, 8],
            wheels: .init(shadows: .init(0.002, -0.114, -45), midtones: .init(0.128, -0.052, 90), highlights: .init(0.146, 0.06, 14),
                          blending: 40, balance: -32)
        )),
        preset(6, "FL", CameraLook(
            light: .init(exposure: -0.46, contrast: 16, highlights: 14, shadows: -16, whites: 32, blacks: 1),
            curves: .init(
                main: [0.01, 0.088, 0.224, 0.422, 0.592, 0.738, 0.832, 0.89, 0.986],
                red: [0, 0.112, 0.204, 0.362, 0.524, 0.684, 0.816, 0.882, 0.984],
                green: [0.01, 0.118, 0.21, 0.372, 0.538, 0.694, 0.826, 0.89, 0.988],
                blue: [0.016, 0.128, 0.224, 0.39, 0.556, 0.714, 0.846, 0.91, 1],
                luma: [0, 0.166, 0.28, 0.396, 0.502, 0.626, 0.79, 0.926, 1]
            ),
            saturation: -12, vibrance: -20,
            hues: [25, -8, -31, 43, 8, -91, -72, -16],
            saturations: [6, 17, -6, 7, 39, 11, -26, -40],
            luminances: [-6, -8, -10, -7, 12, 16, 13, 13],
            wheels: .init(shadows: .init(0.07, 0.04, -45), midtones: .init(0.08, 0.05, 84), highlights: .init(0.046, 0.042, 24),
                          blending: 45, balance: -38)
        )),
        preset(7, "IN", CameraLook(
            light: .init(exposure: -0.15, contrast: 2, highlights: -4, shadows: -23, whites: 9, blacks: 3),
            curves: .init(
                main: [0.076, 0.158, 0.268, 0.446, 0.584, 0.692, 0.798, 0.876, 0.958],
                red: [0.034, 0.118, 0.224, 0.388, 0.54, 0.684, 0.812, 0.874, 0.976],
                green: [0.004, 0.098, 0.222, 0.404, 0.562, 0.698, 0.818, 0.882, 0.982],
                blue: [0.054, 0.148, 0.254, 0.418, 0.572, 0.714, 0.838, 0.9, 1],
                luma: [0, 0.126, 0.24, 0.366, 0.478, 0.62, 0.808, 0.918, 1]
            ),
            saturation: -4, vibrance: -20,
            hues: [27, -19, -38, 19, 0, -73, -31, 1],
            saturations: [2, 29, -13, -19, 22, 1, -30, -30],
            luminances: [-4, -6, -7, -7, 9, 10, 11, 7],
            wheels: .init(shadows: .init(0.074, 0.21, -13), midtones: .init(0.106, -0.012, 53), highlights: .init(0.048, 0.046, 4),
                          blending: 40, balance: -11)
        )),
        preset(8, "SH", CameraLook(
            light: .init(exposure: -0.04, contrast: -16, highlights: 3, shadows: 20, whites: -11, blacks: 8),
            curves: .init(
                main: [0.052, 0.106, 0.216, 0.384, 0.538, 0.69, 0.832, 0.904, 0.988],
                red: [0.002, 0.118, 0.206, 0.358, 0.516, 0.662, 0.808, 0.902, 0.992],
                green: [0.012, 0.126, 0.214, 0.366, 0.522, 0.668, 0.814, 0.91, 0.998],
                blue: [0.006, 0.124, 0.214, 0.368, 0.518, 0.662, 0.804, 0.896, 0.982],
                luma: [0.064, 0.228, 0.328, 0.466, 0.604, 0.722, 0.816, 0.872, 0.914]
            ),
            saturation: -15, vibrance: -29,
            hues: [30, -18, -20, -8, -81, -38, -14, -19],
            saturations: [-10, 1, 2, 19, 35, 9, 7, -27],
            luminances: [-1, -6, -4, -1, 9, 9, 12, 4],
            wheels: .init(shadows: .init(0.036, -0.064, 8), midtones: .init(0.054, -0.008, -9), highlights: .init(0.012, -0.044, 3),
                          blending: 50, balance: -7)
        )),
        preset(9, "BW", CameraLook(
            light: .init(exposure: -0.55, contrast: -2, highlights: 13, shadows: 14, whites: 2, blacks: 9),
            curves: .init(
                main: [0.062, 0.146, 0.286, 0.436, 0.544, 0.662, 0.766, 0.884, 1],
                red: [0.01, 0.142, 0.206, 0.31, 0.438, 0.576, 0.762, 0.886, 1],
                green: [0.03, 0.128, 0.174, 0.26, 0.378, 0.522, 0.832, 0.92, 0.99],
                blue: [0, 0.008, 0.228, 0.478, 0.704, 0.95, 1, 0.906, 1]
            ),
            saturation: -100, vibrance: 0,
            wheels: .init(shadows: .init(0, 0, -100), midtones: .init(0, 0, 100), highlights: .init(0, 0, 48),
                          blending: 30, balance: -76)
        )),
        preset(10, "SE", CameraLook(
            light: .init(exposure: -0.47, contrast: 3, highlights: 13, shadows: 10, whites: 12, blacks: 17),
            curves: .init(
                main: [0.016, 0.144, 0.286, 0.438, 0.546, 0.67, 0.77, 0.876, 1],
                red: [0.03, 0.126, 0.186, 0.298, 0.426, 0.556, 0.738, 0.874, 1],
                green: [0.004, 0.104, 0.148, 0.244, 0.362, 0.5, 0.784, 0.942, 1],
                blue: [0, 0.066, 0.248, 0.484, 0.71, 0.95, 1, 0.922, 1]
            ),
            saturation: -100, vibrance: 0,
            wheels: .init(shadows: .init(0.562, 0.264, -100), midtones: .init(0.388, 0.192, 100), highlights: .init(0.24, 0.054, 58),
                          blending: 34, balance: -60)
        ))
    ]

    public static func preset(code: String) -> Preset? {
        presets.first { $0.name == code }
    }

    /// The look and adjustments a Sony camera recorded.
    public struct CameraSettings: Sendable, Hashable, Codable {
        /// The Creative Look's code ("FL", "ST"…), or nil for looks without a preset.
        public var look: String?
        /// Creative Look adjustments as the camera shows them: -9...+9, fade 0...9.
        public var contrast = 0
        public var highlights = 0
        public var shadows = 0
        public var fade = 0
        public var saturation = 0
        public var clarity = 0
        /// White balance shift in the camera's steps: positive is amber, and magenta.
        public var amberBlue = 0.0
        public var greenMagenta = 0.0

        public init(look: String?) { self.look = look }

        var adjustments: [(String, Int)] {
            [("Contrast", contrast), ("Highlights", highlights), ("Shadows", shadows),
             ("Fade", fade), ("Saturation", saturation), ("Clarity", clarity)].filter { $0.1 != 0 }
        }

        /// "A+1.5 G0.5": how the camera writes a white balance shift; empty with none.
        public var whiteBalanceShift: String {
            func step(_ value: Double, _ positive: String, _ negative: String) -> String? {
                guard abs(value) >= 0.05 else { return nil }
                let amount = String(format: "%g", (abs(value) * 10).rounded() / 10)
                return value > 0 ? "\(positive)+\(amount)" : "\(negative)\(amount)"
            }
            return [step(amberBlue, "A", "B"), step(greenMagenta, "M", "G")].compactMap { $0 }.joined(separator: " ")
        }

        /// "FL · Contrast +2 · WB A+1.5", for the editor's "Shot as" line.
        public var summary: String {
            var parts = [look ?? "Camera look"]
            // Fade only goes up from 0, so it has no sign.
            parts += adjustments.map { "\($0.0) \($0.1 > 0 && $0.0 != "Fade" ? "+" : "")\($0.1)" }
            if !whiteBalanceShift.isEmpty { parts.append("WB \(whiteBalanceShift)") }
            return parts.joined(separator: " · ")
        }
    }

    /// Reads the look from an ARW's maker notes; nil for other files and unknown looks.
    public static func read(fileAt url: URL) -> CameraSettings? {
        guard ["arw", "srf", "sr2"].contains(url.pathExtension.lowercased()),
              let notes = SonyMakerNote(fileAt: url) else { return nil }
        return settings(from: notes)
    }

    static func settings(from notes: SonyMakerNote) -> CameraSettings? {
        guard let style = notes.strings[0xb020], let look = code(forCreativeStyle: style) else { return nil }
        var settings = CameraSettings(look: look)
        settings.contrast = notes.integer(0x2004) ?? 0
        settings.saturation = notes.integer(0x2005) ?? 0
        settings.shadows = notes.integer(0x2032) ?? 0
        settings.highlights = notes.integer(0x2033) ?? 0
        settings.fade = notes.integer(0x2034) ?? 0
        settings.clarity = notes.integer(0x2036) ?? 0
        if let shift = notes.integers[0x2026], shift.count == 2 {
            settings.amberBlue = Double(shift[0]) / 1000
            settings.greenMagenta = Double(shift[1]) / 1000
        }
        return settings
    }

    /// The Creative Look code for Sony's CreativeStyle string (exiftool's names), or nil
    /// for older Creative Styles we have no preset for.
    static func code(forCreativeStyle style: String) -> String? {
        switch style {
        case "Standard": "ST"
        case "Portrait": "PT"
        case "Neutral": "NT"
        case "Vivid": "VV"
        case "BW": "BW"
        case "Sepia": "SE"
        case "VV2", "FL", "IN", "SH": style
        default: nil
        }
    }

    /// The Fade the camera starts a look at. The presets include it, so only a change from
    /// it counts as an adjustment.
    private static let startingFade = ["IN": 3, "SH": 6]

    /// The look's preset with the camera's adjustments added on top.
    ///
    /// The white balance shift is left out: Sony bakes it into the RAW's as-shot white
    /// balance, which the editor already starts from.
    public static func cameraPreset(for settings: CameraSettings) -> Preset? {
        guard let look = settings.look, let index = presets.firstIndex(where: { $0.name == look }) else { return nil }
        var preset = presets[index]
        func add(_ key: ParamKey, _ amount: Double) {
            guard amount != 0 else { return }
            let current = preset.params[key].flatMap { if case .scalar(let value) = $0 { value } else { nil } } ?? 0
            preset.params[key] = .scalar(min(max(current + amount, -100), 100))
        }
        let fade = settings.fade - startingFade[look, default: 0]
        // Each camera step is worth a few points on this app's -100...100 sliders.
        add(.contrast, Double(settings.contrast) * 5 - Double(fade) * 2)
        add(.highlights, Double(settings.highlights) * 6)
        add(.shadows, Double(settings.shadows) * 6)
        add(.blacks, Double(fade) * 3)
        add(.saturation, Double(settings.saturation) * 6)
        add(.clarity, Double(settings.clarity) * 5)
        // Stable per look, so the editor can tell it's the one already applied.
        preset.id = UUID(uuidString: String(format: "00000000-0000-0000-0003-%012d", index + 1))!
        preset.name = settings.summary
        preset.collection = nil
        return preset
    }
}
