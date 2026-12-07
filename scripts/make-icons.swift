// Builds every AppIcon image from one 1024 px square master:
//
//   swift scripts/make-icons.swift [--beta] [master.png]
//
// - Default writes AppIcon.appiconset.
// - --beta shifts the aperture to TestFlight blue, adds a crisp BETA badge, and
//   writes AppIconBeta.appiconset (used by scripts/testflight.sh).
// - icon-1024.png: iOS and iPadOS, the master flattened onto the background with no
//   alpha channel (App Store Connect rejects icons that have one).
// - icon-1024-dark.png: the artwork on transparency, so the system's dark backdrop
//   shows through. The background color is keyed out.
// - icon-1024-tinted.png: the dark variant in grayscale, which the system tints.
// - mac-*.png: macOS draws icons as they are, so the artwork sits in a rounded square
//   on the standard 1024 px grid (824 px body, 100 px margin) with a soft shadow.
//
// The master defaults to docs/images/icon.png.
import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = Array(CommandLine.arguments.dropFirst())
let isBeta = args.contains("--beta")
let scriptDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let assetsDir = scriptDir.appending(path: "../App/Resources/Assets.xcassets").standardized
let iconSet = assetsDir.appending(path: isBeta ? "AppIconBeta.appiconset" : "AppIcon.appiconset").standardized
let masterURL = args.first(where: { !$0.hasPrefix("--") }).map(URL.init(fileURLWithPath:))
    ?? scriptDir.appending(path: "../docs/images/icon.png").standardized

try FileManager.default.createDirectory(at: iconSet, withIntermediateDirectories: true)
if isBeta {
    let dest = iconSet.appending(path: "Contents.json")
    if !FileManager.default.fileExists(atPath: dest.path) {
        let src = assetsDir.appending(path: "AppIcon.appiconset/Contents.json")
        try FileManager.default.copyItem(at: src, to: dest)
    }
}

/// The icon's background, #111214.
let background = (r: 0x11, g: 0x12, b: 0x14)

func load(_ url: URL) -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { fatalError("Can't read \(url.path)") }
    return image
}

func save(_ image: CGImage, _ name: String) {
    let url = iconSet.appending(path: name)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("Can't write \(name)") }
    print("wrote \(name) (\(image.width) px\([.none, .noneSkipLast].contains(image.alphaInfo) ? ", no alpha" : ""))")
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func context(_ size: Int, alpha: Bool) -> CGContext {
    CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
        bitmapInfo: alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
    )!
}

func pixels(_ image: CGImage) -> (CGContext, UnsafeMutablePointer<UInt8>) {
    let ctx = context(image.width, alpha: true)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return (ctx, ctx.data!.assumingMemoryBound(to: UInt8.self))
}

func rgbToHSL(_ r: Double, _ g: Double, _ b: Double) -> (h: Double, s: Double, l: Double) {
    let hi = max(r, g, b), lo = min(r, g, b)
    let l = (hi + lo) / 2
    guard hi != lo else { return (0, 0, l) }
    let d = hi - lo
    let s = l > 0.5 ? d / (2 - hi - lo) : d / (hi + lo)
    let h: Double
    switch hi {
    case r: h = ((g - b) / d + (g < b ? 6 : 0)) / 6
    case g: h = ((b - r) / d + 2) / 6
    default: h = ((r - g) / d + 4) / 6
    }
    return (h, s, l)
}

func hslToRGB(_ h: Double, _ s: Double, _ l: Double) -> (Double, Double, Double) {
    guard s > 0 else { return (l, l, l) }
    func hue2rgb(_ p: Double, _ q: Double, _ tIn: Double) -> Double {
        var t = tIn
        if t < 0 { t += 1 }
        if t > 1 { t -= 1 }
        if t < 1.0 / 6 { return p + (q - p) * 6 * t }
        if t < 1.0 / 2 { return q }
        if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
        return p
    }
    let q = l < 0.5 ? l * (1 + s) : l + s - l * s
    let p = 2 * l - q
    return (hue2rgb(p, q, h + 1.0 / 3), hue2rgb(p, q, h), hue2rgb(p, q, h - 1.0 / 3))
}

