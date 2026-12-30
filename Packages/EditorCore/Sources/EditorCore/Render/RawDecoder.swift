import CoreImage
import CoreVideo
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// An original file on disk, plus a stable key for caching its decodes.
public struct PhotoSource: Sendable, Hashable {
    public var url: URL
    /// Identity for caches, e.g. a Photos local identifier. Must change if the file does.
    public var key: String

    public init(url: URL, key: String? = nil) {
        self.url = url
        self.key = key ?? url.path
    }

    public var isRAW: Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .rawImage)
    }

    /// Photos that live on another device have `lightedit-remote://<device>/<asset>`
    /// URLs; `RawDecoder` fetches their decodes from that device.
    public static let remoteScheme = "lightedit-remote"
    public var isRemote: Bool { url.scheme == Self.remoteScheme }
}

/// Decodes photos that live on another device (the phone, when the iPad edits remotely).
public protocol RemoteDecoding: Sendable {
    func info(for source: PhotoSource) async throws -> SourceInfo
    func decode(_ source: PhotoSource, rawStage: RawStageParams, longEdge: Int) async throws -> DecodedImage
}

/// What the decoder learned about a source: camera, size, decoder and defaults.
public struct SourceInfo: Sendable, Hashable, Codable {
    public var isRAW: Bool
    /// As the file names it, e.g. "SONY". Nil from a device with an app older than 1.0.18.
    public var cameraMake: String?
    public var cameraModel: String?
    /// Oriented native pixel size.
    public var nativeSize: CGSize
    /// The decoder version in use, e.g. "9", or "none" for non-RAW files.
    public var decoderVersion: String
    public var supportedDecoderVersions: [String]
    public var defaults: PhotoDefaults
    /// The Fujifilm film simulation the photo was shot with, matching a preset name.
    public var filmSimulation: String?
    /// The Sony Creative Look and adjustments the photo was shot with.
    public var sonyLook: SonyLooks.CameraSettings?
    /// The camera's electronic level (degrees) for upright landscape RAWs that record it.
    public var cameraRoll: Double?
    /// Whether the decoder has a lens profile for this camera and lens (nil: unknown).
    public var lensCorrectionSupported: Bool?
    /// What a file with a RAW's name really holds when it's another kind of image,
    /// e.g. "JPEG"; nil when the file is what its name says. Such a file opens as the
    /// image it is (issue #10).
    public var formatUnderRAWName: String?

    /// "A7R V · RAW 9", as shown in the editor's badge; "TG-6 · JPEG" for a JPEG
    /// under a RAW's name.
    public var badge: String {
        let camera = cameraModel.map(CameraNames.displayName) ?? (isRAW ? "RAW" : "Photo")
        guard isRAW else { return formatUnderRAWName.map { "\(camera) · \($0)" } ?? camera }
        return "\(camera) · RAW \(decoderVersion)"
    }

    public var supportsRAW9: Bool { supportedDecoderVersions.contains(CIRAWDecoderVersion.version9.rawValue) }
}

public enum DecodeError: Error, LocalizedError {
    /// The file, and what was wrong with it when it failed (`OriginalsCache.describe`,
    /// or what failed to decode a file ImageIO can read).
    case unreadable(URL, String)
    case renderFailed
    case notConnected

    public var errorDescription: String? {
        switch self {
        case .unreadable(let url, let detail): "Couldn't read \(OriginalsCache.originalName(url.lastPathComponent)) (\(detail))."
        case .renderFailed: "The image couldn't be decoded."
        case .notConnected: "The device with this photo isn't connected."
        }
    }
}

