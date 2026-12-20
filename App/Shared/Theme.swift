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
    /// text on neutral mid-dark gray (#4E–#5A) sits closer to 18% middle gray while
    /// keeping every text color, golden amber accent and destructive red at >= 4.5:1
    /// and avoiding bright white system menus, alerts and keyboards next to the photo.
    var colorScheme: ColorScheme { .dark }

    var groundColor: Color { Color(hex: palette.ground) }
    var panelColor: Color { Color(hex: palette.panel) }
    var accentColor: Color { Color(hex: palette.accent) }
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
        let hex = theme.palette.ground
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
        if theme == .gray {
            content
                .scrollContentBackground(.hidden)
                .background(Theme.ground)
                .listRowSeparatorTint(Theme.divider)
                .foregroundStyle(Theme.textPrimary, Theme.textSecondary)
        } else {
            content
        }
    }
}

private struct ThemedListRowsModifier: ViewModifier {
    @Environment(\.interfaceTheme) private var theme

    func body(content: Content) -> some View {
        if theme == .gray {
            content
                .listRowBackground(Theme.panelRaised)
                .listRowSeparatorTint(Theme.divider)
        } else {
            content
        }
    }
}

private struct ThemedSheetSurfaceModifier: ViewModifier {
    @Environment(\.interfaceTheme) private var theme

    func body(content: Content) -> some View {
        if theme == .gray {
            content
                .background(Theme.ground)
                .presentationBackground(Theme.ground)
                .foregroundStyle(Theme.textPrimary, Theme.textSecondary)
        } else {
            content
        }
    }
}

private struct ThemedPopoverSurfaceModifier: ViewModifier {
    @Environment(\.interfaceTheme) private var theme

    func body(content: Content) -> some View {
        if theme == .gray {
            content
                .presentationBackground(Theme.panel)
                .foregroundStyle(Theme.textPrimary, Theme.textSecondary)
        } else {
            content
        }
    }
}

private struct ThemedBarBackgroundModifier: ViewModifier {
    @Environment(\.interfaceTheme) private var theme

    func body(content: Content) -> some View {
        if theme == .gray {
            content
                .background(Theme.panel)
                .overlay(alignment: .top) { Rectangle().fill(Theme.divider).frame(height: 0.5) }
        } else {
            content.background(.bar)
        }
    }
}

struct AccentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 16)
            .frame(minHeight: Theme.minTouch)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.8 : 1), in: Capsule())
    }
}

extension View {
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
