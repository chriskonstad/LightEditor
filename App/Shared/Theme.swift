import EditorCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension EnvironmentValues {
    /// The active interface theme (`dark` by default, or `gray`).
    @Entry var interfaceTheme: InterfaceTheme = .default
}

extension InterfaceTheme {
    /// Both Dark and Gray use the dark system appearance: measurement shows light
    /// text on neutral mid-gray surfaces (#66/#62/#56, L* = 43/42/37 around the
    /// #767676 L* = 50 canvas) sits far closer to 18% middle gray than the light
    /// side (#A4+ / L* = 67+), keeps primary, secondary and warm amber text at
    /// >= 4.5:1, and avoids bright white system menus, alerts and keyboards next
    /// to the photo.
    var colorScheme: ColorScheme { .dark }

    var groundColor: Color { Color(hex: palette.ground) }
    var panelColor: Color { Color(hex: palette.panel) }
    var accentColor: Color { Color(hex: palette.accent) }
    var onAccentColor: Color { Color(hex: palette.onAccent) }
    var textSecondaryColor: Color { Color(hex: palette.textSecondary) }
}

/// A `ShapeStyle` that resolves a palette color from `EnvironmentValues.interfaceTheme`.
/// Wrapped in `Color(_:)` so every `Theme.*` token keeps type `SwiftUI.Color` and
/// updates live without rebuilding the view hierarchy.
private struct DynamicThemeColor: ShapeStyle, Hashable {
    let dark: UInt32
    let gray: UInt32
    let darkOpacity: Double
    let grayOpacity: Double

    init(dark: UInt32, gray: UInt32, darkOpacity: Double = 1, grayOpacity: Double = 1) {
        self.dark = dark
        self.gray = gray
        self.darkOpacity = darkOpacity
        self.grayOpacity = grayOpacity
    }

    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        let isGray = environment.interfaceTheme == .gray
        let hex = isGray ? gray : dark
        let opacity = isGray ? grayOpacity : darkOpacity
        return Color(hex: hex).opacity(opacity).resolve(in: environment)
    }
}

/// The editor's palette from UI-SPEC, resolved dynamically from `EnvironmentValues.interfaceTheme`.
enum Theme {
    private static let dark = InterfaceTheme.dark.palette
    private static let gray = InterfaceTheme.gray.palette

    static let ground = Color(DynamicThemeColor(dark: dark.ground, gray: gray.ground))
    static let panel = Color(DynamicThemeColor(dark: dark.panel, gray: gray.panel))
    static let panelRaised = Color(DynamicThemeColor(dark: dark.panelRaised, gray: gray.panelRaised))
    static let divider = Color(DynamicThemeColor(dark: dark.divider, gray: gray.divider))
    static let controlWell = Color(DynamicThemeColor(dark: dark.controlWell, gray: gray.controlWell))
    static let textPrimary = Color(DynamicThemeColor(dark: dark.textPrimary, gray: gray.textPrimary))
    static let textSecondary = Color(DynamicThemeColor(dark: dark.textSecondary, gray: gray.textSecondary))
    static let accent = Color(DynamicThemeColor(dark: dark.accent, gray: gray.accent))
    static let onAccent = Color(DynamicThemeColor(dark: dark.onAccent, gray: gray.onAccent))
    static let destructive = Color(DynamicThemeColor(dark: dark.destructive, gray: gray.destructive))
    static let destructiveWell = Color(DynamicThemeColor(
        dark: dark.ground,
        gray: gray.destructiveWell ?? gray.controlWell,
        darkOpacity: 0,
        grayOpacity: 1
    ))

    /// Unfilled track behind `FineSlider`: subtle light tint in Dark, recessed
    /// dark-neutral groove in Gray so the amber fill and white thumb stay distinct.
    static let sliderTrack = Color(DynamicThemeColor(dark: 0xFFFFFF, gray: gray.controlWell, darkOpacity: 0.16, grayOpacity: 1))

