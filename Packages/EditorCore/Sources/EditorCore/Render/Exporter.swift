import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ExportFormat: String, CaseIterable, Sendable, Codable, Identifiable {
    case heic, jpeg

    public var id: String { rawValue }
    public var displayName: String { rawValue.uppercased() }
    public var fileExtension: String { self == .heic ? "heic" : "jpg" }
    public var utType: UTType { self == .heic ? .heic : .jpeg }
}

public struct ExportOptions: Sendable, Hashable, Codable {
    public var format: ExportFormat
    /// Long edge in pixels; nil exports at full resolution.
    public var longEdge: Int?
    /// A cap on the output's megapixels, for when the cropped size isn't known yet
    /// (bulk edits, the other device). Applied with `longEdge`; the smaller wins.
    public var maxMegapixels: Double?
    public var quality: Double

    public init(format: ExportFormat = .heic, longEdge: Int? = nil, maxMegapixels: Double? = nil, quality: Double = 0.9) {
        self.format = format
        self.longEdge = longEdge
        self.maxMegapixels = maxMegapixels
        self.quality = quality
    }

}

/// Export sizes by megapixels, and file-size estimates.
public enum ExportSizing {
    /// Offered below full size, when smaller than the photo.
    public static let megapixelPresets: [Double] = [24, 12, 6, 2]

    /// The long edge that gives about `megapixels` for an output of `size`.
    public static func longEdge(megapixels: Double, for size: CGSize) -> Int {
        let long = max(size.width, size.height), short = max(min(size.width, size.height), 1)
        return Int((megapixels * 1_000_000 * long / short).squareRoot().rounded())
    }

    /// The output size for a long edge (never larger than the full size).
    public static func size(longEdge: Int?, full: CGSize) -> CGSize {
        let long = max(full.width, full.height)
        guard let longEdge, long > 0, Double(longEdge) < long else { return full }
        let scale = Double(longEdge) / long
        return CGSize(width: (full.width * scale).rounded(), height: (full.height * scale).rounded())
    }

    /// Estimates the encoded size of a `target`-pixel export from a small sample
    /// encoded with the same format and quality.
    ///
    /// Measured on A7R V files, bytes per pixel barely change from 2 MP to full
    /// size, and run about 0.8× the 1024-pixel sample's (which packs more detail
    /// into each pixel). Within about 15%.
    public static func estimatedBytes(sampleBytes: Int, samplePixels: Double, targetPixels: Double) -> Int {
        guard samplePixels > 0, targetPixels > 0 else { return 0 }
        return Int(Double(sampleBytes) / samplePixels * 0.8 * targetPixels)
    }

    /// Encodes `image` (already small) as an export would, and returns its size in bytes.
    public static func sampleBytes(_ image: CIImage, format: ExportFormat, quality: Double) -> Int? {
        let image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        let context = RenderContext.background
        let options = [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: quality]
        switch format {
        case .heic: return context.heifRepresentation(of: image, format: .RGBA8, colorSpace: RenderContext.displayP3, options: options)?.count
        case .jpeg: return context.jpegRepresentation(of: image, colorSpace: RenderContext.displayP3, options: options)?.count
        }
    }
}

/// How urgently a full-size render is wanted: its place in `RenderGate`'s queue.
public enum RenderPriority: Sendable {
    /// Someone is waiting on this photo ("Save edit now", sharing).
    case now
    /// A single photo's save on leaving the editor.
    case soon
    /// Bulk edits.
    case background
}

/// Runs full-size renders one at a time: by priority, then in order. A 61 MP RAW can
/// need over a gigabyte while it renders, and two at once can exceed an iPhone's
/// memory limit. A bulk edit takes the gate once per photo, so a photo saved during
/// one waits for at most the render in progress.
public actor RenderGate {
    public static let fullSize = RenderGate()

    public init() {}

    private var busy = false
    private var waiting: [(id: UUID, priority: RenderPriority, resume: CheckedContinuation<Void, any Error>)] = []

    /// Runs `work` once the renders ahead of it finish. `queued` is called first if
    /// it has to wait. Cancelled while it waits, it leaves the queue at once.
    public func run<T: Sendable>(
        priority: RenderPriority = .background,
        queued: @Sendable () -> Void = {},
        _ work: @Sendable () async throws -> T
    ) async throws -> T {
        if busy {
            queued()
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    // Cancelled before getting here, the handler below found nothing to remove.
                    if Task.isCancelled { return continuation.resume(throwing: CancellationError()) }
                    let rank = Self.rank(priority)
                    let index = waiting.firstIndex { Self.rank($0.priority) > rank } ?? waiting.endIndex
                    waiting.insert((id, priority, continuation), at: index)
                }
            } onCancel: {
                Task { await self.leave(id) }
            }
        }
        // The gate is this render's now: free, or handed over by the one before.
        busy = true
        defer {
            if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume.resume() }
        }
        try Task.checkCancellation()
        return try await work()
    }

    /// A cancelled render leaves the queue without waiting for its turn. One already
    /// handed the gate finds itself cancelled and passes it on.
    private func leave(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).resume.resume(throwing: CancellationError())
    }

    private static func rank(_ priority: RenderPriority) -> Int {
        switch priority {
        case .now: 0
        case .soon: 1
        case .background: 2
        }
    }
}

