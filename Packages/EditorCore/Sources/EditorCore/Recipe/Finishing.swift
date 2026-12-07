import CoreText
import Foundation

/// An sRGB color, components 0...1. Encoded as a compact `[r, g, b]` triple.
public struct SRGBColor: Codable, Sendable, Hashable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = min(max(red, 0), 1)
        self.green = min(max(green, 0), 1)
        self.blue = min(max(blue, 0), 1)
    }

    public static let white = SRGBColor(red: 1, green: 1, blue: 1)
    public static let black = SRGBColor(red: 0, green: 0, blue: 0)

    public init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        self.init(red: try container.decode(Double.self), green: try container.decode(Double.self), blue: try container.decode(Double.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.unkeyedContainer()
        for value in [red, green, blue] { try container.encode((value * 1000).rounded() / 1000) }
    }
}

/// Where a watermark sits on the photo, on a 3 × 3 grid.
public enum WatermarkPosition: String, Codable, Sendable, CaseIterable, Identifiable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight

    public var id: String { rawValue }

    /// Column and row, 0...2, from the top left.
    public var cell: (column: Int, row: Int) {
        let index = Self.allCases.firstIndex(of: self)!
        return (index % 3, index / 3)
    }

    public var displayName: String {
        switch self {
        case .topLeft: "Top left"
        case .top: "Top"
        case .topRight: "Top right"
        case .left: "Left"
        case .center: "Center"
        case .right: "Right"
        case .bottomLeft: "Bottom left"
        case .bottom: "Bottom"
        case .bottomRight: "Bottom right"
        }
    }
}

/// Whether a watermark's placement refers to the photo itself or the whole
/// finished frame (photo plus border/canvas).
public enum WatermarkArea: String, Codable, Sendable, CaseIterable, Identifiable {
    case photo
    case frame

    public var id: String { rawValue }
    public var displayName: String { self == .photo ? "Photo" : "Frame" }
}

/// Font choice for a text watermark: one of the quick built-in presets, or any
/// font installed on the device (including user-installed fonts) by PostScript name.
public enum WatermarkFont: Codable, Sendable, Hashable, Identifiable {
    case system
    case light
    case modern
    case serif
    case editorial
    case mono
    case script
    /// Any installed font, stored by its Core Text PostScript name (e.g. "Futura-Medium").
    case custom(String)

    /// Quick built-in presets shown directly in the Finish panel.
    public static let presets: [WatermarkFont] = [.system, .light, .modern, .serif, .editorial, .mono, .script]

    public var id: String { rawValue }

    public var rawValue: String {
        switch self {
        case .system: "system"
        case .light: "light"
        case .modern: "modern"
        case .serif: "serif"
        case .editorial: "editorial"
        case .mono: "mono"
        case .script: "script"
        case .custom(let name): name
        }
    }

    public init(rawValue: String) {
        switch rawValue {
        case "system", "": self = .system
        case "light": self = .light
        case "modern": self = .modern
        case "serif": self = .serif
        case "editorial": self = .editorial
        case "mono": self = .mono
        case "script": self = .script
        default:
            if let preset = Self.presets.first(where: { $0.postScriptName == rawValue }) {
                self = preset
            } else {
                self = .custom(rawValue)
            }
        }
    }

    public init(from decoder: any Decoder) throws {
        self.init(rawValue: try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .modern: return "Modern"
        case .serif: return "Serif"
        case .editorial: return "Editorial"
        case .mono: return "Mono"
        case .script: return "Signature"
        case .custom(let psName):
            let descriptor = CTFontDescriptorCreateWithNameAndSize(psName as CFString, 14)
            if let matched = CTFontDescriptorCreateMatchingFontDescriptor(descriptor, nil) {
                let font = CTFontCreateWithFontDescriptor(matched, 14, nil)
                return CTFontCopyDisplayName(font) as String
            }
            return psName
        }
    }

    /// PostScript name for Core Text and SwiftUI, or nil for the emphasized system font.
    public var postScriptName: String? {
        switch self {
        case .system: nil
        case .light: "HelveticaNeue-Light"
        case .modern: "AvenirNext-Medium"
        case .serif: "Georgia"
        case .editorial: "Didot"
        case .mono: "Menlo-Regular"
        case .script: "SnellRoundhand"
        case .custom(let psName): psName
        }
    }

    /// Every installed font available on this device, sorted by display name.
    public static func allInstalled() -> [(postScriptName: String, displayName: String)] {
        let collection = CTFontCollectionCreateFromAvailableFonts(nil)
        let descriptors = (CTFontCollectionCreateMatchingFontDescriptors(collection) as? [CTFontDescriptor]) ?? []
        var seen = Set<String>()
        var result: [(postScriptName: String, displayName: String)] = []
        for descriptor in descriptors {
            guard let psName = CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String,
                  !psName.hasPrefix("."), seen.insert(psName).inserted else { continue }
            let display = (CTFontDescriptorCopyAttribute(descriptor, kCTFontDisplayNameAttribute) as? String) ?? psName
            result.append((psName, display))
        }
        return result.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }
}

