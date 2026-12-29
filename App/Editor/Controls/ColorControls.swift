import EditorCore
import SwiftUI

/// The eight HSL swatches. The selected one drives the hue/sat/lum sliders below.
struct HueSwatches: View {
    @Binding var selection: HueBand
    let model: EditorModel
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(HueBand.allCases) { band in
                let selected = band == selection
                let edited = HSLComponent.allCases.contains { model.recipe[.hsl(band, $0)] != nil }
                Button {
                    selection = band
                } label: {
                    Circle()
                        .fill(Color(hue: band.swatchHue / 360, saturation: 0.8, brightness: 0.9))
                        .frame(width: 26, height: 26)
                        .overlay(Circle().strokeBorder(Theme.textPrimary, lineWidth: selected ? 2.5 : 0).padding(-4))
                        .overlay(alignment: .bottom) {
                            if edited { Circle().fill(Theme.accent).frame(width: 5, height: 5).offset(y: 10) }
                        }
                        .frame(maxWidth: .infinity, minHeight: Theme.minTouch)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // Press and hold to see which colors in the photo this band affects.
                .onLongPressGesture(minimumDuration: 0.3, maximumDistance: 20) {
                    selection = band
                } onPressingChanged: { pressing in
                    if pressing {
                        holdTask = Task {
                            try? await Task.sleep(for: .milliseconds(300))
                            guard !Task.isCancelled else { return }
                            model.hslSelectionComponent = nil
                            model.hslSelection = band
                        }
                    } else {
                        holdTask?.cancel()
                        model.hslSelection = nil
                    }
                }
                .accessibilityLabel(band.displayName)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityHint("Press and hold to show these colors in the photo")
                .accessibilityIdentifier("swatch.\(band.rawValue)")
            }
        }
    }
}

/// Small RGB + luma histogram for the photo overlay and the Mac inspector.
struct HistogramView: View {
    let histogram: Histogram

    var body: some View {
        Canvas { context, size in
            func draw(_ bins: [Float], _ color: Color) {
                guard bins.count > 1 else { return }
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for (index, value) in bins.enumerated() {
                    path.addLine(to: CGPoint(x: CGFloat(index) / CGFloat(bins.count - 1) * size.width, y: size.height * (1 - CGFloat(min(value, 1)))))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                context.fill(path, with: .color(color))
            }
            context.blendMode = .plusLighter
            draw(histogram.red, .red.opacity(0.55))
            draw(histogram.green, .green.opacity(0.55))
            draw(histogram.blue, .blue.opacity(0.6))
            context.blendMode = .normal
            draw(histogram.luma, .white.opacity(0.18))
        }
        .accessibilityHidden(true)
    }
}