/// Full-resolution renders for export and for saving to Photos, through the same
/// grade graph as the preview so colors match.
public enum Exporter {
    /// Renders the recipe and returns encoded image data. Reports coarse progress.
    /// When running in the background on iOS without GPU permission, pauses cleanly
    /// until background GPU access activates or the app returns to the foreground
    /// instead of failing with `DecodeError.renderFailed`. `rendering` is called with
    /// true when the render takes `gate` and false when it lets go, once per attempt.
    public static func render(
        source: PhotoSource,
        recipe: Recipe,
        luts: (any LUTProvider)?,
        options: ExportOptions,
        decoder: RawDecoder = .shared,
        priority: RenderPriority = .background,
        availability: RenderAvailability = .shared,
        gate: RenderGate = .fullSize,
        rendering: @Sendable (_ started: Bool) -> Void = { _ in },
        onPause: @Sendable () -> Void = {},
        queued: @Sendable () -> Void = {},
        progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> Data {
        var retriedForeground = false
        while true {
            try await availability.waitUntilGPUPermitted(onPause: onPause)
            do {
                return try await gate.run(priority: priority, queued: queued) {
                    // Its memory once it's this render's turn, so other jobs (the next
                    // photo's decode, AI masks) wait for it on a full phone instead of
                    // running beside it. Its own decodes and AI masks run under it.
                    let cost = await memoryCost(source: source, options: options, decoder: decoder)
                    return try await MemoryGate.shared.run("Full-size render", bytes: cost, priority: priority) {
                        // Only once it's this render's turn: time spent waiting behind other
                        // renders isn't rendering (`FilesLibrary` guards crash loops by it).
                        rendering(true)
                        defer { rendering(false) }
                        return try await renderNow(source: source, recipe: recipe, luts: luts, options: options, decoder: decoder, progress: progress)
                    }
                }
            } catch DecodeError.renderFailed {
                // If the app entered standby/background mid-render without background
                // GPU permission, wait until GPU access returns and retry this photo.
                if await !availability.isGPUPermitted {
                    try await availability.waitUntilGPUPermitted(onPause: onPause)
                    continue
                }
                guard !retriedForeground else { throw DecodeError.renderFailed }
                retriedForeground = true
                // Core Image fails a render outright (in the RAW decoder, "Failed to
                // submit async execution") when other GPU work leaves too little
                // memory, as while the editor shows a big photo. It's usually gone a
                // moment later.
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// The render's estimated peak memory (`MemoryCost.fullRender`).
    static func memoryCost(source: PhotoSource, options: ExportOptions, decoder: RawDecoder) async -> Int {
        // A remote photo renders from its 2560 px preview decode.
        if source.isRemote { return MemoryCost.fullRender(nativePixels: 2560 * 1707) }
        // A size ImageIO can't read: assume the biggest sensor we test with (61 MP).
        let pixels = await decoder.pixelCount(for: source) ?? 61e6
        // The long edge of a 3:2 frame of that many pixels.
        let long = (pixels * 1.5).squareRoot()
        var scale = options.longEdge.map { min(1, Double($0) / long) } ?? 1
        if let megapixels = options.maxMegapixels, megapixels > 0 { scale = min(scale, (megapixels * 1_000_000 / pixels).squareRoot()) }
        return MemoryCost.fullRender(nativePixels: pixels, outputScale: scale)
    }

    private static func renderNow(
        source: PhotoSource,
        recipe: Recipe,
        luts: (any LUTProvider)?,
        options: ExportOptions,
        decoder: RawDecoder,
        progress: @Sendable (Double) -> Void
    ) async throws -> Data {
        let signpostID = Signposts.export.makeSignpostID()
        let state = Signposts.export.beginInterval("Export", id: signpostID, "\(source.url.lastPathComponent, privacy: .public)")
        defer { Signposts.export.endInterval("Export", state) }

        progress(0.05)
        var options = options
        let capped = (options.maxMegapixels ?? 0) > 0
        let native = capped || options.longEdge != nil ? try await decoder.info(for: source).nativeSize : nil
        if let megapixels = options.maxMegapixels, megapixels > 0, let native {
            let output = Finishing.outputSize(photo: croppedSize(recipe, native: native), recipe: recipe)
            if output.width * output.height > megapixels * 1_000_000 {
                let edge = ExportSizing.longEdge(megapixels: megapixels, for: output)
                options.longEdge = min(options.longEdge ?? edge, edge)
            }
        }
        // Decode enough pixels that the crop still fills the requested size.
        let decodeEdge = options.longEdge.map { edge in native.map { decodeLongEdge(forOutput: edge, recipe: recipe, native: $0) } ?? edge }
        let (base, info) = try await decoder.lazyImage(source, rawStage: recipe.rawStage, longEdge: decodeEdge)
        try Task.checkCancellation()
        progress(0.3)

        var recipe = recipe
        if case .crop(let geometry)? = recipe[.crop], geometry.auto?.isResolved == false,
           let decoded = try? await decoder.decode(source, rawStage: recipe.analysisStage, longEdge: 1024),
           let resolved = await AutoStraightener.resolve(recipe, source: source, image: decoded.image, stamp: HLCStamp(millis: 0, node: "export")) {
            recipe = resolved
        }
        let aiMasks = try await prepareAIMasks(recipe, source: source, decoder: decoder)
        var inputs = GradeInputs(defaults: info.defaults, luts: luts, aiMasks: aiMasks)
        inputs.inpaints = try await prepareInpaints(recipe, source: source, decoder: decoder)
        if usesPresenceGuide(recipe) {
            // Clarity's, dehaze's and the glow's wide blurs at full size more than
            // double peak memory (1.3 → 3.1 GB for a 61 MP dehaze), enough to fail on
            // an iPhone. Blurring the 2560 px decode looks the same, as in the preview.
            inputs.presenceGuide = try await decoder.decode(source, rawStage: recipe.rawStage, longEdge: 2560).image
        }
        var image = GradeGraph.apply(recipe, to: base, inputs: inputs)
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        if let longEdge = options.longEdge {
            let scale = Double(longEdge) / max(image.extent.width, image.extent.height)
            if scale < 1 {
                image = image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
            }
        }
        // Core Image writes an image's properties into the file it encodes.
        image = image.settingProperties(carriedMetadata(from: source))
        try Task.checkCancellation()
        progress(0.4)

        let context = RenderContext.fullSize
        let quality = [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: options.quality]
        let data: Data?
        switch options.format {
        case .heic:
            data = context.heifRepresentation(of: image, format: .RGBA8, colorSpace: RenderContext.displayP3, options: quality)
        case .jpeg:
            data = context.jpegRepresentation(of: image, colorSpace: RenderContext.displayP3, options: quality)
        }
        guard let data else { throw DecodeError.renderFailed }
        progress(1)
        return data
    }

    /// The photo's frame before the crop, in pixels, for an original of `native`
    /// pixels: after lens distortion, four-corner correction, keystone and stretch,
    /// which the crop rect is normalized to. Only extents are computed.
    static func uncroppedFrame(_ recipe: Recipe, native: CGSize) -> CGSize {
        guard native.width >= 1, native.height >= 1 else { return native }
        var uncropped = recipe
        if case .crop(var geometry)? = recipe[.crop] {
            geometry.rect = .full
            uncropped.set(.crop, .crop(geometry), at: HLCStamp(millis: 0, node: "frame"))
        }
        let frame = GradeGraph.geometry(CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: native)), uncropped).extent.size
        guard frame.width.isFinite, frame.height.isFinite, frame.width >= 1, frame.height >= 1 else { return native }
        return frame
    }

    /// The cropped photo's size in pixels, before any border, for an original of `native` pixels.
    static func croppedSize(_ recipe: Recipe, native: CGSize) -> CGSize {
        let frame = uncroppedFrame(recipe, native: native)
        guard case .crop(let geometry)? = recipe[.crop] else { return frame }
        return CGSize(width: frame.width * geometry.rect.width, height: frame.height * geometry.rect.height)
    }

    /// The long edge to decode the original at so that the cropped photo's long edge
    /// comes out at least `longEdge` pixels. The decode scales the whole original, so
    /// what matters is the crop's long edge in pixels, not its fraction of each side:
    /// a portrait crop of a landscape photo has its long edge along the photo's short side.
    static func decodeLongEdge(forOutput longEdge: Int, recipe: Recipe, native: CGSize) -> Int {
        let nativeLong = max(native.width, native.height)
        let cropped = croppedSize(recipe, native: native)
        // Never more than 20× the requested size, as for a sliver of a crop.
        let croppedLong = max(cropped.width, cropped.height, nativeLong * 0.05)
        guard nativeLong >= 1, croppedLong.isFinite else { return longEdge }
        return Int((Double(longEdge) * nativeLong / croppedLong).rounded(.up))
    }

    /// The original's capture metadata for the rendered file: when it was taken, the
    /// camera, lens and exposure. Edits shared from Photos keep them, and "Edit in
    /// LightEditor" can find the photo again by its capture time. Location stays out,
    /// so a render never carries more than the person chose to share; orientation is
    /// already applied to the pixels.
    static func carriedMetadata(from source: PhotoSource) -> [String: Any] {
        guard let file = CGImageSourceCreateWithURL(source.url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [String: Any] else { return [:] }
        var metadata: [String: Any] = [kCGImagePropertyOrientation as String: 1]
        if var exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] {
            // Describe the original's pixels, not the render's.
            for key in [kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension, kCGImagePropertyExifSubjectArea] {
                exif.removeValue(forKey: key as String)
            }
            metadata[kCGImagePropertyExifDictionary as String] = exif
        }
        if let aux = properties[kCGImagePropertyExifAuxDictionary as String] {
            metadata[kCGImagePropertyExifAuxDictionary as String] = aux
        }
        if let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            let kept: [CFString] = [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFSoftware, kCGImagePropertyTIFFDateTime,
                                    kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFCopyright, kCGImagePropertyTIFFImageDescription]
            metadata[kCGImagePropertyTIFFDictionary as String] = tiff.filter { key, _ in kept.contains { $0 as String == key } }
        }
        return metadata
    }

    /// Whether a full-size render of the recipe blurs the 2560 px decode for clarity,
    /// dehaze, bloom or halation, or a mask's clarity or dehaze, so callers that render
    /// many photos can decode it ahead of time.
    public static func usesPresenceGuide(_ recipe: Recipe) -> Bool {
        recipe.scalar(.clarity) != nil || recipe.scalar(.dehaze) != nil || Glow.isActive(recipe)
            || MaskRenderer.needsGuide(recipe.masks)
    }

    /// Makes sure every AI mask in the recipe is computed (they're cached per photo),
    /// so exports and bulk edits never silently drop a mask.
    public static func prepareAIMasks(_ recipe: Recipe, source: PhotoSource, decoder: RawDecoder = .shared) async throws -> AIMaskStore? {
        guard recipe.masks.contains(where: \.usesAI) else { return nil }
        let store = AIMaskStore.store(for: recipe.analysisKey(for: source.key))
        let base = try await decoder.decode(source, rawStage: recipe.analysisStage, longEdge: 2560)
        try await store.prepare(recipe, base: base.image)
        return store
    }

    /// Computes any missing AI fills for Remove spots (cached per photo).
    public static func prepareInpaints(_ recipe: Recipe, source: PhotoSource, decoder: RawDecoder = .shared) async throws -> InpaintStore? {
        guard recipe.retouches.contains(where: { $0.kind == .remove }) else { return nil }
        let store = InpaintStore.store(for: recipe.analysisKey(for: source.key))
        let base = try await decoder.decode(source, rawStage: recipe.analysisStage, longEdge: 2560)
        let stage = recipe.analysisStage
        try await store.prepare(recipe, preview: base.image, fullResolution: {
            try await decoder.lazyImage(source, rawStage: stage, longEdge: nil).0
        })
        return store
    }

    /// Renders to a temporary file named after the original, in a folder of its own,
    /// so two renders of photos with the same name (or of the same photo) never
    /// overwrite each other's file. Remove the file's folder (`removeTemporaryExport`)
    /// once it has been used.
    public static func renderToFile(
        source: PhotoSource,
        recipe: Recipe,
        luts: (any LUTProvider)?,
        options: ExportOptions,
        baseName: String,
        priority: RenderPriority = .background,
        progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> URL {
        let data = try await render(source: source, recipe: recipe, luts: luts, options: options, priority: priority, progress: progress)
        return try writeTemporaryExport(data, named: "\(baseName).\(options.format.fileExtension)")
    }

    /// Writes `data` to a new temporary folder under the given file name.
    public static func writeTemporaryExport(_ data: Data, named name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "Exports/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: name)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Removes a file from `renderToFile` or `writeTemporaryExport`, with its folder.
    public static func removeTemporaryExport(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}