/// A watermark: text the user typed, or a logo image they imported. There's no
/// default text: a watermark with neither draws nothing. Its size, opacity and
/// margin are scalar parameters of their own, so they get the usual sliders.
///
/// It sits at one of nine grid positions inside the margin (on the photo or the
/// whole frame when a border is present), or, once dragged, wherever `center`
/// puts it — including in the border/frame space. It can be turned by `rotation`
/// and set in any `WatermarkFont`.
public struct Watermark: Codable, Sendable, Hashable {
    public var text: String
    /// A logo in place of the text. When set, the text, color and font are unused.
    public var logo: WatermarkLogo?
    public var position: WatermarkPosition
    /// The text's color. A logo keeps its own colors.
    public var color: SRGBColor
    /// Where the watermark's center is (0...1 from the top left of `area`), set
    /// by dragging it; values outside 0...1 extend into the border/frame space.
    /// Nil uses `position` and the margin.
    public var center: NormalizedPoint?
    /// Degrees, clockwise.
    public var rotation: Double
    /// The text watermark's font.
    public var font: WatermarkFont
    /// Whether grid placement (and `center` coordinates) refer to the photo or the full frame.
    public var area: WatermarkArea

    public init(text: String = "", logo: WatermarkLogo? = nil, position: WatermarkPosition = .bottomRight, color: SRGBColor = .white,
                center: NormalizedPoint? = nil, rotation: Double = 0, font: WatermarkFont = .system, area: WatermarkArea = .photo) {
        self.text = text
        self.logo = logo
        self.position = position
        self.color = color
        self.center = center
        self.rotation = rotation
        self.font = font
        self.area = area
    }

    /// Whether there's anything to draw.
    public var isEmpty: Bool { logo == nil && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // A watermark using defaults encodes identically to before `center`, `rotation`,
    // `font` and `area` existed.
    private enum CodingKeys: String, CodingKey { case text, logo, position, color, center, rotation, font, area }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        logo = try container.decodeIfPresent(WatermarkLogo.self, forKey: .logo)
        position = try container.decode(WatermarkPosition.self, forKey: .position)
        color = try container.decode(SRGBColor.self, forKey: .color)
        center = try container.decodeIfPresent(NormalizedPoint.self, forKey: .center)
        rotation = try container.decodeIfPresent(Double.self, forKey: .rotation) ?? 0
        font = try container.decodeIfPresent(WatermarkFont.self, forKey: .font) ?? .system
        area = try container.decodeIfPresent(WatermarkArea.self, forKey: .area) ?? .photo
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        try container.encodeIfPresent(logo, forKey: .logo)
        try container.encode(position, forKey: .position)
        try container.encode(color, forKey: .color)
        try container.encodeIfPresent(center, forKey: .center)
        if rotation != 0 { try container.encode((rotation * 100).rounded() / 100, forKey: .rotation) }
        if font != .system { try container.encode(font, forKey: .font) }
        if area != .photo { try container.encode(area, forKey: .area) }
    }
}

/// A logo image the recipe refers to by content hash, like a film LUT: the file
/// itself lives in `WatermarkLogoStore` (synced between devices like LUTs) and is
/// sent along with renders done on another device. Masks are never bitmaps in the
/// recipe; neither are logos.
public struct WatermarkLogo: Codable, Sendable, Hashable {
    /// SHA-256 of the stored file.
    public var hash: String
    /// The imported file's name, for display.
    public var name: String
    /// The stored file's extension: "pdf" (vector; SVGs are converted on import)
    /// or "png" (bitmaps, with transparency).
    public var format: String

    public init(hash: String, name: String, format: String) {
        self.hash = hash
        self.name = name
        self.format = format
    }

    public var fileName: String { "\(hash).\(format)" }
}

/// The output settings: a border or canvas around the cropped photo, and a
/// watermark on it. Rendered last, after crop, vignette and grain, in the preview,
/// exports and shares; not in the image saved to Photos, which renders `Recipe.look`.
///
/// Sizes are percentages of the cropped photo's short edge, so they look the same
/// at every resolution.
public enum Finishing {
    /// The keys that change the output frame (not the watermark). The split
    /// before/after view and the tile mapping draw these too, so both sides match in size.
    public static let frameKeys: [ParamKey] = [.borderWidth, .borderBottom, .borderColor, .borderCanvas]
    public static let watermarkKeys: [ParamKey] = [.watermark, .watermarkSize, .watermarkOpacity, .watermarkMargin]
    public static let keys: [ParamKey] = frameKeys + watermarkKeys

    /// The canvas aspect ratios offered for padding, e.g. 4:5 for Instagram. These are
    /// literal (4:5 is portrait for every photo), since the point is the post's shape.
    public static let canvasPresets: [AspectRatio] = [
        AspectRatio(1, 1), AspectRatio(4, 5), AspectRatio(9, 16), AspectRatio(3, 2), AspectRatio(2, 3),
    ]