    /// Background behind small amber status capsules ("Auto · Horizon", "On"):
    /// keeps the amber label above 4.5:1 in both themes.
    static let accentBadgeBackground = Color(DynamicThemeColor(dark: dark.accent, gray: gray.controlWell, darkOpacity: 0.18, grayOpacity: 1))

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

    /// Installs the user's chosen `InterfaceTheme` at a scene or standalone hosting root.
    func themedInterface() -> some View {
        modifier(ThemedInterfaceModifier())
    }

    /// Styles a grouped `List` or `Form` inside a sheet so Gray mode uses neutral
    /// gray surfaces instead of default dark-mode black, while leaving Dark untouched.
    func themedSheetList() -> some View {
        modifier(ThemedSheetListModifier())
    }

    /// Styles the rows inside a `List` or `Form` to sit on `Theme.panelRaised` in Gray mode.
    func themedListRows() -> some View {
        modifier(ThemedListRowsModifier())
    }

    /// Styles a plain sheet or scroll view backdrop in Gray mode.
    func themedSheetSurface() -> some View {
        modifier(ThemedSheetSurfaceModifier())
    }

    /// Styles a popover surface (such as the job tray) in Gray mode.
    func themedPopoverSurface() -> some View {
        modifier(ThemedPopoverSurfaceModifier())
    }

    /// Styles a bottom bar (`selectionBar`, `sendBar`) with `Theme.panel` in Gray
    /// mode and the native `.bar` material in Dark mode.
    func themedBarBackground() -> some View {
        modifier(ThemedBarBackgroundModifier())
    }

    /// Styles inline destructive buttons, icons and error text so they stay unmistakably
    /// red at >= 5.5:1 in Gray mode (sitting on a dark-red well) while leaving Dark unchanged.
    func themedDestructive(compact: Bool = false) -> some View {
        modifier(ThemedDestructiveModifier(compact: compact))
    }

    /// Replaces `.buttonStyle(.bordered)` on gray surfaces so accent-tinted bordered
    /// buttons render on a crisp recessed neutral well instead of muddy olive.
    func themedBorderedButton() -> some View {
        modifier(ThemedBorderedButtonModifier())
    }

    /// Neutral-text bordered action buttons (e.g. Feedback send bar, Don't Allow) on gray surfaces.
    func themedSecondaryActionButton() -> some View {
        modifier(ThemedSecondaryActionButtonModifier())
    }

    /// Replaces `.toggleStyle(.button)` on gray surfaces so active/inactive pills stay crisp and legible.
    func themedToggleButton() -> some View {
        modifier(ThemedToggleButtonModifier())
    }
}

private struct ThemedInterfaceModifier: ViewModifier {
    @AppStorage(InterfaceTheme.defaultsKey) private var theme = InterfaceTheme.default

    func body(content: Content) -> some View {
        content
            .environment(\.interfaceTheme, theme)
            .preferredColorScheme(theme.colorScheme)
            .tint(theme.accentColor)
            .background(WindowThemeBackdrop(theme: theme))
    }
}

/// Keeps the host window's own background color aligned with the active theme so
/// safe areas, transitions and macOS titlebars never flash or sit black in Gray mode.
private struct WindowThemeBackdrop: View {
    let theme: InterfaceTheme

    var body: some View {
        #if os(macOS)
        MacWindowBackdrop(theme: theme).allowsHitTesting(false)
        #else
        IOSWindowBackdrop(theme: theme).allowsHitTesting(false)
        #endif
    }
}

