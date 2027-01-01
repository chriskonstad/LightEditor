import CoreImage
import Metal
import MetalKit
import QuartzCore

/// How the preview maps image pixels to the view.
public enum PreviewZoom: Hashable, Sendable {
    /// Aspect-fit the whole image.
    case fit
    /// Image pixels per drawable pixel, e.g. 1 for 100%.
    case actual(scale: CGFloat)
}

extension PreviewZoom {
    /// The long edge, in pixels, the uncropped photo needs to look sharp at this zoom,
    /// where zooms are relative to the original (`original` pixels long): `shown` is
    /// the graded image last drawn, made from a source `sourceLongEdge` pixels long.
    /// nil before the canvas has a size.
    ///
    /// Fit comes from the fit itself, never from `PreviewRenderer.zoom`: while the zoom
    /// changes, the renderer still holds the one being left. Leaving 100% took its
    /// scale and asked for full resolution at Fit, so the first frame graded the whole
    /// 61 MP photo, 6 GB on an iPhone, and iOS ended the app.
    public func neededLongEdge(original: Double, shown: CGSize?, sourceLongEdge: Double, drawableSize: CGSize) -> Double? {
        switch self {
        case .actual(let scale):
            return scale * original
        case .fit:
            guard drawableSize.width > 0, drawableSize.height > 0 else { return nil }
            guard let shown, shown.width > 0, shown.height > 0 else { return max(drawableSize.width, drawableSize.height) }
            return PreviewRenderer.fitScale(for: shown, drawableSize: drawableSize) * sourceLongEdge
        }
    }
}

/// Draws the graded image into an `MTKView`, in standard dynamic range.
///
/// The preview shows what saving and exporting produce: 8-bit Display P3 HEIC and
/// JPEG files can't hold anything brighter than white, so neither does the canvas.
/// Drawing extended range let an EDR screen show highlights past white that every
/// saved copy, Photos thumbnail and export clipped (the overexposed-exports report).
///
/// Rendering is pull-based: setting `image` only marks the view dirty, and the view
/// draws at most once per display refresh. At most one frame is in flight; if a new
/// image arrives while the GPU is busy, only the latest one is drawn next. Slider
/// input therefore never queues stale renders. Core Image encodes each frame on a
/// background queue, so the main thread only places the image.
@MainActor
public final class PreviewRenderer: NSObject, MTKViewDelegate {
    public var image: CIImage? { didSet { requestDraw() } }
    public var zoom: PreviewZoom = .fit { didSet { requestDraw() } }
    /// Pan offset in drawable pixels, used when zoomed in.
    public var pan: CGPoint = .zero { didSet { requestDraw() } }
    /// The unedited image for split before/after, the same size as `image`.
    public var before: CIImage? { didSet { requestDraw() } }
    /// Where the before/after divider sits, as a fraction of the view's width;
    /// `before` shows to its left. nil shows no split. The divider stays put in
    /// the view while the image zooms and pans under it.
    public var split: CGFloat? { didSet { requestDraw() } }
    /// The color around the photo (`CanvasBackground`, a viewing preference).
    public var background = CanvasBackground.default.ciColor {
        didSet {
            guard background != oldValue else { return }
            if let view { view.clearColor = clearColor }
            requestDraw()
        }
    }

    /// Called after each frame with its GPU time, for performance overlays and tests.
    public var onFrame: ((Duration) -> Void)?
    /// What `image` is (its zoom and source), for the activity trail: a frame keeps
    /// the label it was drawn with, since the canvas can move on while it draws.
    public var imageLabel = ""
    /// The label of the last frame presented, for `onFrame`.
    public private(set) var lastFrameLabel = ""
    /// Called once, with the frame's label, when a frame is still drawing after
    /// `stallTime`. iOS can end the app in the middle of a heavy frame, before
    /// `onFrame` ever reports it.
    public var onStall: ((String) -> Void)?
    public var stallTime = Duration.seconds(1)
    /// Called, with the frame's overdraw and label, for an overdrawn frame
    /// (`overdrawn(imageSize:in:drawableSize:)`).
    public var onOverdraw: ((Double, String) -> Void)?
    /// The editor grades a source sized for the zoom, so a frame reads at most about
    /// 4 image pixels for each screen pixel (one size step down); zooming out to Fit
    /// once drew the full-resolution frame, 27 on an iPhone, and iOS ended the app.
    public nonisolated static let overdrawLimit = 8.0
    /// A frame that reads fewer image pixels than this is never overdrawn, whatever it
    /// shows: the 1280 px copy drawn small for a moment while the keyboard or a banner
    /// squeezes the canvas reads about a million, which costs nothing.
    public nonisolated static let overdrawFloor = 2_000_000.0
    /// Frames presented so far, and the size of the last one in pixels.
    public private(set) var framesDrawn = 0
    /// The last frame drawn, as Core Image built it, for debug snapshots: window
    /// snapshots leave Metal content out.
    public private(set) var lastFrame: CIImage?
    public private(set) var lastDrawableSize: CGSize = .zero
    /// The canvas's size in pixels for the frame being drawn: ahead of
    /// `lastDrawableSize` (the last frame finished) while a resize is drawing.
    public private(set) var drawableSize: CGSize = .zero
    /// Called when a frame is about to be drawn at a new size, before its image is
    /// read, so the editor can pick a source that suits it for that very frame.
    public var onResize: ((CGSize) -> Void)?

