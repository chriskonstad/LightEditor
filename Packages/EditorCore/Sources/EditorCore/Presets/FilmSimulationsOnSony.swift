import Foundation

extension Preset {
    /// The preset with the values meant for the camera a photo is from.
    ///
    /// Two brands' RAWs of one scene decode to slightly different colors and brightness, so
    /// the film simulations come in two versions: fitted to an X-T5's RAWs, which every other
    /// camera gets too, and to an α7R V's. Both have the same ID and name; the user sees one.
    public func fitted(to info: SourceInfo) -> Preset {
        guard isBuiltIn, info.isRAW, info.cameraMake?.caseInsensitiveCompare("Sony") == .orderedSame else { return self }
        return FilmSimulations.onSony.first { $0.id == id } ?? self
    }
}

extension FilmSimulations {
    /// The film simulations for Sony RAWs: what an X-T5 would make of the same scenes. Fitted
    /// by `calibrate-looks.sh fujifilm-on-sony` (see `CameraLook`).
    static let onSony: [Preset] = [
        preset(1, "Provia", CameraLook(
            light: .init(exposure: 0.1, contrast: -25, highlights: 5, shadows: 13, whites: -12, blacks: 25),
            curves: .init(
                main: [0.074, 0.104, 0.164, 0.294, 0.442, 0.6, 0.76, 0.87, 1],
                red: [0.004, 0.076, 0.18, 0.328, 0.47, 0.616, 0.78, 0.894, 1],
                green: [0.014, 0.104, 0.2, 0.334, 0.466, 0.614, 0.774, 0.886, 0.998],
                blue: [0.062, 0.134, 0.228, 0.362, 0.494, 0.63, 0.782, 0.886, 0.99],
                luma: [0, 0.068, 0.2, 0.386, 0.556, 0.706, 0.848, 0.926, 1]
            ),
            saturation: -15, vibrance: 2,
            hues: [-8, 0, -15, -2, -3, -14, -22, -27],
            saturations: [-3, 3, 4, 8, 5, 0, -4, -14],
            luminances: [-2, -4, -9, -12, -1, 9, 6, 11],
            wheels: .init(shadows: .init(0.146, 0.104, -50), midtones: .init(0.09, 0.104, -1), highlights: .init(-0.018, -0.012, -1),
                          blending: 55, balance: -26)
        )),
        preset(2, "Velvia", CameraLook(
            light: .init(exposure: 0.03, contrast: -6, highlights: 4, shadows: 19, whites: -4, blacks: -2),
            curves: .init(
                main: [0.014, 0.044, 0.124, 0.274, 0.426, 0.576, 0.738, 0.866, 1],
                red: [0.004, 0.068, 0.154, 0.304, 0.45, 0.598, 0.78, 0.906, 1],
                green: [0, 0.06, 0.144, 0.294, 0.436, 0.584, 0.76, 0.89, 1],
                blue: [0.002, 0.064, 0.152, 0.306, 0.452, 0.6, 0.788, 0.912, 0.996],
                luma: [0, 0.144, 0.27, 0.438, 0.584, 0.708, 0.842, 0.916, 1]
            ),
            saturation: -13, vibrance: 8,
            hues: [-2, 21, -4, -2, 5, 7, -10, -31],
            saturations: [-5, 7, 11, 9, -3, 5, 9, -10],
            luminances: [-1, -2, -6, -10, 0, 7, 2, 6],
            wheels: .init(shadows: .init(-0.056, 0.014, -37), midtones: .init(0.028, 0.082, 13), highlights: .init(-0.032, 0.092, 9),
                          blending: 48, balance: -16)
        )),
        preset(3, "Astia", CameraLook(
            light: .init(exposure: -0.44, contrast: -20, highlights: 3, shadows: 26, whites: -33, blacks: 6),
            curves: .init(
                main: [0.026, 0.078, 0.15, 0.288, 0.432, 0.582, 0.766, 0.93, 0.996],
                red: [0.014, 0.074, 0.164, 0.31, 0.448, 0.586, 0.75, 0.918, 1],
                green: [0.008, 0.07, 0.16, 0.306, 0.464, 0.618, 0.796, 0.896, 1],
                blue: [0.01, 0.082, 0.2, 0.386, 0.558, 0.732, 0.908, 0.93, 1],
                luma: [0, 0.116, 0.236, 0.446, 0.604, 0.732, 0.854, 0.924, 0.996]
            ),
            saturation: -15, vibrance: 0,
            hues: [-26, -31, -18, 15, 12, -20, -21, -21],
            saturations: [-3, -9, -16, -7, 12, 3, -8, -10],
            luminances: [1, 0, -4, -8, -5, 1, 1, 3],
            wheels: .init(shadows: .init(-0.028, 0, -27), midtones: .init(0.234, 0.31, 13), highlights: .init(0.378, 0.348, 87),
                          blending: 65, balance: 24)
        )),
        preset(4, "Classic Chrome", CameraLook(
            light: .init(exposure: -0.02, contrast: 2, highlights: 3, shadows: -8, whites: -6, blacks: -6),
            curves: .init(
                main: [0.006, 0.104, 0.186, 0.318, 0.458, 0.608, 0.762, 0.868, 1],
                red: [0, 0.038, 0.15, 0.328, 0.5, 0.658, 0.816, 0.918, 1],
                green: [0.016, 0.064, 0.15, 0.292, 0.432, 0.578, 0.722, 0.818, 0.906],
                blue: [0.058, 0.11, 0.208, 0.366, 0.524, 0.674, 0.822, 0.918, 1],
                luma: [0, 0.142, 0.266, 0.412, 0.546, 0.684, 0.83, 0.916, 1]
            ),
            saturation: -27, vibrance: -2,
            hues: [-18, -25, -24, 12, -1, -35, -31, -9],
            saturations: [-4, -6, -7, -4, 10, -17, -18, -13],
            luminances: [-1, -7, -10, -9, -4, 15, 7, 3],
            wheels: .init(shadows: .init(0.206, 0.152, -46), midtones: .init(0.044, 0.332, 18), highlights: .init(-0.298, 0.21, 26),
                          blending: 70, balance: -21)
        )),
        preset(5, "Classic Neg.", CameraLook(
            light: .init(exposure: -0.19, contrast: 10, highlights: 12, shadows: -25, whites: 24, blacks: -3),
            curves: .init(
                main: [0.02, 0.106, 0.18, 0.316, 0.466, 0.628, 0.786, 0.884, 1],
                red: [0.014, 0.078, 0.182, 0.37, 0.564, 0.734, 0.862, 0.93, 1],
                green: [0.002, 0.072, 0.17, 0.314, 0.468, 0.63, 0.776, 0.878, 0.974],
                blue: [0, 0.07, 0.192, 0.364, 0.522, 0.656, 0.788, 0.868, 0.954],
                luma: [0, 0.178, 0.292, 0.432, 0.558, 0.696, 0.848, 0.942, 1]
            ),
            saturation: -39, vibrance: -4,
            hues: [26, -9, -7, 54, 38, -12, 4, 50],
            saturations: [25, 19, -6, -5, 15, -8, -17, -12],
            luminances: [-3, -12, -22, -16, 3, 28, 16, 11],
            wheels: .init(shadows: .init(-0.068, -0.002, -34), midtones: .init(-0.236, 0.09, 22), highlights: .init(-0.066, -0.014, 11),
                          blending: 63, balance: -37)
        )),
        preset(6, "Nostalgic Neg.", CameraLook(
            light: .init(exposure: -0.37, contrast: -13, highlights: 12, shadows: 8, whites: -12, blacks: 10),
            curves: .init(
                main: [0.014, 0.084, 0.208, 0.35, 0.488, 0.652, 0.792, 0.908, 0.96],
                red: [0, 0.106, 0.192, 0.35, 0.516, 0.666, 0.832, 0.9, 0.984],
                green: [0.008, 0.102, 0.188, 0.328, 0.47, 0.6, 0.748, 0.84, 1],
                blue: [0.012, 0.116, 0.218, 0.396, 0.56, 0.692, 0.868, 0.964, 0.972],
                luma: [0, 0.124, 0.204, 0.356, 0.508, 0.658, 0.826, 0.932, 0.99]
            ),
            saturation: -26, vibrance: 5,
            hues: [8, -15, -10, 13, 8, -34, -31, 3],
            saturations: [4, 8, 5, 16, 28, 12, -3, -12],
            luminances: [-6, -12, -14, -11, -3, 11, 6, 3],
            wheels: .init(shadows: .init(0.084, 0.012, -32), midtones: .init(0.198, 0.298, 38), highlights: .init(0.136, 0.49, 53),
                          blending: 70, balance: -5)
        )),
        preset(7, "Pro Neg. Hi", CameraLook(
            light: .init(exposure: 0.06, contrast: -19, highlights: 3, shadows: 10, whites: -3, blacks: 10),
            curves: .init(
                main: [0.068, 0.104, 0.168, 0.306, 0.458, 0.602, 0.758, 0.87, 1],
                red: [0.008, 0.094, 0.198, 0.352, 0.484, 0.628, 0.788, 0.902, 1],
                green: [0, 0.104, 0.202, 0.344, 0.472, 0.618, 0.774, 0.892, 0.998],
                blue: [0.058, 0.134, 0.23, 0.374, 0.502, 0.638, 0.792, 0.9, 0.99],
                luma: [0, 0.042, 0.174, 0.366, 0.54, 0.696, 0.84, 0.928, 1]
            ),
            saturation: -22, vibrance: 3,
            hues: [-18, 0, -18, -14, -16, -8, -21, -39],
            saturations: [-1, 6, 13, 13, 1, 6, 7, -4],
            luminances: [-2, -4, -10, -11, -1, 9, 5, 10],
            wheels: .init(shadows: .init(0.08, 0.084, -52), midtones: .init(0.07, 0.122, 2), highlights: .init(-0.026, 0.004, 3),
                          blending: 54, balance: -35)
        )),
        preset(8, "Pro Neg. Std", CameraLook(
            light: .init(exposure: 0.01, contrast: -14, highlights: 5, shadows: 6, whites: 5, blacks: 11),
            curves: .init(
                main: [0.072, 0.118, 0.208, 0.332, 0.466, 0.606, 0.76, 0.87, 1],
                red: [0, 0.106, 0.186, 0.34, 0.486, 0.632, 0.788, 0.892, 1],
                green: [0.01, 0.126, 0.2, 0.342, 0.48, 0.63, 0.78, 0.886, 0.998],
                blue: [0.068, 0.16, 0.23, 0.372, 0.51, 0.648, 0.794, 0.888, 0.99],
                luma: [0, 0.042, 0.182, 0.36, 0.518, 0.676, 0.832, 0.926, 1]
            ),
            saturation: -22, vibrance: 1,
            hues: [-22, -4, -14, -12, -18, -18, -24, -36],
            saturations: [1, 2, 11, 14, 6, 4, 2, -4],
            luminances: [-4, -5, -10, -10, 0, 10, 7, 12],
            wheels: .init(shadows: .init(0.114, 0.096, -34), midtones: .init(0.078, 0.104, 14), highlights: .init(-0.006, -0.016, -1),
                          blending: 55, balance: -36)
        )),
        preset(9, "Eterna", CameraLook(
            light: .init(exposure: -0.04, contrast: -11, highlights: 4, shadows: -11, whites: 13, blacks: 18),
            curves: .init(
                main: [0.048, 0.102, 0.202, 0.356, 0.488, 0.626, 0.772, 0.876, 1],
                red: [0, 0.13, 0.216, 0.348, 0.506, 0.654, 0.802, 0.904, 1],
                green: [0.044, 0.16, 0.232, 0.336, 0.468, 0.604, 0.75, 0.852, 0.956],
                blue: [0.088, 0.198, 0.274, 0.39, 0.536, 0.674, 0.816, 0.908, 1],
                luma: [0, 0.048, 0.192, 0.346, 0.478, 0.614, 0.774, 0.884, 1]
            ),
            saturation: -25, vibrance: 0,
            hues: [-12, -13, -10, -2, -14, -17, -22, -14],
            saturations: [5, 0, 9, 13, 9, -2, 2, 3],
            luminances: [-4, -8, -9, -6, 3, 14, 6, 4],
            wheels: .init(shadows: .init(0.16, 0.108, -28), midtones: .init(0.044, 0.284, 47), highlights: .init(-0.146, 0.114, 8),
                          blending: 62, balance: -57)
        )),
        preset(10, "Eterna Bleach Bypass", CameraLook(
            light: .init(exposure: -0.15, contrast: 10, highlights: -6, shadows: -32, whites: 15, blacks: 10),
            curves: .init(
                main: [0.024, 0.118, 0.236, 0.394, 0.538, 0.682, 0.814, 0.902, 0.97],
                red: [0, 0.11, 0.198, 0.36, 0.534, 0.688, 0.836, 0.912, 1],
                green: [0.13, 0.192, 0.26, 0.394, 0.534, 0.676, 0.804, 0.878, 0.978],
                blue: [0.06, 0.144, 0.22, 0.37, 0.53, 0.676, 0.814, 0.888, 0.98],
                luma: [0, 0.034, 0.188, 0.312, 0.426, 0.576, 0.8, 0.926, 1]
            ),
            saturation: -49, vibrance: 4,
            hues: [-11, -16, -16, 5, -12, -32, -16, -4],
            saturations: [20, 19, 6, 5, 11, -10, -9, -8],
            luminances: [-4, -14, -20, -14, 8, 25, 29, 23],
            wheels: .init(shadows: .init(0.186, -0.192, -69), midtones: .init(0.006, 0.002, 71), highlights: .init(-0.072, 0.014, 17),
                          blending: 49, balance: -43)
        )),
        preset(11, "Reala Ace", CameraLook(
            light: .init(exposure: 0.03, contrast: 0, highlights: 2, shadows: -3, whites: -7, blacks: -10),
            curves: .init(
                main: [0.02, 0.08, 0.172, 0.32, 0.468, 0.618, 0.77, 0.874, 1],
                red: [0, 0.102, 0.202, 0.35, 0.496, 0.64, 0.796, 0.906, 1],
                green: [0, 0.098, 0.194, 0.334, 0.476, 0.624, 0.772, 0.882, 0.984],
                blue: [0.006, 0.104, 0.204, 0.35, 0.494, 0.638, 0.794, 0.902, 1],
                luma: [0, 0.136, 0.246, 0.406, 0.572, 0.73, 0.86, 0.928, 1]
            ),
            saturation: -21, vibrance: 4,
            hues: [-14, -2, -15, -14, -14, -14, -27, -34],
            saturations: [0, 7, 12, 13, 0, 6, 6, -7],
            luminances: [-2, -6, -13, -14, -6, 2, 2, 8],
            wheels: .init(shadows: .init(0.018, 0.026, 0), midtones: .init(0.006, 0.088, -23), highlights: .init(-0.06, 0.058, 6),
                          blending: 52, balance: -17)
        )),
        preset(12, "Acros", CameraLook(
            light: .init(exposure: -0.1, contrast: -17, highlights: -6, shadows: 6, whites: -6, blacks: 0),
            curves: .init(
                main: [0, 0.148, 0.264, 0.398, 0.504, 0.61, 0.756, 0.9, 1],
                red: [0.032, 0.09, 0.178, 0.294, 0.424, 0.582, 0.758, 0.898, 1],
                green: [0.044, 0.092, 0.166, 0.268, 0.394, 0.552, 0.764, 0.92, 0.972],
                blue: [0, 0.048, 0.242, 0.474, 0.698, 0.95, 1, 0.922, 1]
            ),
            saturation: -100, vibrance: 0,
            wheels: .init(shadows: .init(0, 0, -69), midtones: .init(0, 0, 100), highlights: .init(0, 0, 16),
                          blending: 31, balance: -75),
            grain: (amount: 22, size: 20)
        )),
        preset(13, "Monochrome", CameraLook(
            light: .init(exposure: -0.11, contrast: -20, highlights: -4, shadows: 5, whites: -5, blacks: 2),
            curves: .init(
                main: [0, 0.162, 0.268, 0.396, 0.5, 0.608, 0.752, 0.902, 1],
                red: [0.026, 0.1, 0.18, 0.298, 0.426, 0.584, 0.762, 0.896, 1],
                green: [0.04, 0.096, 0.164, 0.272, 0.396, 0.552, 0.77, 0.918, 0.966],
                blue: [0, 0.044, 0.232, 0.476, 0.7, 0.95, 1, 0.92, 1]
            ),
            saturation: -100, vibrance: 0,
            wheels: .init(shadows: .init(0, 0, -57), midtones: .init(0, 0, 100), highlights: .init(0, 0, 16),
                          blending: 33, balance: -72)
        )),
        preset(14, "Sepia", CameraLook(
            light: .init(exposure: 0.16, contrast: -21, highlights: -7, shadows: 0, whites: -58, blacks: -19),
            curves: .init(
                main: [0, 0.12, 0.25, 0.406, 0.522, 0.618, 0.748, 0.846, 1],
                red: [0.048, 0.082, 0.152, 0.272, 0.402, 0.572, 0.758, 0.906, 1],
                green: [0.044, 0.078, 0.15, 0.258, 0.382, 0.542, 0.724, 0.932, 0.998],
                blue: [0, 0.124, 0.284, 0.496, 0.7, 0.95, 1, 0.914, 1]
            ),
            saturation: -100, vibrance: 0,
            wheels: .init(shadows: .init(-0.168, -0.056, -2), midtones: .init(0.538, 0.316, -21), highlights: .init(0.404, 0.238, 100),
                          blending: 50, balance: 94)
        ))
    ]
}