#if os(macOS)
private struct MacWindowBackdrop: NSViewRepresentable {
    let theme: InterfaceTheme

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { apply(to: view) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: NSView) {
        guard let window = view.window else { return }
        let hex = theme.palette.panel
        let color = NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
        window.backgroundColor = color
    }
}
#else
private struct IOSWindowBackdrop: UIViewRepresentable {
    let theme: InterfaceTheme

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isHidden = true
        DispatchQueue.main.async { apply(to: view) }
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: UIView) {
        guard let window = view.window else { return }
        let hex = theme.palette.ground
        window.backgroundColor = UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
#endif

private struct ThemedSheetListModifier: ViewModifier {
    @Environment(\.interfaceTheme) private var theme

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(theme == .gray ? .hidden : .automatic)
            .background(theme == .gray ? Theme.ground : Color.clear)
            .listRowSeparatorTint(theme == .gray ? Theme.divider : nil)
            .foregroundStyle(
                theme == .gray ? AnyShapeStyle(Theme.textPrimary) : AnyShapeStyle(.primary),
                theme == .gray ? AnyShapeStyle(Theme.textSecondary) : AnyShapeStyle(.secondary)
            )
    }
}

private struct ThemedListRowsModifier: ViewModifier {
    @Environment(\.interfaceTheme) private var theme

    func body(content: Content) -> some View {
        content
            .listRowBackground(theme == .gray ? Theme.panelRaised : nil)
            .listRowSeparatorTint(theme == .gray ? Theme.divider : nil)
    }
}

private struct ThemedSheetSurfaceModifier: ViewModifier {
    @Environment(\.interfaceTheme) private var theme

    func body(content: Content) -> some View {
        content
            .background(theme == .gray ? Theme.ground : Color.clear)
            .presentationBackground(theme == .gray ? AnyShapeStyle(theme.groundColor) : AnyShapeStyle(.background))
            .foregroundStyle(
                theme == .gray ? AnyShapeStyle(Theme.textPrimary) : AnyShapeStyle(.primary),
                theme == .gray ? AnyShapeStyle(Theme.textSecondary) : AnyShapeStyle(.secondary)
            )
    }
}

private struct ThemedPopoverSurfaceModifier: ViewModifier {
    @Environment(\.interfaceTheme) private var theme

    func body(content: Content) -> some View {
        content
            .presentationBackground(theme == .gray ? AnyShapeStyle(theme.panelColor) : AnyShapeStyle(.background))
            .foregroundStyle(
                theme == .gray ? AnyShapeStyle(Theme.textPrimary) : AnyShapeStyle(.primary),
                theme == .gray ? AnyShapeStyle(Theme.textSecondary) : AnyShapeStyle(.secondary)
            )
    }
}

private struct ThemedBarBackgroundModifier: ViewModifier {
    @Environment(\.interfaceTheme) private var theme

    func body(content: Content) -> some View {
        content
            .background(theme == .gray ? AnyShapeStyle(Theme.panel) : AnyShapeStyle(.bar))
            .overlay(alignment: .top) {
                if theme == .gray {
                    Rectangle().fill(Theme.divider).frame(height: 0.5)
                }
            }
    }
}

private struct ThemedDestructiveModifier: ViewModifier {
    let compact: Bool
    @Environment(\.interfaceTheme) private var theme

    func body(content: Content) -> some View {
        if theme == .gray {
            content
                .foregroundStyle(Theme.destructive)
                .padding(.horizontal, compact ? 6 : 10)
                .padding(.vertical, compact ? 4 : 5)
                .background(Theme.destructiveWell, in: RoundedRectangle(cornerRadius: compact ? 6 : 8))
                .overlay(
                    RoundedRectangle(cornerRadius: compact ? 6 : 8)
                        .strokeBorder(Theme.destructive.opacity(0.45), lineWidth: 0.75)
                )
        } else {
            content.foregroundStyle(Theme.destructive)
        }
    }
}

private struct ThemedBorderedButtonModifier: ViewModifier {
    @Environment(\.interfaceTheme) private var theme