    private weak var view: MTKView?
    private let commandQueue: MTLCommandQueue?
    private var inFlight = false
    private var framesStarted = 0
    private var pending = false
    private let colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    private let renderQueue = DispatchQueue(label: "LightEditor.PreviewRenderer", qos: .userInteractive)

    public override init() {
        commandQueue = RenderContext.device?.makeCommandQueue()
        super.init()
    }

    public func attach(to view: MTKView) {
        self.view = view
        view.device = RenderContext.device
        view.delegate = self
        view.framebufferOnly = false
        view.colorPixelFormat = .rgba16Float
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.autoResizeDrawable = true
        view.clearColor = clearColor
        if let layer = view.layer as? CAMetalLayer {
            layer.colorspace = colorSpace
            // Frames stay within SDR white (`frame`), so there's no headroom to ask
            // for; asking makes the screen raise its backlight for nothing.
            layer.wantsExtendedDynamicRangeContent = false
            layer.isOpaque = true
        }
        requestDraw()
    }

    /// `background` in the drawable's extended linear Display P3, for what shows
    /// before the first frame and while resizing.
    private var clearColor: MTLClearColor {
        let srgb = CGColor(colorSpace: background.colorSpace, components: background.components) ?? CGColor(gray: 0, alpha: 1)
        let c = srgb.converted(to: colorSpace, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        return MTLClearColor(red: Double(c[0]), green: Double(c[1]), blue: Double(c[2]), alpha: 1)
    }

    public func requestDraw() {
        #if os(macOS)
        view?.needsDisplay = true
        #else
        view?.setNeedsDisplay()
        #endif
    }

    /// The image's on-screen rect in drawable pixels (top-left origin) for the current zoom and pan.
    public func imageRect(in drawableSize: CGSize) -> CGRect {
        guard let extent = image?.extent, extent.width > 0, drawableSize.width > 0 else { return .zero }
        let scale = displayScale(for: extent.size, drawableSize: drawableSize)
        let size = CGSize(width: extent.width * scale, height: extent.height * scale)
        return CGRect(
            x: (drawableSize.width - size.width) / 2 + pan.x,
            y: (drawableSize.height - size.height) / 2 + pan.y,
            width: size.width, height: size.height
        )
    }

    /// Image pixels a frame reads for each screen pixel when `imageSize` is drawn into
    /// `rect`: 1 at 100%, 4 at half size, under 1 when the image is enlarged.
    public nonisolated static func overdraw(imageSize: CGSize, in rect: CGRect) -> Double {
        guard imageSize.width > 0, rect.width > 0 else { return 0 }
        let scale = Double(rect.width / imageSize.width)
        return 1 / (scale * scale)
    }

    /// The overdraw of a frame that reads more than `overdrawLimit` image pixels for
    /// each pixel it shows and more than `overdrawFloor` in all; nil for any other.
    public nonisolated static func overdrawn(imageSize: CGSize, in rect: CGRect, drawableSize: CGSize) -> Double? {
        let overdraw = overdraw(imageSize: imageSize, in: rect)
        let shown = rect.intersection(CGRect(origin: .zero, size: drawableSize))
        guard overdraw > overdrawLimit, !shown.isNull, Double(shown.width * shown.height) * overdraw > overdrawFloor else { return nil }
        return overdraw
    }

    public func displayScale(for imageSize: CGSize, drawableSize: CGSize) -> CGFloat {
        switch zoom {
        case .fit:
            Self.fitScale(for: imageSize, drawableSize: drawableSize)
        case .actual(let scale):
            scale
        }
    }

    /// The scale that fits `imageSize` in `drawableSize`, whatever `zoom` is now.
    public nonisolated static func fitScale(for imageSize: CGSize, drawableSize: CGSize) -> CGFloat {
        min(drawableSize.width / imageSize.width, drawableSize.height / imageSize.height)
    }

    /// One frame: `image` scaled into `rect` (drawable pixels, top-left origin)
    /// over the background, with `before` left of the split, limited to what a
    /// saved file holds (`limitedToOutputRange`). Pure, for tests.
    ///
    /// The photo is clipped to `rect`. Once a graph is scaled and offset like
    /// this, Core Image (27) also runs its color kernels outside their extent,
    /// on clear pixels, and its own crops to that extent are dropped as no-ops.
    /// Kernels that turn clear into a color (a positive vignette, negative
    /// dehaze, the clipping overlay) then paint over the background. Masking
    /// with an opaque rect isn't optimized away, so nothing leaks, whatever the
    /// recipe.
    public nonisolated static func frame(image: CIImage?, before: CIImage?, split: CGFloat?, in rect: CGRect,
                                         drawableSize: CGSize, background: CIColor) -> CIImage {
        let bounds = CGRect(origin: .zero, size: drawableSize)
        let output = CIImage(color: background).cropped(to: bounds)
        guard let image, image.extent.width > 0, image.extent.width.isFinite, rect.width > 0 else { return output }
        let scale = rect.width / image.extent.width
        // `rect` uses a top-left origin like SwiftUI; Core Image is bottom-left.
        let onScreen = CGRect(x: rect.minX, y: drawableSize.height - rect.maxY, width: rect.width, height: rect.height)
        func place(_ image: CIImage) -> CIImage {
            image
                .transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: onScreen.minX, y: onScreen.minY))
        }
        var placed = place(image)
        if let before, let split {
            let left = CGRect(x: 0, y: 0, width: drawableSize.width * split, height: drawableSize.height)
            placed = place(before).cropped(to: left).composited(over: placed)
        }
        let visible = onScreen.intersection(bounds)
        guard !visible.isNull, !visible.isEmpty else { return output }
        let clip = CIImage(color: .white).cropped(to: visible)
        placed = placed.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: clip])
        return limitedToOutputRange(placed.composited(over: output))
    }

    /// `image` as saving and exporting store it: each channel clamped to 0...1 in
    /// Display P3, the files' color space (`Exporter`). Clamping in linear P3 is the
    /// same as in the files' gamma-encoded P3, since both map 0 and 1 to themselves;
    /// clamping in the sRGB working space instead would also clip the P3 colors
    /// the files keep.
    public nonisolated static func limitedToOutputRange(_ image: CIImage) -> CIImage {
        guard let p3 = image.matchedFromWorkingSpace(to: RenderContext.linearP3) else { return image }
        let clamped = p3.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
        ])
        return clamped.matchedToWorkingSpace(from: RenderContext.linearP3) ?? image
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        requestDraw()
    }

    public func draw(in view: MTKView) {
        guard !inFlight else {
            pending = true
            return
        }
        guard let commandQueue, let drawable = view.currentDrawable, let commandBuffer = commandQueue.makeCommandBuffer() else { return }

        let drawableSize = view.drawableSize
        if drawableSize != self.drawableSize {
            self.drawableSize = drawableSize
            onResize?(drawableSize)
        }
        let bounds = CGRect(origin: .zero, size: drawableSize)
        let rect = imageRect(in: drawableSize)
        let output = Self.frame(image: image, before: before, split: split, in: rect,
                                drawableSize: drawableSize, background: background)

        // Core Image plans and encodes the frame on the CPU, which can take a few
        // milliseconds for a big graph; do that off the main thread so gestures
        // and controls stay smooth.
        inFlight = true
        lastFrame = output
        framesStarted += 1
        let label = imageLabel
        if let image, onOverdraw != nil, let overdraw = Self.overdrawn(imageSize: image.extent.size, in: rect, drawableSize: drawableSize) {
            onOverdraw?(overdraw, label)
        }
        if onStall != nil {
            let started = framesStarted
            Task { [weak self, stallTime] in
                try? await Task.sleep(for: stallTime)
                guard let self, self.inFlight, self.framesStarted == started else { return }
                self.onStall?(label)
            }
        }
        let frame = Frame(output: output, bounds: bounds, drawable: drawable, commandBuffer: commandBuffer,
                          pixelFormat: view.colorPixelFormat, colorSpace: colorSpace)
        renderQueue.async { [weak self] in
            let signpostID = Signposts.display.makeSignpostID()
            let state = Signposts.display.beginInterval("DisplayFrame", id: signpostID)
            let start = ContinuousClock.now
            let destination = CIRenderDestination(
                width: Int(frame.bounds.width), height: Int(frame.bounds.height),
                pixelFormat: frame.pixelFormat, commandBuffer: frame.commandBuffer,
                mtlTextureProvider: { frame.drawable.texture }
            )
            destination.colorSpace = frame.colorSpace
            do {
                _ = try RenderContext.shared.startTask(toRender: frame.output, from: frame.bounds, to: destination, at: .zero)
            } catch {
                Signposts.display.endInterval("DisplayFrame", state)
                Task { @MainActor in self?.finishFrame(drawableSize: nil, elapsed: nil, label: label) }
                return
            }
            frame.commandBuffer.present(frame.drawable)
            frame.commandBuffer.addCompletedHandler { _ in
                let elapsed = ContinuousClock.now - start
                Signposts.display.endInterval("DisplayFrame", state)
                Task { @MainActor in self?.finishFrame(drawableSize: frame.bounds.size, elapsed: elapsed, label: label) }
            }
            frame.commandBuffer.commit()
        }
    }

    private func finishFrame(drawableSize: CGSize?, elapsed: Duration?, label: String) {
        inFlight = false
        if let drawableSize, let elapsed {
            framesDrawn += 1
            lastDrawableSize = drawableSize
            lastFrameLabel = label
            onFrame?(elapsed)
        }
        if pending {
            pending = false
            requestDraw()
        }
    }
}

/// One frame handed to the render queue.
private struct Frame: @unchecked Sendable {
    let output: CIImage
    let bounds: CGRect
    let drawable: CAMetalDrawable
    let commandBuffer: MTLCommandBuffer
    let pixelFormat: MTLPixelFormat
    let colorSpace: CGColorSpace
}
