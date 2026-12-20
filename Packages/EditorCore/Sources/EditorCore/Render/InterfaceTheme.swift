import Foundation

/// The app's interface appearance: a viewing preference kept per device in
/// `UserDefaults`, never part of a recipe, preset or export.
///
/// `dark` is the default so existing users see no change. `gray` uses strictly
/// neutral grays (R = G = B) built around middle gray so the editing surround
/// avoids the brightness and contrast illusions caused by a near-black UI.
public enum InterfaceTheme: String, CaseIterable, Identifiable, Sendable {
    case dark
    case gray

    /// The `UserDefaults` key the app stores the choice under.
    public static let defaultsKey = "interfaceTheme"
    public static let `default` = InterfaceTheme.dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dark: "Dark"
        case .gray: "Gray"
        }
    }

    /// The canvas background shown when the user has never explicitly chosen one.
    public var defaultCanvasBackground: CanvasBackground {
        switch self {
        case .dark: .dark
        case .gray: .midGray
        }
    }

    /// The 8-bit sRGB palette for one interface theme.
    public struct Palette: Equatable, Sendable {
        public let ground: UInt32
        public let panel: UInt32
        public let panelRaised: UInt32
        public let divider: UInt32
        public let controlWell: UInt32
        public let textPrimary: UInt32
        public let textSecondary: UInt32
        public let accent: UInt32
        public let onAccent: UInt32
        public let destructive: UInt32
    }

    public var palette: Palette {
        switch self {
        case .dark:
            Palette(
                ground: 0x0E0F11,
                panel: 0x141518,
                panelRaised: 0x1A1B1F,
                divider: 0x23252A,
                controlWell: 0x23252A,
                textPrimary: 0xECECEC,
                textSecondary: 0x9DA1A8,
                accent: 0xE8A33D,
                onAccent: 0x1A1206,
                destructive: 0xFF453A
            )
        case .gray:
            Palette(
                ground: 0x4E4E4E,
                panel: 0x545454,
                panelRaised: 0x5A5A5A,
                divider: 0x707070,
                controlWell: 0x3A3A3A,
                textPrimary: 0xF7F7F7,
                textSecondary: 0xD2D2D2,
                accent: 0xFFCD51,
                onAccent: 0x1A1206,
                destructive: 0xFFC4BC
            )
        }
    }

    /// WCAG 2.1 relative luminance for an 8-bit sRGB color (`0xRRGGBB`).
    public static func relativeLuminance(hex: UInt32) -> Double {
        func linear(_ channel: UInt32) -> Double {
            let v = Double(channel & 0xFF) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(hex >> 16) + 0.7152 * linear(hex >> 8) + 0.0722 * linear(hex)
    }

    /// WCAG 2.1 contrast ratio between two 8-bit sRGB colors (`1.0` to `21.0`).
    public static func contrastRatio(_ first: UInt32, _ second: UInt32) -> Double {
        let l1 = relativeLuminance(hex: first)
        let l2 = relativeLuminance(hex: second)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }
}
