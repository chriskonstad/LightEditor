import Foundation

/// Built-in presets that aim for the look of popular color and black-and-white
/// negative films, scanned by a lab: their color, tone, grain, softness and glow.
///
/// Each is named after its film. Unlike the camera looks, nothing measured them: each is
/// set by eye from what the film is known for (see docs/spikes/film-stocks.md), with this
/// app's own controls. Film names stay out of App Store text (they're trademarks).
public enum FilmStocks {
    public static let collection = "Film stocks"

    private static func id(_ n: Int) -> UUID { UUID(uuidString: String(format: "00000000-0000-0000-0005-%012d", n))! }

    /// The film's spatial side: grain, softness and glow.
    struct Texture {
        var grain: Double, grainSize: Double, roughness: Double, grainColor: Double
        var softness: Double
        var halation: Double = 0, halationSize: Double = 50
        var bloom: Double = 0, bloomSize: Double = 50, bloomThreshold: Double = 75
    }

    static func preset(_ n: Int, _ name: String, _ look: CameraLook, _ texture: Texture) -> Preset {
        var params = look.params
        func set(_ key: ParamKey, _ value: Double, neutral: Double = 0) {
            if value != neutral { params[key] = .scalar(value) }
        }
        set(.grainAmount, texture.grain)
        set(.grainSize, texture.grainSize, neutral: 25)
        set(.grainRoughness, texture.roughness)
        set(.grainColor, texture.grainColor)
        set(.softness, texture.softness)
        set(.halationAmount, texture.halation)
        set(.halationSize, texture.halationSize, neutral: 50)
        set(.bloomAmount, texture.bloom)
        set(.bloomSize, texture.bloomSize, neutral: 50)
        set(.bloomThreshold, texture.bloomThreshold, neutral: 75)
        var preset = Preset(id: id(n), name: name, groups: [.light, .color, .grade, .effects], params: params, isBuiltIn: true)
        preset.collection = collection
        return preset
    }

    /// Hue angles of the color wheels, in degrees, at a strength 0...1.
    static func wheel(_ hue: Double, _ strength: Double, _ luminance: Double = 0) -> CameraLook.Wheel {
        let angle = hue * .pi / 180
        return .init((cos(angle) * strength * 1000).rounded() / 1000, (sin(angle) * strength * 1000).rounded() / 1000, luminance)
    }

    static let straight = [0, 0.1, 0.2, 0.35, 0.5, 0.65, 0.8, 0.9, 1.0]

