import EditorCore
import SwiftUI

/// Chooses the app's interface appearance (Dark or Gray): a viewing preference
/// stored on this device, never part of an edit, preset or export.
struct InterfaceThemePicker: View {
    @AppStorage(InterfaceTheme.defaultsKey) private var theme = InterfaceTheme.default

    var body: some View {
        Picker(selection: $theme) {
            ForEach(InterfaceTheme.allCases) { option in
                Text(option.displayName).tag(option)
            }
        } label: {
            Label("Interface", systemImage: "paintpalette")
        }
        .accessibilityIdentifier("interfaceTheme")
    }
}
