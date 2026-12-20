import SwiftUI

/// The editor's dark, neutral palette from UI-SPEC.
enum Theme {
    static let ground = Color(hex: 0x0E0F11)
    static let panel = Color(hex: 0x141518)
    static let panelRaised = Color(hex: 0x1A1B1F)
    static let divider = Color(hex: 0x23252A)
    static let textPrimary = Color(hex: 0xECECEC)
    static let textSecondary = Color(hex: 0x9DA1A8)
    static let accent = Color(hex: 0xE8A33D)
    static let onAccent = Color(hex: 0x1A1206)

    #if os(iOS)
    static let minTouch: CGFloat = 44
    #else
    static let minTouch: CGFloat = 28
    #endif
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

extension View {
    /// Tabular numerals for every value readout.
    func valueStyle() -> some View {
        font(.callout.monospacedDigit()).foregroundStyle(Theme.textSecondary)
    }
}

struct AccentButtonStyle: ButtonStyle {
    var horizontalPadding: CGFloat = 16
    var minWidth: CGFloat = Theme.minTouch

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: minWidth, minHeight: Theme.minTouch)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
    }
}

#if os(iOS)
/// Compact editor chrome button (iPhone/iPad top and bottom bars): borderless normally,
/// and draws a compact shape inside its 44 pt touch target when Accessibility › Button
/// Shapes is on, instead of letting the system style pad a 44 pt label into a ~68 pt
/// circle that overflows narrow screens.
struct ChromeButtonStyle: ButtonStyle {
    var accented = false
    var shapePadding: EdgeInsets = EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)
    var cornerRadius: CGFloat? = nil
    @Environment(\.accessibilityShowButtonShapes) private var showButtonShapes
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .chromeButtonShape(
                visible: showButtonShapes,
                accented: accented,
                pressed: configuration.isPressed,
                padding: shapePadding,
                cornerRadius: cornerRadius
            )
            .foregroundStyle(accented ? Theme.accent : Theme.textPrimary)
            .opacity(isEnabled ? (configuration.isPressed ? 0.65 : 1) : 0.35)
    }
}
#endif

extension View {
    #if os(iOS)
    /// Draws a compact Button Shapes background inside an iOS chrome button or menu
    /// label when Accessibility › Button Shapes is on, keeping it within its touch target.
    @ViewBuilder
    func chromeButtonShape(
        visible: Bool,
        accented: Bool = false,
        pressed: Bool = false,
        padding: EdgeInsets = EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6),
        cornerRadius: CGFloat? = nil
    ) -> some View {
        if visible {
            let fill = (accented ? Theme.accent : Color.white).opacity(pressed ? 0.24 : 0.16)
            if let cornerRadius {
                self.background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(fill)
                        .padding(padding)
                )
            } else {
                self.background(
                    Capsule()
                        .fill(fill)
                        .padding(padding)
                )
            }
        } else {
            self
        }
    }
    #endif

    /// Shows the system Large Content Viewer when held at accessibility text sizes
    /// on iOS, for compact bar icons that stay 44 pt instead of growing past the bar.
    @ViewBuilder
    func chromeLargeContentViewer(_ title: String, systemImage: String) -> some View {
        #if os(iOS)
        self.accessibilityShowsLargeContentViewer {
            Label(title, systemImage: systemImage)
        }
        #else
        self
        #endif
    }

    /// At least a 44 pt square to touch (Theme.minTouch), whatever the visible size.
    /// Put it inside a button's label: a frame outside the button doesn't grow its
    /// hit area. `layoutHeight` keeps the view's layout height (e.g. a caption-sized
    /// Reset in a section header) while the touch area extends around it.
    func touchTarget(layoutHeight: CGFloat? = nil) -> some View {
        frame(minWidth: Theme.minTouch, minHeight: Theme.minTouch)
            .contentShape(Rectangle())
            .padding(.vertical, layoutHeight.map { -max(0, (Theme.minTouch - $0) / 2) } ?? 0)
    }
}