    public static let presets: [Preset] = [
        // Kodak Portra 160: the softest and most natural, with very fine grain.
        preset(1, "Portra 160", CameraLook(
            light: .init(exposure: 0.1, contrast: -4, highlights: -23, shadows: 6, whites: -4, blacks: 0),
            curves: .init(
                main: [0.02, 0.092, 0.188, 0.338, 0.492, 0.643, 0.781, 0.873, 1],
                red: [0, 0.1, 0.202, 0.354, 0.508, 0.66, 0.807, 0.903, 1],
                green: straight,
                blue: [0.01, 0.103, 0.2, 0.347, 0.494, 0.641, 0.788, 0.889, 1]
            ),
            saturation: -12, vibrance: 11,
            hues: [6, 0, -6, -22, -8, -9, 0, 0],
            saturations: [-9, -5, -10, -27, -17, -13, -10, -13],
            luminances: [2, 4, 0, -5, -3, -5, 0, 0],
            wheels: .init(shadows: wheel(160, 0.05), midtones: wheel(0, 0), highlights: wheel(0, 0), blending: 50, balance: 0)
        ), Texture(grain: 10, grainSize: 15, roughness: 30, grainColor: 15, softness: 35, halation: 6)),

        // Kodak Portra 400: warm, glowing skin and creamy highlights; the classic portrait film.
        preset(2, "Portra 400", CameraLook(
            light: .init(exposure: 0.1, contrast: 4, highlights: -22, shadows: 0, whites: -6, blacks: -2),
            curves: .init(
                main: [0.015, 0.085, 0.18, 0.333, 0.49, 0.645, 0.785, 0.877, 1],
                red: [0, 0.101, 0.204, 0.358, 0.513, 0.665, 0.811, 0.905, 1],
                green: straight,
                blue: [0.012, 0.102, 0.198, 0.344, 0.49, 0.636, 0.782, 0.884, 1]
            ),
            saturation: -8, vibrance: 11,
            hues: [6, 0, -7, -25, -8, -10, 0, 0],
            saturations: [-5, -4, -6, -23, -13, -7, -5, -12],
            luminances: [2, 4, 0, -7, -4, -6, 0, 0],
            wheels: .init(shadows: wheel(160, 0.06), midtones: wheel(0, 0), highlights: wheel(0, 0), blending: 50, balance: 0)
        ), Texture(grain: 16, grainSize: 22, roughness: 40, grainColor: 20, softness: 40, halation: 10)),

        // Kodak Portra 800: warmer, richer and grainier, for dim light.
        preset(3, "Portra 800", CameraLook(
            light: .init(exposure: 0.05, contrast: 10, highlights: -20, shadows: 0, whites: -5, blacks: -4),
            curves: .init(
                main: [0.012, 0.078, 0.17, 0.325, 0.488, 0.648, 0.79, 0.882, 1],
                red: [0, 0.102, 0.206, 0.362, 0.518, 0.67, 0.815, 0.907, 1],
                green: straight,
                blue: [0.012, 0.1, 0.194, 0.338, 0.483, 0.628, 0.775, 0.877, 1]
            ),
            saturation: -2, vibrance: 8,
            hues: [6, 0, -7, -25, -8, -11, 0, 0],
            saturations: [1, 1, 0, -17, -7, -2, -1, -7],
            luminances: [0, 3, 0, -7, -4, -7, 0, 0],
            wheels: .init(shadows: wheel(165, 0.07), midtones: wheel(40, 0.05), highlights: wheel(0, 0), blending: 50, balance: 0)
        ), Texture(grain: 26, grainSize: 30, roughness: 50, grainColor: 25, softness: 45, halation: 15)),

        // Fujifilm Pro 400H, overexposed as wedding photographers shot it: airy and pastel,
        // with mint greens and soft pink skin.
        preset(4, "Pro 400H", CameraLook(
            light: .init(exposure: 0.3, contrast: -12, highlights: -28, shadows: 8, whites: 1, blacks: 6),
            curves: .init(
                main: [0.035, 0.112, 0.21, 0.358, 0.507, 0.652, 0.785, 0.872, 1],
                red: [0, 0.093, 0.193, 0.343, 0.494, 0.644, 0.797, 0.896, 1],
                green: [0.008, 0.104, 0.204, 0.355, 0.505, 0.654, 0.8, 0.9, 1],
                blue: [0.03, 0.115, 0.211, 0.358, 0.504, 0.65, 0.796, 0.896, 1]
            ),
            saturation: -16, vibrance: 13,
            hues: [-3, -3, 10, 21, 0, -9, 0, 0],
            saturations: [-4, -5, -22, -17, -9, -11, -12, -11],
            luminances: [0, 6, 6, 7, 4, 0, 0, 0],
            wheels: .init(shadows: wheel(165, 0.08), midtones: wheel(0, 0), highlights: wheel(0, 0), blending: 50, balance: 0)
        ), Texture(grain: 16, grainSize: 22, roughness: 40, grainColor: 20, softness: 40, halation: 6)),

        // Kodak Ultramax 400, after a real lab scan of one (docs/spikes/film-stocks.md): deep,
        // olive shadows, rich warm colors and darker greens. The everyday consumer film.
        preset(10, "Ultramax 400", CameraLook(
            light: .init(exposure: -0.05, contrast: 16, highlights: -23, shadows: -11, whites: -11, blacks: -7),
            curves: .init(
                main: [0.015, 0.066, 0.146, 0.298, 0.462, 0.628, 0.776, 0.872, 1],
                red: [0, 0.1, 0.201, 0.352, 0.503, 0.653, 0.8, 0.898, 1],
                green: [0.008, 0.104, 0.203, 0.352, 0.501, 0.65, 0.8, 0.9, 1],
                blue: [0, 0.097, 0.197, 0.35, 0.503, 0.657, 0.811, 0.909, 1]
            ),
            saturation: 1, vibrance: 10,
            hues: [0, 2, 0, -6, 0, 0, 0, 0],
            saturations: [0, 6, 7, -14, -6, 9, 2, -7],
            luminances: [0, 2, 0, -7, -5, -6, 0, 0],
            wheels: .init(shadows: wheel(110, 0.09), midtones: wheel(0, 0), highlights: wheel(0, 0), blending: 50, balance: 0)
        ), Texture(grain: 26, grainSize: 28, roughness: 50, grainColor: 30, softness: 45, halation: 12)),

        // Kodak Gold 200: golden and nostalgic, warm colors up front.
        preset(5, "Gold 200", CameraLook(
            light: .init(exposure: 0, contrast: 10, highlights: -15, shadows: -4, whites: -3, blacks: -5),
            curves: .init(
                main: [0.015, 0.08, 0.172, 0.326, 0.488, 0.647, 0.787, 0.88, 1],
                red: [0, 0.103, 0.206, 0.36, 0.514, 0.665, 0.811, 0.906, 1],
                green: [0, 0.1, 0.2, 0.35, 0.5, 0.65, 0.8, 0.9, 1],
                blue: [0.01, 0.094, 0.188, 0.334, 0.48, 0.626, 0.772, 0.874, 1]
            ),
            saturation: -1, vibrance: 8,
            hues: [5, 2, -5, -22, -8, -7, 0, 0],
            saturations: [4, 5, 8, -14, -8, 1, -1, -9],
            luminances: [0, 3, 3, -4, -3, -7, 0, 0],
            wheels: .init(shadows: wheel(40, 0.05), midtones: wheel(0, 0), highlights: wheel(0, 0), blending: 50, balance: 0)
        ), Texture(grain: 24, grainSize: 30, roughness: 50, grainColor: 25, softness: 45, halation: 10)),

        // Kodak Ektar 100: vivid and crisp, with deep blues and the finest grain.
        preset(6, "Ektar 100", CameraLook(
            light: .init(exposure: 0, contrast: 16, highlights: -13, shadows: -6, whites: 0, blacks: -8),
            curves: .init(
                main: [0.008, 0.075, 0.165, 0.322, 0.488, 0.655, 0.8, 0.892, 1],
                red: [0, 0.1, 0.201, 0.353, 0.506, 0.657, 0.805, 0.902, 1],
                green: straight,
                blue: [0.01, 0.102, 0.201, 0.35, 0.499, 0.649, 0.799, 0.899, 1]
            ),
            saturation: 10, vibrance: 9,
            hues: [-3, -2, 0, -8, 0, -1, 0, 0],
            saturations: [9, 0, 6, 8, 11, 23, 0, 0],
            luminances: [-5, 0, 0, -1, -5, -12, 0, 0],
            wheels: .init(shadows: wheel(220, 0.04), midtones: wheel(0, 0), highlights: wheel(0, 0), blending: 50, balance: 0)
        ), Texture(grain: 8, grainSize: 10, roughness: 30, grainColor: 15, softness: 20, halation: 6)),

        // CineStill 800T: tungsten cinema film, teal shadows and red halos round the lights.
        preset(7, "CineStill 800T", CameraLook(
            light: .init(exposure: 0, contrast: 8, highlights: -18, shadows: 0, whites: 0, blacks: -3),
            curves: .init(
                main: [0.02, 0.085, 0.178, 0.33, 0.49, 0.646, 0.785, 0.877, 1],
                red: [0, 0.085, 0.18, 0.33, 0.484, 0.638, 0.792, 0.895, 1],
                green: [0.01, 0.103, 0.202, 0.35, 0.5, 0.65, 0.8, 0.9, 1],
                blue: [0.03, 0.12, 0.218, 0.364, 0.507, 0.649, 0.79, 0.886, 1]
            ),
            saturation: -6, vibrance: 8,
            hues: [6, -2, -8, 14, 0, -7, 0, 0],
            saturations: [9, -4, -12, -14, 8, 6, 0, 0],
            luminances: [0, 0, 0, -1, 0, 0, 0, 0],
            wheels: .init(shadows: wheel(195, 0.14), midtones: wheel(200, 0.06), highlights: wheel(0, 0), blending: 50, balance: 0)
        ), Texture(grain: 28, grainSize: 32, roughness: 55, grainColor: 30, softness: 40, halation: 60, bloom: 15)),

        // Kodak Tri-X 400: punchy black and white with deep blacks and gritty grain.
        preset(8, "Tri-X 400", CameraLook(
            light: .init(exposure: 0, contrast: 20, highlights: -11, shadows: -4, whites: 1, blacks: -6),
            curves: .init(
                main: [0.01, 0.07, 0.16, 0.32, 0.49, 0.66, 0.81, 0.9, 1],
                red: [0, 0.09, 0.185, 0.33, 0.475, 0.625, 0.78, 0.885, 1],
                green: straight,
                blue: [0, 0.11, 0.215, 0.37, 0.525, 0.675, 0.82, 0.915, 1]
            ),
            saturation: -100, vibrance: 0,
            wheels: .init(shadows: wheel(0, 0), midtones: wheel(0, 0), highlights: wheel(0, 0), blending: 50, balance: 0)
        ), Texture(grain: 30, grainSize: 30, roughness: 60, grainColor: 0, softness: 30)),

        // Ilford HP5 Plus: softer black and white with a long tonal range.
        preset(9, "HP5 Plus", CameraLook(
            light: .init(exposure: 0.05, contrast: 0, highlights: -18, shadows: 6, whites: 0, blacks: 0),
            curves: .init(
                main: [0.02, 0.095, 0.192, 0.342, 0.495, 0.645, 0.785, 0.877, 1],
                red: [0, 0.095, 0.192, 0.34, 0.49, 0.64, 0.792, 0.895, 1],
                green: straight,
                blue: [0, 0.105, 0.207, 0.358, 0.51, 0.66, 0.808, 0.905, 1]
            ),
            saturation: -100, vibrance: 0,
            wheels: .init(shadows: wheel(0, 0), midtones: wheel(0, 0), highlights: wheel(0, 0), blending: 50, balance: 0)
        ), Texture(grain: 26, grainSize: 28, roughness: 45, grainColor: 0, softness: 35)),
    ]
}