/// Decodes originals into cached scene-linear intermediates.
///
/// RAWs go through `CIRAWFilter` with the RAW 9 decoder when the camera supports
/// it. The result is rendered once into an RGBA16F buffer and cached; grading then
/// runs on that buffer and never touches the RAW again. Only RAW-stage parameters
/// (noise reduction, sharpness, detail) cause a new decode.
public actor RawDecoder {
    public static let shared = RawDecoder(cache: DecodeCache())

    public let cache: DecodeCache

    /// Where `lightedit-remote` sources come from, while editing another device's library.
    public static let remote = Mutex<(any RemoteDecoding)?>(nil)

    /// Decodes render one at a time: they share the GPU (overlapping them was
    /// slower), and taking turns lets one that nobody waits for any more, such as a
    /// Detail value the slider has already left, be dropped before it starts.
    private let renderGate: RenderGate

    public init(cache: DecodeCache, renderGate: RenderGate = RenderGate()) {
        self.cache = cache
        self.renderGate = renderGate
    }

    /// A `CIRAWFilter` kept for reuse, with what it read from the file.
    private struct OpenRAW {
        let key: String
        /// The RAW-stage settings it's set up for, for good: other settings get a
        /// fresh filter, exactly as before reuse.
        let stage: RawStageParams
        let filter: CIRAWFilter
        let info: SourceInfo
        /// The full-size long edge. `nativeSize` itself shrinks once a small
        /// `scaleFactor` has been set, so it's read before any.
        let nativeLongEdge: Double
        /// Decoded with extended range, which `HighlightHeadroom` rolls off.
        let headroom: Bool
        var resourcesReady = false
    }

    /// The last RAW decoded, for reuse. A `CIRAWFilter` keeps what it renders: RAW 9
    /// decodes every size up to half resolution from one half-resolution pass (about
    /// 1 s on an M4 Pro), and full size from its own pass (about 3 s), so a second
    /// decode of the same photo and settings, at any size in the same half, takes tens
    /// of milliseconds instead. A Detail change needs a new decode anyway, and changing
    /// one filter's settings made it slower each time, so each settings gets its own.
    /// Only one is kept: after a full-size render it holds about 300 MB.
    private var open: OpenRAW?

    /// A decode being rendered, and who's waiting for it.
    private struct Running {
        let token: UUID
        let task: Task<DecodedImage, any Error>
        var waiters: Set<UUID> = []
    }
    private var inFlight: [DecodeCache.Key: Running] = [:]

    /// Drops the kept filter and cached decodes in memory, e.g. on a memory warning.
    public func trimMemory() async {
        open = nil
        await cache.trimMemory()
    }

    /// Drops only the cached decodes in memory (their disk copies stay), keeping the
    /// filter a save or a zoom may be about to reuse.
    public func trimCachedDecodes() async {
        await cache.trimMemory()
    }

    /// The filter for `source` set up for `stage`, reused if it's the last one.
    /// `stage` nil (for `info`) takes any kept filter of the source.
    private func openRAW(_ source: PhotoSource, stage: RawStageParams?) throws -> OpenRAW? {
        if let open, open.key == source.key, stage == nil || open.stage == stage { return open }
        let known = open?.key == source.key ? open?.info : nil
        // Let the old one go first, so two filters' renders are never held at once.
        open = nil
        guard let raw = CIRAWFilter(imageURL: source.url) else { return nil }
        // A file Core Image can't read still gets a filter, with no decoder ("None"), no
        // size and no controls, and it never renders. Say what's wrong with the file
        // instead of opening it as "RAW · RAW None" with Detail doing nothing (issue #10).
        guard raw.nativeSize.width > 0, raw.supportedDecoderVersions.contains(where: { $0 != .none }) else {
            // A JPEG (or HEIC, PNG) under a RAW's name opens as the image it is, through
            // the bitmap path. Issue #10's ORFs were most likely JPEGs saved under their
            // RAW's name: Core Image gives those decoder "None" and no Detail controls.
            if CGImageSourceCreateWithURL(source.url as CFURL, nil).flatMap(Self.formatUnderRAWName) != nil { return nil }
            let decoders = raw.supportedDecoderVersions.map(\.rawValue).joined(separator: ", ")
            throw Self.unreadable(source.url, pixels: true, decoder: "Core Image RAW decoders [\(decoders)], native size \(Int(raw.nativeSize.width))×\(Int(raw.nativeSize.height))")
        }
        let info: SourceInfo
        if let known { info = known } else { info = makeInfo(raw: raw, source: source) }
        let nativeLongEdge = max(raw.nativeSize.width, raw.nativeSize.height)
        let stage = stage ?? RawStageParams(decoderVersion: info.decoderVersion)
        let wanted = CIRAWDecoderVersion(rawValue: stage.decoderVersion)
        if raw.supportedDecoderVersions.contains(wanted) {
            raw.decoderVersion = wanted
        } else if let newest = raw.supportedDecoderVersions.last {
            raw.decoderVersion = newest
        }
        if let value = stage.noiseReduction, raw.isLuminanceNoiseReductionSupported { raw.luminanceNoiseReductionAmount = Float(value / 100) }
        if let value = stage.colorNoise, raw.isColorNoiseReductionSupported { raw.colorNoiseReductionAmount = Float(value / 100) }
        if let value = stage.sharpness, raw.isSharpnessSupported { raw.sharpnessAmount = Float(value / 100) }
        if let value = stage.detail, raw.isDetailSupported { raw.detailAmount = Float(value / 100) }
        if let value = stage.lensCorrection, raw.isLensCorrectionSupported { raw.isLensCorrectionEnabled = value >= 0.5 }
        if let value = stage.moire, raw.isMoireReductionSupported { raw.moireReductionAmount = Float(value / 100) }
        // What the plain decode clips stays past white (see HighlightHeadroom), except in
        // Apple's RAWs, whose plain decode isn't one curve of the extended one.
        let headroom = !Self.isProRAW(raw)
        if headroom { raw.extendedDynamicRangeAmount = 1 }
        let entry = OpenRAW(key: source.key, stage: stage, filter: raw, info: info, nativeLongEdge: nativeLongEdge, headroom: headroom)
        open = entry
        return entry
    }

    private static func remoteDecoder() throws -> any RemoteDecoding {
        guard let remote = remote.withLock({ $0 }) else { throw DecodeError.notConnected }
        return remote
    }

    /// The original's pixel count, for a memory estimate (`MemoryCost`), without
    /// replacing the kept filter (which another photo's editor may be reusing): the
    /// kept filter's size if it's this photo's, else what ImageIO reads from the file.
    public func pixelCount(for source: PhotoSource) -> Double? {
        if let open, open.key == source.key { return Double(open.info.nativeSize.width * open.info.nativeSize.height) }
        guard !source.isRemote,
              let image = CGImageSourceCreateWithURL(source.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { return nil }
        return Double(width * height)
    }

    /// Inspects a source without decoding pixels.
    public func info(for source: PhotoSource) async throws -> SourceInfo {
        if source.isRemote { return try await Self.remoteDecoder().info(for: source) }
        if source.isRAW, let entry = try openRAW(source, stage: nil) { return entry.info }
        return try bitmapInfo(source)
    }

    /// Returns the cached decode at `longEdge` pixels, decoding it if needed.
    public func decode(_ source: PhotoSource, rawStage: RawStageParams, longEdge: Int) async throws -> DecodedImage {
        let key = DecodeCache.Key(photoKey: source.key, rawStage: rawStage, longEdge: longEdge)
        if let cached = await cache.image(for: key) { return cached }
        try Task.checkCancellation()

        let signpostID = Signposts.decode.makeSignpostID()
        let state = Signposts.decode.beginInterval("Decode", id: signpostID, "\(source.url.lastPathComponent, privacy: .public) \(longEdge)")
        defer { Signposts.decode.endInterval("Decode", state) }

        if source.isRemote {
            let decoded = try await Self.remoteDecoder().decode(source, rawStage: rawStage, longEdge: longEdge)
            await cache.insert(decoded, for: key)
            return decoded
        }
        // The same decode asked for twice at once (the editor and its AI masks, say)
        // is done once.
        if let running = joinable(key) { return try await join(key, running) }
        let (image, info) = try await lazyImage(source, rawStage: rawStage, longEdge: longEdge)
        try Task.checkCancellation()
        if let running = joinable(key) { return try await join(key, running) }
        // Memory for the decoder's pass, before the decode can be joined, so joining
        // one never means waiting for memory (MemoryGate). Inside a reservation (an
        // export's decodes) it runs under that one.
        let pixels = Double(info.nativeSize.width * info.nativeSize.height)
        let reservation = try await MemoryGate.shared.reserve("Decode", bytes: MemoryCost.previewDecode(nativePixels: pixels))
        if reservation != nil {
            // Done or started by someone else while this waited.
            if let cached = await cache.image(for: key) { await MemoryGate.shared.release(reservation); return cached }
            if let running = joinable(key) { await MemoryGate.shared.release(reservation); return try await join(key, running) }
        }
        // Off the actor: a decode takes a second or more, and other photos' decodes
        // (and the editor's calls) shouldn't wait behind it.
        let box = UncheckedBox(image)
        let cache = self.cache, gate = renderGate, token = UUID()
        let task = Task.detached(priority: Task.currentPriority) {
            defer {
                Task { await self.finished(key, token: token) }
                Task { await MemoryGate.shared.release(reservation) }
            }
            return try await gate.run(priority: .now) {
                let decoded = try Self.render(box.value, info: info)
                await cache.insert(decoded, for: key)
                return decoded
            }
        }
        let running = Running(token: token, task: task)
        inFlight[key] = running
        return try await join(key, running)
    }

    /// The decode under way for `key`, unless everyone waiting for it has gone.
    private func joinable(_ key: DecodeCache.Key) -> Running? {
        guard let running = inFlight[key], !running.task.isCancelled else { return nil }
        return running
    }

    /// Waits for a decode under way. A caller that's cancelled stops counting as
    /// waiting, and once nobody waits, the decode is cancelled: still in the queue,
    /// it never renders (one already rendering finishes, into the cache).
    private func join(_ key: DecodeCache.Key, _ running: Running) async throws -> DecodedImage {
        let waiter = UUID(), token = running.token
        inFlight[key]?.waiters.insert(waiter)
        return try await withTaskCancellationHandler {
            try await running.task.value
        } onCancel: {
            Task { await self.leave(key, token: token, waiter: waiter) }
        }
    }

    private func leave(_ key: DecodeCache.Key, token: UUID, waiter: UUID) {
        guard inFlight[key]?.token == token else { return }
        inFlight[key]?.waiters.remove(waiter)
        if inFlight[key]?.waiters.isEmpty == true { inFlight[key]?.task.cancel() }
    }

    private func finished(_ key: DecodeCache.Key, token: UUID) {
        if inFlight[key]?.token == token { inFlight[key] = nil }
    }

    /// An unrendered Core Image graph for the source, used for exports and 100% views
    /// where caching a full-resolution buffer would cost too much memory.
    /// `longEdge` of nil means full resolution.
    public func lazyImage(_ source: PhotoSource, rawStage: RawStageParams, longEdge: Int?) async throws -> (CIImage, SourceInfo) {
        if source.isRemote {
            // Only the phone has the original; the preview decode stands in.
            let decoded = try await decode(source, rawStage: rawStage, longEdge: longEdge.map { min($0, 2560) } ?? 2560)
            return (decoded.image, decoded.info)
        }
        if source.isRAW, var entry = try openRAW(source, stage: rawStage) {
            let raw = entry.filter
            if (raw.decoderVersion == .version9 || raw.decoderVersion == .version9DNG) && !entry.resourcesReady {
                try await downloadResources(raw)
                entry.resourcesReady = true
                if open?.filter === raw { open?.resourcesReady = true }
            }
            let scale = longEdge.map { min(1, Double($0) / entry.nativeLongEdge) } ?? 1
            #if targetEnvironment(simulator)
            // Simulator RAW decodes can report the scaled extent with cropped pixels.
            let downscaleAfterDecode = scale < 1
            #else
            // RAW 9's half-resolution pass can crop ProRAW at half size and below.
            let downscaleAfterDecode = scale <= 0.5 && raw.decoderVersion == .version9DNG && Self.isProRAW(raw)
            #endif
            raw.scaleFactor = downscaleAfterDecode ? 1 : Float(scale)
            guard var output = raw.outputImage else {
                OriginalsCache.log.error("Core Image gave no image for \(source.url.lastPathComponent, privacy: .public): RAW \(raw.decoderVersion.rawValue, privacy: .public), native size \(Int(entry.nativeLongEdge), privacy: .public) px long edge, scale \(scale, privacy: .public); \(FileDiagnostics.details(source.url), privacy: .public)")
                throw DecodeError.renderFailed
            }
            if downscaleAfterDecode {
                let e = output.extent
                let target = CGRect(x: 0, y: 0, width: (e.width * scale).rounded(), height: (e.height * scale).rounded())
                output = output
                    .transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
                    .clampedToExtent()
                    .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
                    .cropped(to: target)
            }
            if entry.headroom { output = HighlightHeadroom.apply(output) }
            let info = entry.info
            var resolved = info
            resolved.decoderVersion = raw.decoderVersion.rawValue
            return (output, resolved)
        }

        let (info, pageIndex) = try bitmapInfoWithIndex(source)
        var loaded: CIImage?
        if pageIndex == 0 {
            loaded = CIImage(contentsOf: source.url, options: [.applyOrientationProperty: true])
        }
        if loaded == nil {
            loaded = Self.decodeBitmapWithImageIO(source.url, index: pageIndex, longEdge: longEdge)
        }
        guard var image = loaded else {
            throw Self.unreadable(source.url, pixels: true)
        }
        // Non-RAW files get Core Image's denoise and sharpen in the decode stage, so
        // the Detail tab behaves the same for every file type. At the file's own
        // resolution, before any shrinking, so a preview shows what the export gets:
        // sharpening a shrunken copy looked up to 1.8 times as sharp.
        let noise = (rawStage.noiseReduction ?? 0) / 100
        let sharpness = (rawStage.sharpness ?? 0) / 100
        if noise > 0 || sharpness > 0 {
            image = image.applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": noise * 0.06, "inputSharpness": sharpness * 2])
        }
        if let longEdge {
            let scale = min(1, Double(longEdge) / max(image.extent.width, image.extent.height))
            if scale < 1 {
                image = image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
            }
        }
        return (image, info)
    }

    private static func render(_ image: CIImage, info: SourceInfo) throws -> DecodedImage {
        let extent = image.extent.integral
        let origin = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        guard let buffer = PixelBuffers.make(width: Int(extent.width), height: Int(extent.height)) else {
            throw DecodeError.renderFailed
        }
        let destination = CIRenderDestination(pixelBuffer: buffer)
        destination.colorSpace = RenderContext.linearP3
        let task = try RenderContext.shared.startTask(toRender: origin, from: CGRect(origin: .zero, size: extent.size), to: destination, at: .zero)
        _ = try task.waitUntilCompleted()
        return DecodedImage(pixelBuffer: buffer, info: info)
    }

    private func downloadResources(_ raw: CIRAWFilter) async throws {
        let box = UncheckedBox(raw)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            _ = box.value.downloadResources(timeout: 120) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    private static func isProRAW(_ raw: CIRAWFilter) -> Bool {
        let dng = raw.properties[kCGImagePropertyDNGDictionary as String] as? [String: Any]
        if let profile = dng?["ProfileName"] as? String,
           profile == "Apple Embedded Color Profile" || profile.hasPrefix("Apple ProRAW") {
            return true
        }
        let tiff = raw.properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        if let make = tiff?[kCGImagePropertyTIFFMake as String] as? String,
           make.caseInsensitiveCompare("Apple") == .orderedSame {
            return true
        }
        return false
    }

    private func makeInfo(raw: CIRAWFilter, source: PhotoSource) -> SourceInfo {
        var defaults = PhotoDefaults()
        defaults.values[.temperature] = Double(raw.neutralTemperature)
        defaults.values[.tint] = Double(raw.neutralTint)
        defaults.values[.noiseReduction] = Double(raw.luminanceNoiseReductionAmount) * 100
        defaults.values[.colorNoise] = Double(raw.colorNoiseReductionAmount) * 100
        defaults.values[.sharpness] = Double(raw.sharpnessAmount) * 100
        defaults.values[.detail] = Double(raw.detailAmount) * 100
        let versions = raw.supportedDecoderVersions.map(\.rawValue)
        let preferred = versions.contains(CIRAWDecoderVersion.version9.rawValue) ? CIRAWDecoderVersion.version9.rawValue : (versions.last ?? "none")
        var size = raw.nativeSize
        if [5, 6, 7, 8].contains(raw.orientation.rawValue) { size = CGSize(width: size.height, height: size.width) }
        return SourceInfo(
            isRAW: true,
            cameraMake: Self.properties(source.url).flatMap { Self.tiffText(kCGImagePropertyTIFFMake, in: $0) },
            cameraModel: Self.cameraModel(source.url),
            nativeSize: size,
            decoderVersion: preferred,
            supportedDecoderVersions: versions,
            defaults: defaults,
            filmSimulation: Self.properties(source.url).flatMap(FilmSimulations.detect),
            sonyLook: SonyLooks.read(fileAt: source.url),
            cameraRoll: raw.orientation == .up ? CameraLevel.roll(fileAt: source.url) : nil,
            lensCorrectionSupported: raw.isLensCorrectionSupported
        )
    }

    private func bitmapInfo(_ source: PhotoSource) throws -> SourceInfo {
        try bitmapInfoWithIndex(source).info
    }

    private func bitmapInfoWithIndex(_ source: PhotoSource) throws -> (info: SourceInfo, index: Int) {
        guard let imageSource = CGImageSourceCreateWithURL(source.url as CFURL, nil),
              let bestIndex = Self.bestImageIndex(in: imageSource),
              let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, bestIndex, nil) as? [CFString: Any]
        else { throw Self.unreadable(source.url, pixels: false) }
        var width = properties[kCGImagePropertyPixelWidth] as? Double ?? 0
        var height = properties[kCGImagePropertyPixelHeight] as? Double ?? 0
        if let orientation = properties[kCGImagePropertyOrientation] as? Int, (5...8).contains(orientation) { swap(&width, &height) }
        let primaryProperties = bestIndex == 0
            ? properties
            : (CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any])
        let cameraModel = Self.cameraModel(in: properties) ?? primaryProperties.flatMap(Self.cameraModel(in:))
        let filmSimulation = FilmSimulations.detect(in: properties) ?? primaryProperties.flatMap(FilmSimulations.detect(in:))
        let info = SourceInfo(
            isRAW: false,
            cameraModel: cameraModel,
            nativeSize: CGSize(width: width, height: height),
            decoderVersion: DecoderPin.none.version,
            supportedDecoderVersions: [],
            defaults: .generic,
            filmSimulation: filmSimulation,
            formatUnderRAWName: source.isRAW ? Self.formatUnderRAWName(imageSource) : nil
        )
        return (info, bestIndex)
    }

    /// The kind of image ImageIO reads a file's bytes as, when it isn't RAW data: "JPEG"
    /// for a JPEG under a RAW's name. Nil for RAW data, and for TIFF, which a RAW
    /// Core Image can't decode may read as; opening that as a TIFF would edit the
    /// RAW's embedded thumbnail.
    static func formatUnderRAWName(_ imageSource: CGImageSource) -> String? {
        guard let identifier = CGImageSourceGetType(imageSource) as String?,
              let type = UTType(identifier),
              type.conforms(to: .image), !type.conforms(to: .rawImage), !type.conforms(to: .tiff)
        else { return nil }
        return type.preferredFilenameExtension?.uppercased() ?? identifier
    }

    /// Picks the page with the largest pixel area in a multi-page image (such as a
    /// TIFF whose first page is a small preview thumbnail).
    static func bestImageIndex(in source: CGImageSource) -> Int? {
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        var bestIndex: Int?
        var bestArea: Double = 0
        for index in 0..<count {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Double,
                  let height = properties[kCGImagePropertyPixelHeight] as? Double,
                  width > 0, height > 0
            else { continue }
            let area = width * height
            if area > bestArea {
                bestArea = area
                bestIndex = index
            }
        }
        return bestIndex
    }

    /// Decodes a specific page of a non-RAW image through ImageIO, keeping full bit
    /// depth when possible and applying its EXIF orientation.
    private static func decodeBitmapWithImageIO(_ url: URL, index: Int, longEdge: Int?) -> CIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        if let cgImage = CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCache: false] as CFDictionary) {
            var image = CIImage(cgImage: cgImage)
            if let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
               let orientation = properties[kCGImagePropertyOrientation] as? Int32, orientation != 1 {
                image = image.oriented(forExifOrientation: orientation)
            }
            return image
        }
        if let longEdge {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: longEdge,
            ]
            if let thumb = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) {
                return CIImage(cgImage: thumb)
            }
        }
        return nil
    }

    /// The error for a file that can't be read, logged with what's wrong with it.
    /// `pixels` is true when ImageIO read its properties but Core Image couldn't
    /// decode the image (TIFFs are decoded whole, so that can also be memory).
    /// The error for a file that won't decode, logged with what a problem report needs
    /// to tell why: what the decoder made of it (`decoder`), and the file's first bytes,
    /// storage and kind of place (`FileDiagnostics`).
    private static func unreadable(_ url: URL, pixels: Bool, decoder: String? = nil) -> DecodeError {
        var detail = OriginalsCache.describe(url)
        if pixels { detail += ", image data not decodable" }
        let decoderNote = decoder.map { "; \($0)" } ?? ""
        OriginalsCache.log.error("Couldn't decode \(url.lastPathComponent, privacy: .public): \(detail, privacy: .public)\(decoderNote, privacy: .public); \(FileDiagnostics.details(url), privacy: .public); available memory \(RenderBenchmark.availableMB, privacy: .public) MB")
        return .unreadable(url, detail)
    }

    static func properties(_ url: URL) -> [CFString: Any]? {
        guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any]
    }

    static func cameraModel(_ url: URL) -> String? {
        properties(url).flatMap(cameraModel(in:))
    }

    private static func cameraModel(in properties: [CFString: Any]) -> String? {
        tiffText(kCGImagePropertyTIFFModel, in: properties)
    }

    private static func tiffText(_ key: CFString, in properties: [CFString: Any]) -> String? {
        guard let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] else { return nil }
        return (tiff[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Friendly camera names for the editor badge.
public enum CameraNames {
    public static func displayName(_ model: String) -> String {
        // Sony bodies report e.g. "ILCE-7RM5"; show "A7R V".
        if model.hasPrefix("ILCE-") {
            var body = String(model.dropFirst(5))
            var generation = ""
            if let range = body.range(of: "M", options: .backwards), let number = Int(body[range.upperBound...]) {
                generation = " " + romanNumeral(number)
                body = String(body[..<range.lowerBound])
            }
            return "A" + body + generation
        }
        return model
    }

    private static func romanNumeral(_ number: Int) -> String {
        ["", "I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X"][min(max(number, 0), 10)]
    }
}

/// Moves a non-Sendable reference across an isolation boundary we know is safe.
struct UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
