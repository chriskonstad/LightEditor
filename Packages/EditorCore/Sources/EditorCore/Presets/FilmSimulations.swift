import Foundation
import ImageIO

/// Fujifilm film simulations: built-in presets with the same names, and detection
/// of the simulation a RAF (or Fuji JPEG) was shot with.
///
/// The presets are approximations built from this app's own controls, fitted to what an
/// X-T5 makes of the same RAWs (see `CameraLook`); Sony RAWs get their own version
/// (`Preset.fitted(to:)`). They are not Fujifilm's rendering, and
/// the names are Fujifilm's trademarks, used only to say which look they aim for.
public enum FilmSimulations {
    public static let collection = "Fujifilm"

    private static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0001-%012d", n))! }

    static func preset(_ n: Int, _ name: String, _ look: CameraLook) -> Preset {
        var preset = Preset(id: id(n), name: name, groups: [.light, .color, .grade, .effects], params: look.params, isBuiltIn: true)
        preset.collection = collection
        return preset
    }

    public static let presets: [Preset] = [
        preset(1, "Provia", CameraLook(
            light: .init(exposure: 0.05, contrast: -9, highlights: 3, shadows: 1, whites: -7, blacks: 3),
            curves: .init(
                main: [0.032, 0.088, 0.17, 0.306, 0.45, 0.604, 0.768, 0.874, 1],
                red: [0.002, 0.072, 0.168, 0.322, 0.472, 0.62, 0.784, 0.898, 1],
                green: [0, 0.074, 0.168, 0.314, 0.46, 0.616, 0.778, 0.896, 1],
                blue: [0.03, 0.102, 0.196, 0.344, 0.49, 0.634, 0.786, 0.896, 0.99],
                luma: [0, 0.146, 0.27, 0.424, 0.568, 0.71, 0.852, 0.932, 1]
            ),
            saturation: -19, vibrance: 0,
            hues: [-12, -11, -19, -3, -14, -22, -26, -19],
            saturations: [-2, 5, 4, 7, 5, -7, -14, -17],
            luminances: [-3, -5, -11, -13, -1, 11, 6, 11],
            wheels: .init(shadows: .init(0.102, 0.122, -46), midtones: .init(0.058, 0.126, 12), highlights: .init(-0.02, -0.002, 2),
                          blending: 49, balance: -13)
        )),
        preset(2, "Velvia", CameraLook(
            light: .init(exposure: 0.03, contrast: -10, highlights: 2, shadows: 20, whites: 0, blacks: -1),
            curves: .init(
                main: [0.022, 0.088, 0.16, 0.294, 0.436, 0.582, 0.75, 0.878, 1],
                red: [0.008, 0.038, 0.13, 0.3, 0.454, 0.604, 0.784, 0.906, 1],
                green: [0.004, 0.032, 0.124, 0.292, 0.444, 0.596, 0.768, 0.896, 1],
                blue: [0.008, 0.038, 0.132, 0.31, 0.464, 0.616, 0.8, 0.916, 0.996],
                luma: [0, 0.146, 0.268, 0.432, 0.588, 0.718, 0.85, 0.922, 1]
            ),
            saturation: -16, vibrance: 8,
            hues: [-3, 11, -8, -4, -5, 4, -14, -28],
            saturations: [-3, 10, 12, 10, -5, 0, 2, -13],
            luminances: [-2, -2, -7, -11, 0, 10, 3, 7],
            wheels: .init(shadows: .init(-0.072, 0.032, -43), midtones: .init(0.034, 0.112, 23), highlights: .init(-0.072, 0.07, 8),
                          blending: 48, balance: -13)
        )),
        preset(3, "Astia", CameraLook(
            light: .init(exposure: -0.32, contrast: -13, highlights: 7, shadows: 21, whites: -7, blacks: 9),
            curves: .init(
                main: [0.026, 0.074, 0.156, 0.318, 0.48, 0.62, 0.77, 0.912, 1],
                red: [0.006, 0.068, 0.154, 0.288, 0.424, 0.584, 0.758, 0.852, 1],
                green: [0, 0.072, 0.154, 0.282, 0.414, 0.59, 0.794, 0.898, 0.982],
                blue: [0.056, 0.128, 0.224, 0.38, 0.532, 0.708, 0.892, 0.974, 1],
                luma: [0, 0.134, 0.256, 0.434, 0.588, 0.714, 0.83, 0.906, 1]
            ),
            saturation: -22, vibrance: 4,
            hues: [-26, -29, -12, 11, 10, -16, -23, -19],
            saturations: [-3, -9, -11, 0, 11, 3, -4, -9],
            luminances: [-1, -3, -5, -6, -4, 6, 2, 2],
            wheels: .init(shadows: .init(0.21, 0.272, -41), midtones: .init(0.302, 0.444, 45), highlights: .init(0.248, 0.204, 44),
                          blending: 51, balance: -49)
        )),
        preset(4, "Classic Chrome", CameraLook(
            light: .init(exposure: -0.03, contrast: 9, highlights: -4, shadows: -20, whites: 4, blacks: -7),
            curves: .init(
                main: [0.024, 0.114, 0.192, 0.336, 0.478, 0.626, 0.776, 0.874, 1],
                red: [0, 0.058, 0.184, 0.354, 0.526, 0.682, 0.832, 0.928, 1],
                green: [0, 0.058, 0.166, 0.314, 0.472, 0.626, 0.77, 0.868, 0.942],
                blue: [0.038, 0.098, 0.206, 0.358, 0.508, 0.642, 0.772, 0.856, 0.924],
                luma: [0, 0.158, 0.27, 0.394, 0.52, 0.662, 0.816, 0.916, 0.99]
            ),
            saturation: -28, vibrance: 0,
            hues: [-8, -23, -34, -1, -8, -44, -39, -11],
            saturations: [7, 9, 3, 0, 10, -10, -21, -20],
            luminances: [0, -5, -14, -12, 0, 19, 11, 10],
            wheels: .init(shadows: .init(0.138, 0.15, -47), midtones: .init(-0.172, 0.116, 34), highlights: .init(-0.194, -0.016, 25),
                          blending: 59, balance: -2)
        )),
        preset(5, "Classic Neg.", CameraLook(
            light: .init(exposure: -0.24, contrast: 17, highlights: 15, shadows: -26, whites: 22, blacks: 10),
            curves: .init(
                main: [0.01, 0.106, 0.184, 0.334, 0.512, 0.67, 0.798, 0.886, 1],
                red: [0.008, 0.066, 0.18, 0.372, 0.546, 0.718, 0.868, 0.936, 1],
                green: [0, 0.064, 0.166, 0.312, 0.458, 0.618, 0.784, 0.886, 0.956],
                blue: [0.052, 0.112, 0.22, 0.376, 0.508, 0.636, 0.782, 0.866, 0.93],
                luma: [0, 0.188, 0.306, 0.446, 0.572, 0.698, 0.846, 0.942, 0.998]
            ),
            saturation: -44, vibrance: -2,
            hues: [32, -5, -8, 43, 37, -15, 9, 59],
            saturations: [32, 33, 8, 4, 29, -12, -25, -13],
            luminances: [-2, -10, -22, -14, 5, 37, 23, 16],
            wheels: .init(shadows: .init(0.098, 0.21, -59), midtones: .init(-0.236, 0.08, 11), highlights: .init(-0.098, -0.018, 16),
                          blending: 51, balance: -14)
        )),
        preset(6, "Nostalgic Neg.", CameraLook(
            light: .init(exposure: 0.04, contrast: -19, highlights: -5, shadows: 13, whites: 1, blacks: 15),
            curves: .init(
                main: [0.026, 0.104, 0.182, 0.332, 0.478, 0.626, 0.776, 0.88, 1],
                red: [0.002, 0.064, 0.19, 0.334, 0.482, 0.63, 0.772, 0.862, 0.924],
                green: [0.008, 0.058, 0.188, 0.318, 0.442, 0.586, 0.758, 0.88, 0.97],
                blue: [0.038, 0.09, 0.224, 0.386, 0.54, 0.678, 0.82, 0.914, 1],
                luma: [0, 0.118, 0.206, 0.36, 0.514, 0.664, 0.812, 0.906, 0.992]
            ),
            saturation: -31, vibrance: 5,
            hues: [9, -17, -14, 8, 4, -39, -42, 5],
            saturations: [7, 12, 8, 19, 27, 7, -9, -18],
            luminances: [-7, -12, -14, -11, -2, 12, 6, 3],
            wheels: .init(shadows: .init(0.122, 0.126, -23), midtones: .init(0.22, 0.348, 61), highlights: .init(0.188, 0.06, 8),
                          blending: 49, balance: -77)
        )),
        preset(7, "Pro Neg. Hi", CameraLook(
            light: .init(exposure: 0.03, contrast: 0, highlights: -2, shadows: -7, whites: 0, blacks: -15),
            curves: .init(
                main: [0.018, 0.072, 0.16, 0.314, 0.466, 0.612, 0.768, 0.876, 1],
                red: [0, 0.09, 0.19, 0.336, 0.472, 0.62, 0.786, 0.904, 1],
                green: [0, 0.09, 0.186, 0.326, 0.458, 0.612, 0.772, 0.896, 1],
                blue: [0.026, 0.118, 0.214, 0.358, 0.492, 0.632, 0.79, 0.906, 0.992],
                luma: [0, 0.148, 0.266, 0.41, 0.554, 0.704, 0.846, 0.934, 1]
            ),
            saturation: -24, vibrance: 0,
            hues: [-22, -8, -22, -14, -24, -14, -25, -34],
            saturations: [-3, 4, 12, 10, 0, -4, -4, -10],
            luminances: [-4, -5, -12, -12, -1, 12, 6, 11],
            wheels: .init(shadows: .init(0.09, 0.122, -60), midtones: .init(0.06, 0.138, 19), highlights: .init(-0.046, 0.018, 4),
                          blending: 51, balance: -6)
        )),
        preset(8, "Pro Neg. Std", CameraLook(
            light: .init(exposure: 0.02, contrast: -16, highlights: 3, shadows: 6, whites: 5, blacks: 14),
            curves: .init(
                main: [0.07, 0.116, 0.208, 0.336, 0.472, 0.614, 0.77, 0.878, 1],
                red: [0, 0.102, 0.184, 0.342, 0.488, 0.634, 0.788, 0.894, 1],
                green: [0.002, 0.12, 0.198, 0.34, 0.474, 0.626, 0.78, 0.894, 1],
                blue: [0.084, 0.172, 0.244, 0.388, 0.526, 0.668, 0.806, 0.898, 0.994],
                luma: [0, 0.046, 0.19, 0.366, 0.52, 0.676, 0.834, 0.928, 1]
            ),
            saturation: -25, vibrance: 2,
            hues: [-25, -14, -12, -11, -24, -21, -28, -33],
            saturations: [3, 2, 11, 17, 8, -2, -1, -3],
            luminances: [-5, -7, -11, -9, 0, 13, 7, 9],
            wheels: .init(shadows: .init(0.144, 0.14, -41), midtones: .init(0.098, 0.19, 28), highlights: .init(-0.004, -0.014, -2),
                          blending: 53, balance: -57)
        )),
        preset(9, "Eterna", CameraLook(
            light: .init(exposure: -0.01, contrast: -15, highlights: 1, shadows: -7, whites: 11, blacks: 19),
            curves: .init(
                main: [0.078, 0.14, 0.22, 0.364, 0.498, 0.638, 0.784, 0.88, 1],
                red: [0, 0.086, 0.198, 0.348, 0.506, 0.652, 0.8, 0.906, 1],
                green: [0.026, 0.12, 0.216, 0.334, 0.468, 0.604, 0.754, 0.866, 0.964],
                blue: [0.1, 0.172, 0.27, 0.4, 0.542, 0.678, 0.816, 0.91, 0.994],
                luma: [0, 0.048, 0.188, 0.342, 0.478, 0.618, 0.78, 0.89, 1]
            ),
            saturation: -29, vibrance: 1,
            hues: [-13, -18, -10, -4, -21, -19, -26, -16],
            saturations: [7, 2, 12, 17, 10, -6, -3, -1],
            luminances: [-4, -9, -10, -6, 3, 18, 8, 5],
            wheels: .init(shadows: .init(0.17, 0.134, -35), midtones: .init(0.054, 0.302, 58), highlights: .init(-0.112, 0.058, 6),
                          blending: 63, balance: -53)
        )),
        preset(10, "Eterna Bleach Bypass", CameraLook(
            light: .init(exposure: -0.09, contrast: 18, highlights: 2, shadows: -41, whites: 13, blacks: -3),
            curves: .init(
                main: [0.024, 0.106, 0.214, 0.37, 0.526, 0.678, 0.814, 0.902, 1],
                red: [0.022, 0.11, 0.2, 0.37, 0.532, 0.682, 0.836, 0.922, 1],
                green: [0, 0.088, 0.174, 0.332, 0.486, 0.638, 0.794, 0.882, 0.966],
                blue: [0.04, 0.13, 0.216, 0.366, 0.514, 0.658, 0.802, 0.884, 0.954],
                luma: [0, 0.168, 0.26, 0.366, 0.47, 0.61, 0.81, 0.926, 1]
            ),
            saturation: -59, vibrance: 0,
            hues: [-8, -8, -19, -2, -10, -39, -7, 0],
            saturations: [21, 25, 17, 4, 3, -17, -21, -14],
            luminances: [-13, -18, -24, -15, 6, 28, 27, 25],
            wheels: .init(shadows: .init(0.038, 0.134, -45), midtones: .init(-0.082, 0.028, 73), highlights: .init(-0.06, 0, 12),
                          blending: 44, balance: -40)
        )),
        preset(11, "Reala Ace", CameraLook(
            light: .init(exposure: 0.03, contrast: -2, highlights: 4, shadows: 0, whites: -6, blacks: -8),
            curves: .init(
                main: [0.018, 0.08, 0.178, 0.332, 0.482, 0.632, 0.784, 0.882, 1],
                red: [0.004, 0.1, 0.198, 0.346, 0.492, 0.636, 0.79, 0.904, 1],
                green: [0, 0.096, 0.192, 0.334, 0.478, 0.628, 0.776, 0.89, 0.992],
                blue: [0.012, 0.11, 0.21, 0.354, 0.5, 0.644, 0.796, 0.908, 1],
                luma: [0, 0.138, 0.248, 0.412, 0.58, 0.736, 0.864, 0.934, 0.998]
            ),
            saturation: -25, vibrance: 3,
            hues: [-15, -10, -19, -16, -22, -19, -31, -31],
            saturations: [3, 12, 14, 16, 2, 1, -2, -12],
            luminances: [-3, -6, -14, -15, -6, 4, 4, 12],
            wheels: .init(shadows: .init(0.034, 0.064, -10), midtones: .init(0.024, 0.11, -22), highlights: .init(-0.02, 0.056, 5),
                          blending: 51, balance: -14)
        )),
        preset(12, "Acros", CameraLook(
            light: .init(exposure: -0.03, contrast: -24, highlights: -2, shadows: 14, whites: -6, blacks: 2),
            curves: .init(
                main: [0, 0.134, 0.262, 0.404, 0.51, 0.616, 0.762, 0.892, 1],
                red: [0.026, 0.1, 0.184, 0.296, 0.428, 0.582, 0.74, 0.888, 1],
                green: [0.05, 0.096, 0.17, 0.272, 0.4, 0.554, 0.75, 0.918, 0.98],
                blue: [0, 0.03, 0.234, 0.472, 0.7, 0.95, 1, 0.934, 1]
            ),
            saturation: -100, vibrance: 0,
            wheels: .init(shadows: .init(0, 0, -90), midtones: .init(0, 0, 100), highlights: .init(0, 0, 14),
                          blending: 28, balance: -83),
            grain: (amount: 22, size: 20)
        )),
        preset(13, "Monochrome", CameraLook(
            light: .init(exposure: -0.1, contrast: -23, highlights: 3, shadows: 14, whites: -6, blacks: 5),
            curves: .init(
                main: [0, 0.16, 0.274, 0.406, 0.51, 0.618, 0.758, 0.888, 1],
                red: [0.026, 0.1, 0.182, 0.298, 0.428, 0.58, 0.75, 0.894, 1],
                green: [0.05, 0.088, 0.164, 0.268, 0.398, 0.548, 0.766, 0.928, 0.908],
                blue: [0, 0.026, 0.224, 0.474, 0.702, 0.95, 1, 0.932, 1]
            ),
            saturation: -100, vibrance: 0,
            wheels: .init(shadows: .init(0, 0, -76), midtones: .init(0, 0, 100), highlights: .init(0, 0, 20),
                          blending: 31, balance: -78)
        )),
        preset(14, "Sepia", CameraLook(
            light: .init(exposure: 0.21, contrast: -18, highlights: -8, shadows: 4, whites: -55, blacks: -15),
            curves: .init(
                main: [0, 0.112, 0.25, 0.416, 0.536, 0.636, 0.76, 0.846, 1],
                red: [0.068, 0.1, 0.156, 0.27, 0.394, 0.556, 0.75, 0.9, 1],
                green: [0.028, 0.068, 0.142, 0.25, 0.372, 0.53, 0.72, 0.934, 0.994],
                blue: [0, 0.116, 0.28, 0.496, 0.702, 0.95, 1, 0.918, 1]
            ),
            saturation: -100, vibrance: 0,
            wheels: .init(shadows: .init(-0.17, -0.06, 0), midtones: .init(0.536, 0.316, -19), highlights: .init(0.406, 0.238, 100),
                          blending: 48, balance: 95)
        ))
    ]

