import EditorCore
import SwiftUI

extension CanvasBackground {
    /// The same color the Metal canvas draws, so the two never show a seam.
    var color: Color { Color(hex: srgbHex) }

    /// A rounded square painted in this exact sRGB color. Rasterized rather than a
    /// tinted SF Symbol so neither menus nor `.pickerStyle(.navigationLink)` rows can
    /// strip the tint and render the swatch black or amber.
    var swatch: Image {
        let c = srgbComponents
        let size = CGSize(width: 14, height: 14)
        #if os(macOS)
        let image = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
            NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1).setFill()
            path.fill()
            let strokeWhite: CGFloat = c.green > 0.65 ? 0 : 1
            NSColor(srgbRed: strokeWhite, green: strokeWhite, blue: strokeWhite, alpha: 0.35).setStroke()
            path.lineWidth = 1
            path.stroke()
            return true
        }
        image.isTemplate = false
        return Image(nsImage: image)
        #else
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { _ in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 3)
            UIColor(red: c.red, green: c.green, blue: c.blue, alpha: 1).setFill()
            path.fill()
            UIColor(white: c.green > 0.65 ? 0 : 1, alpha: 0.35).setStroke()
            path.lineWidth = 1
            path.stroke()
        }.withRenderingMode(.alwaysOriginal)
        return Image(uiImage: image)
        #endif
    }
}

/// Chooses the color around the photo in the editor: a viewing preference
/// stored on this device, never part of the edit. Until the user picks one
/// explicitly, it follows the active `InterfaceTheme` (Dark → Dark, Gray → Mid gray 18%).
struct CanvasBackgroundPicker: View {
    // Read directly from AppStorage rather than EnvironmentValues so menus hosted outside
    // the view hierarchy (iPad/Mac toolbars, Mac Photo menu commands) always resolve the
    // active theme and show "Mid gray (18%)" when canvasBackground is unset in Gray mode.
    @AppStorage(InterfaceTheme.defaultsKey) private var interfaceTheme = InterfaceTheme.default
    @AppStorage(CanvasBackground.defaultsKey) private var storedBackground: String?

    private var selection: Binding<CanvasBackground> {
        Binding(
            get: { CanvasBackground.resolved(storedRawValue: storedBackground, for: interfaceTheme) },
            set: { storedBackground = $0.rawValue }
        )
    }

    var body: some View {
        Picker(selection: selection) {
            ForEach(CanvasBackground.allCases) { option in
                Label {
                    Text(option.displayName)
                } icon: {
                    option.swatch
                }
                .tag(option)
            }
        } label: {
            Label("Background", systemImage: "circle.lefthalf.filled")
        }
        .accessibilityIdentifier("canvasBackground")
    }
}