    func body(content: Content) -> some View {
        if theme == .gray {
            content.buttonStyle(GrayWellButtonStyle())
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

private struct GrayWellButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    func makeBody(configuration: Configuration) -> some View {
        let isLarge = controlSize == .large
        let isSmall = controlSize == .small || controlSize == .mini
        configuration.label
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, isLarge ? 16 : (isSmall ? 10 : 12))
            .padding(.vertical, isLarge ? 8 : (isSmall ? 5 : 6))
            .frame(minHeight: isLarge ? Theme.minTouch : nil)
            .background(Theme.controlWell.opacity(configuration.isPressed ? 0.75 : 1), in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.divider.opacity(0.6), lineWidth: 0.75))
            .opacity(isEnabled ? 1 : 0.45)
    }
}

private struct ThemedSecondaryActionButtonModifier: ViewModifier {
    @Environment(\.interfaceTheme) private var theme

    func body(content: Content) -> some View {
        if theme == .gray {
            content.buttonStyle(GraySecondaryButtonStyle())
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

private struct GraySecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Theme.controlWell.opacity(configuration.isPressed ? 0.75 : 1), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.divider.opacity(0.6), lineWidth: 0.75))
            .opacity(isEnabled ? 1 : 0.45)
    }
}

private struct ThemedToggleButtonModifier: ViewModifier {
    @Environment(\.interfaceTheme) private var theme

    func body(content: Content) -> some View {
        if theme == .gray {
            content.toggleStyle(GrayToggleButtonStyle())
        } else {
            content.toggleStyle(.button)
        }
    }
}

private struct GrayToggleButtonStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            configuration.label
                .foregroundStyle(configuration.isOn ? Theme.onAccent : Theme.textPrimary)
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background(configuration.isOn ? Theme.accent : Theme.controlWell, in: Capsule())
                .overlay(Capsule().strokeBorder(configuration.isOn ? Color.clear : Theme.divider.opacity(0.6), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

struct AccentButtonStyle: ButtonStyle {
    var horizontalPadding: CGFloat = 16
    var minWidth: CGFloat = Theme.minTouch
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: minWidth, minHeight: Theme.minTouch)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
            .opacity(isEnabled ? 1 : 0.45)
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

/// Renders the Button Shapes pill behind an iOS chrome button or menu label.
/// In Dark mode, uses a subtle translucent tint; in Gray mode, uses the recessed
/// `#424242` control well with a hairline border so both white (`10.05:1`) and
/// amber (`7.99:1`) labels read cleanly on `#626262` bars with no muddy olive fill.
private struct ChromeButtonShapeModifier: ViewModifier {
    let visible: Bool
    let accented: Bool
    let pressed: Bool
    let padding: EdgeInsets
    let cornerRadius: CGFloat?
    @Environment(\.interfaceTheme) private var theme

    func body(content: Content) -> some View {
        if visible {
            let fill: Color = theme == .gray
                ? Theme.controlWell.opacity(pressed ? 0.72 : 1)
                : (accented ? Theme.accent : Color.white).opacity(pressed ? 0.24 : 0.16)
            let stroke: Color = theme == .gray
                ? (accented ? Theme.accent.opacity(0.45) : Theme.divider.opacity(0.6))
                : .clear
            if let cornerRadius {
                content.background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(fill)
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(stroke, lineWidth: 0.75)
                        )
                        .padding(padding)
                )
            } else {
                content.background(
                    Capsule()
                        .fill(fill)
                        .overlay(Capsule().strokeBorder(stroke, lineWidth: 0.75))
                        .padding(padding)
                )
            }
        } else {
            content
        }
    }
}
#endif

extension View {
    #if os(iOS)
    /// Draws a compact Button Shapes background inside an iOS chrome button or menu
    /// label when Accessibility › Button Shapes is on, keeping it within its touch target.
    func chromeButtonShape(
        visible: Bool,
        accented: Bool = false,
        pressed: Bool = false,
        padding: EdgeInsets = EdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6),
        cornerRadius: CGFloat? = nil
    ) -> some View {
        modifier(ChromeButtonShapeModifier(
            visible: visible,
            accented: accented,
            pressed: pressed,
            padding: padding,
            cornerRadius: cornerRadius
        ))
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