/// Builds the TestFlight Beta master from the standard icon: shifts the amber
/// aperture to TestFlight blue and stamps a crisp BETA pill whose knockout text
/// stays legible in light, dark and tinted home-screen modes.
func makeBetaMaster(from base: CGImage) -> CGImage {
    let (ctx, ptr) = pixels(base)
    for i in stride(from: 0, to: 1024 * 1024 * 4, by: 4) {
        let r = Double(ptr[i]) / 255
        let g = Double(ptr[i + 1]) / 255
        let b = Double(ptr[i + 2]) / 255
        let distance = abs(Int(ptr[i]) - background.r) + abs(Int(ptr[i + 1]) - background.g) + abs(Int(ptr[i + 2]) - background.b)
        guard distance > 8 else { continue }
        var (h, s, l) = rgbToHSL(r, g, b)
        guard s > 0.08 else { continue }
        // Rotate warm amber (~38°) to TestFlight sky-blue (~202°), lifting
        // saturation slightly so darker blades stay rich cobalt rather than grey.
        h = (h + (164.0 / 360.0)).truncatingRemainder(dividingBy: 1.0)
        s = min(1.0, s * 1.12)
        let (nr, ng, nb) = hslToRGB(h, s, l)
        ptr[i] = UInt8((nr * 255).rounded())
        ptr[i + 1] = UInt8((ng * 255).rounded())
        ptr[i + 2] = UInt8((nb * 255).rounded())
    }

    // Draw the BETA pill near the bottom-center (Core Graphics origin is bottom-left),
    // cleanly overlapping the lower edge of the aperture ring (which reaches y ≈ 96)
    // without leaving a stray sliver underneath, while staying inside the iOS squircle.
    let pill = CGRect(x: (1024 - 396) / 2, y: 108, width: 396, height: 118)
    let bgColor = CGColor(srgbRed: CGFloat(background.r) / 255, green: CGFloat(background.g) / 255, blue: CGFloat(background.b) / 255, alpha: 1)

    // Outer dark knockout border so the pill separates crisply from the aperture ring.
    let outer = pill.insetBy(dx: -20, dy: -20)
    ctx.setFillColor(bgColor)
    ctx.addPath(CGPath(roundedRect: outer, cornerWidth: outer.height / 2, cornerHeight: outer.height / 2, transform: nil))
    ctx.fillPath()

    // Gradient sky-blue capsule matching the recolored aperture highlight.
    let pillPath = CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil)
    ctx.saveGState()
    ctx.addPath(pillPath)
    ctx.clip()
    let topBlue = CGColor(srgbRed: 0.32, green: 0.78, blue: 0.99, alpha: 1)    // #52C7FC
    let bottomBlue = CGColor(srgbRed: 0.07, green: 0.62, blue: 0.92, alpha: 1) // #129EEB
    let gradient = CGGradient(colorsSpace: sRGB, colors: [bottomBlue, topBlue] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: pill.midX, y: pill.minY), end: CGPoint(x: pill.midX, y: pill.maxY), options: [])
    ctx.restoreGState()

    // Heavy tracked "BETA" in the background color so dark/tinted icon modes
    // automatically knock the letters out cleanly and stay crisp at small sizes.
    let baseFont = NSFont.systemFont(ofSize: 72, weight: .heavy) as CTFont
    let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): baseFont,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): bgColor,
        NSAttributedString.Key(kCTKernAttributeName as String): 12.0,
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: "BETA", attributes: attrs))
    let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    let textX = pill.midX - bounds.midX
    let textY = pill.midY - bounds.midY
    ctx.textMatrix = .identity
    ctx.textPosition = CGPoint(x: textX, y: textY)
    CTLineDraw(line, ctx)

    return ctx.makeImage()!
}

let rawMaster = load(masterURL)
precondition(rawMaster.width == 1024 && rawMaster.height == 1024, "The master must be 1024 × 1024")
let master = isBeta ? makeBetaMaster(from: rawMaster) : rawMaster
let full = CGRect(x: 0, y: 0, width: 1024, height: 1024)

// iOS: opaque, no alpha channel.
let opaque = context(1024, alpha: false)
opaque.setFillColor(CGColor(srgbRed: CGFloat(background.r) / 255, green: CGFloat(background.g) / 255, blue: CGFloat(background.b) / 255, alpha: 1))
opaque.fill(full)
opaque.draw(master, in: full)
save(opaque.makeImage()!, "icon-1024.png")

// Dark: key out the background color, with a soft edge so antialiasing stays smooth.
let (darkContext, dark) = pixels(master)
for i in stride(from: 0, to: 1024 * 1024 * 4, by: 4) {
    let distance = abs(Int(dark[i]) - background.r) + abs(Int(dark[i + 1]) - background.g) + abs(Int(dark[i + 2]) - background.b)
    let keep = min(1, max(0, Double(distance - 12) / 36))
    for c in 0..<4 { dark[i + c] = UInt8(Double(dark[i + c]) * keep) }
}
let darkImage = darkContext.makeImage()!
save(darkImage, "icon-1024-dark.png")

// Tinted: grayscale of the dark variant, brightened so the tint reads.
let (tintContext, tint) = pixels(darkImage)
for i in stride(from: 0, to: 1024 * 1024 * 4, by: 4) where tint[i + 3] > 0 {
    let alpha = Double(tint[i + 3]) / 255
    let luma = (0.2126 * Double(tint[i]) + 0.7152 * Double(tint[i + 1]) + 0.0722 * Double(tint[i + 2])) / alpha
    let value = UInt8(min(255, luma * 1.25) * alpha)
    tint[i] = value; tint[i + 1] = value; tint[i + 2] = value
}
save(tintContext.makeImage()!, "icon-1024-tinted.png")

// macOS: rounded square with margins and a shadow, at every size.
let mac = context(1024, alpha: true)
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
mac.saveGState()
mac.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
mac.addPath(shape)
mac.setFillColor(CGColor(srgbRed: CGFloat(background.r) / 255, green: CGFloat(background.g) / 255, blue: CGFloat(background.b) / 255, alpha: 1))
mac.fillPath()
mac.restoreGState()
mac.addPath(shape)
mac.clip()
mac.draw(master, in: body)
let macImage = mac.makeImage()!
for size in [16, 32, 64, 128, 256, 512, 1024] {
    let scaled = context(size, alpha: true)
    scaled.interpolationQuality = .high
    scaled.draw(macImage, in: CGRect(x: 0, y: 0, width: size, height: size))
    save(scaled.makeImage()!, "mac-\(size).png")
}