    /// The preset name for the `FilmSimulation` code Fujifilm writes in EXIF
    /// (exiftool's FilmMode), or nil for codes we don't know.
    public static func name(forCode code: Int) -> String? {
        switch code {
        case 0x000: "Provia"
        case 0x100, 0x110, 0x120, 0x130, 0x300: "Astia"
        case 0x200, 0x400: "Velvia"
        case 0x500: "Pro Neg. Std"
        case 0x501: "Pro Neg. Hi"
        case 0x600: "Classic Chrome"
        case 0x700: "Eterna"
        case 0x800: "Classic Neg."
        case 0x900: "Eterna Bleach Bypass"
        case 0xA00: "Nostalgic Neg."
        case 0xB00: "Reala Ace"
        default: nil
        }
    }

    /// Reads the film simulation from image metadata, if the camera recorded one.
    public static func detect(in properties: [CFString: Any]) -> String? {
        // Look up by string: CFString-keyed Swift dictionaries don't reliably match
        // keys that came from ImageIO.
        let byName = Dictionary(properties.map { ($0.key as String, $0.value) }, uniquingKeysWith: { first, _ in first })
        guard let style = byName["{PictureStyle}"] as? [String: Any] else { return nil }
        // Each entry is (label, value, default); the label is a string.
        func code(_ key: String) -> Int? {
            guard let entry = style[key] as? [Any] else { return nil }
            if entry.count > 1, let value = entry[1] as? Int { return value }
            return (entry.first as? String).flatMap { Int($0) } ?? entry.first as? Int
        }
        if let monochrome = code("Monochrome"), monochrome != 0 { return "Monochrome" }
        guard let code = code("FilmSimulation") else { return nil }
        return name(forCode: code)
    }

    public static func preset(named name: String) -> Preset? {
        presets.first { $0.name == name }
    }
}