    /// Where the photo sits on the finished canvas, in pixels with a bottom-left
    /// origin like Core Image. `photo` is pixel-aligned.
    public struct Layout: Sendable, Equatable {
        public var canvas: CGSize
        public var photo: CGRect

        public var isIdentity: Bool { photo.origin == .zero && photo.size == canvas }
    }

    /// Whether the recipe adds a border or pads the canvas.
    public static func hasFrame(_ recipe: Recipe) -> Bool {
        (recipe.scalar(.borderWidth) ?? 0) > 0 || (recipe.scalar(.borderBottom) ?? 0) > 0 || canvas(recipe) != nil
    }

    /// The watermark to draw: nil when there's none or it's empty.
    public static func watermark(_ recipe: Recipe) -> Watermark? {
        guard case .watermark(let mark)? = recipe[.watermark], !mark.isEmpty else { return nil }
        return mark
    }

    public static func borderColor(_ recipe: Recipe) -> SRGBColor {
        if case .color(let color)? = recipe[.borderColor] { return color }
        return .white
    }

    public static func canvas(_ recipe: Recipe) -> AspectRatio? {
        if case .aspect(let aspect)? = recipe[.borderCanvas] { return aspect }
        return nil
    }

    /// The finished canvas for a cropped photo of `size` pixels.
    public static func layout(photo size: CGSize, recipe: Recipe) -> Layout {
        let w = size.width, h = size.height
        guard w > 0, h > 0, hasFrame(recipe) else { return Layout(canvas: size, photo: CGRect(origin: .zero, size: size)) }
        let short = min(w, h)
        let side = ((recipe.scalar(.borderWidth) ?? 0) / 100 * short).rounded()
        let bottom = side + ((recipe.scalar(.borderBottom) ?? 0) / 100 * short).rounded()
        var canvasWidth = w + 2 * side
        var canvasHeight = h + side + bottom
        if let aspect = canvas(recipe) {
            // Only ever pad, never crop the photo.
            let ratio = aspect.value
            if canvasWidth / canvasHeight < ratio {
                canvasWidth = (canvasHeight * ratio).rounded()
            } else {
                canvasHeight = (canvasWidth / ratio).rounded()
            }
        }
        // Extra room from the canvas ratio is shared evenly, keeping the bottom's extra.
        let x = ((canvasWidth - w) / 2).rounded(.down)
        let y = (bottom + (canvasHeight - h - side - bottom) / 2).rounded(.down)
        return Layout(canvas: CGSize(width: canvasWidth, height: canvasHeight), photo: CGRect(x: x, y: y, width: w, height: h))
    }

    /// The size of the finished image for a cropped photo of `size` pixels.
    public static func outputSize(photo size: CGSize, recipe: Recipe) -> CGSize {
        layout(photo: size, recipe: recipe).canvas
    }

    /// The watermark's height (the text's, or the logo's), margin and opacity for a
    /// photo of `size` pixels. A logo keeps its aspect ratio and shrinks to fit
    /// between the margins if it's too wide.
    public static func watermarkMetrics(photo size: CGSize, recipe: Recipe) -> (height: Double, margin: Double, opacity: Double) {
        let short = Double(min(size.width, size.height))
        let height = recipe.scalar(.watermarkSize, defaults: .generic) / 100 * short
        let margin = recipe.scalar(.watermarkMargin, defaults: .generic) / 100 * short
        let opacity = recipe.scalar(.watermarkOpacity, defaults: .generic) / 100
        return (height, margin, opacity)
    }
}

extension ParamKey {
    /// A border, canvas or watermark setting: an output setting, not part of the
    /// look (see `Recipe`).
    public var isOutputSetting: Bool { ParamCatalog.spec(for: self)?.stage == .finishing }

    // Finishing: border, canvas and watermark (see `Finishing`)
    /// Border on every side, in percent of the cropped photo's short edge.
    public static let borderWidth = ParamKey("finish.border.width")
    /// Extra border below the photo, for a gallery or instant-film look.
    public static let borderBottom = ParamKey("finish.border.bottom")
    /// `.color`; absent is white.
    public static let borderColor = ParamKey("finish.border.color")
    /// `.aspect`: pads the canvas to this ratio, e.g. 4:5. Absent fits the border.
    public static let borderCanvas = ParamKey("finish.border.canvas")
    /// `.watermark`; absent is none.
    public static let watermark = ParamKey("finish.watermark")
    /// Watermark height (text or logo) in percent of the cropped photo's short edge.
    public static let watermarkSize = ParamKey("finish.watermark.size")
    public static let watermarkOpacity = ParamKey("finish.watermark.opacity")
    /// Distance from the photo's edges, in percent of its short edge.
    public static let watermarkMargin = ParamKey("finish.watermark.margin")
}
