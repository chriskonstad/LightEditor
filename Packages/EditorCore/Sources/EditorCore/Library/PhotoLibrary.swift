import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// A photo in the library, independent of PhotoKit so views and tests don't need it.
public struct PhotoAsset: Sendable, Hashable, Identifiable, Codable {
    public var id: String
    public var creationDate: Date?
    /// When the photo or its edit last changed. Nil when the library can't say.
    public var modificationDate: Date?
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var hasAdjustments: Bool
    public var isFavorite: Bool

    public init(
        id: String, creationDate: Date? = nil, modificationDate: Date? = nil,
        pixelWidth: Int = 0, pixelHeight: Int = 0, hasAdjustments: Bool = false, isFavorite: Bool = false
    ) {
        self.id = id
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.hasAdjustments = hasAdjustments
        self.isFavorite = isFavorite
    }

    /// What the photo's thumbnail is made of: its identity and the edit on it.
    /// Grid and filmstrip tiles reload when it changes, so one photo's edit, or a
    /// library change that touched other photos, never re-renders the whole list.
    public var thumbnailKey: String {
        "\(id)|\(modificationDate?.timeIntervalSinceReferenceDate ?? 0)|\(hasAdjustments ? 1 : 0)"
    }
}

public enum LibraryAlbum: Hashable, Sendable, Identifiable, Codable {
    case raw
    case recents
    case favorites
    case recentlyEdited
    case user(id: String, title: String)

    public var id: String {
        switch self {
        case .raw: "raw"
        case .recents: "recents"
        case .favorites: "favorites"
        case .recentlyEdited: "edited"
        case .user(let id, _): id
        }
    }

    public var title: String {
        switch self {
        case .raw: "RAW"
        case .recents: "All Photos"
        case .favorites: "Favorites"
        case .recentlyEdited: "Recently Edited"
        case .user(_, let title): title
        }
    }

    public var systemImage: String {
        switch self {
        case .raw: "camera.aperture"
        case .recents: "photo.on.rectangle"
        case .favorites: "heart"
        case .recentlyEdited: "slider.horizontal.3"
        case .user: "rectangle.stack"
        }
    }
}

public enum LibraryAuthorization: Sendable {
    case notDetermined, denied, limited, authorized
}

/// A lazily materialized list of assets, so a 50 000-photo album opens instantly.
public final class AssetList: @unchecked Sendable {
    public let count: Int
    private let fetch: (Int) -> PhotoAsset
    private let lock = NSLock()
    private var cache: [Int: PhotoAsset] = [:]

    public init(count: Int, fetch: @escaping (Int) -> PhotoAsset) {
        self.count = count
        self.fetch = fetch
    }

    public convenience init(_ assets: [PhotoAsset]) {
        self.init(count: assets.count) { assets[$0] }
    }

    public static let empty = AssetList([])

    public subscript(index: Int) -> PhotoAsset {
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[index] { return hit }
        let asset = fetch(index)
        cache[index] = asset
        return asset
    }

    public func index(of id: String) -> Int? {
        (0..<count).first { self[$0].id == id }
    }
}

/// What the library holds for an asset's edit.
public enum StoredEdit: Sendable, Codable {
    case none
    case ours(Recipe)
    /// Edited in Photos or another app; we can only start from the original.
    case foreign(String)
    /// Our edit is stored on the asset, but couldn't be decoded (corrupt data,
    /// missing adjustment payload, or a newer version). The editor opens the
    /// original, explains why, and leaves the stored edit untouched unless the
    /// user makes new changes.
    case unreadable(String)

    /// Interprets the adjustment metadata PhotoKit reports for an asset.
    ///
    /// Our own adjustment data that can't be decoded — corrupt bytes, a newer
    /// recipe schema, a newer format version, or an asset whose adjustment format
    /// is ours but whose payload didn't arrive — comes back as `.unreadable`
    /// rather than `.none` or `.foreign`.
    public static func decode(
        adjustmentData: Data?,
        formatIdentifier: String?,
        formatVersion: String?,
        assetHasAdjustments: Bool,
        assetFormatIdentifier: String?
    ) -> StoredEdit {
        guard adjustmentData != nil || assetHasAdjustments else { return .none }
        let identifier = formatIdentifier ?? assetFormatIdentifier
        if identifier == AdjustmentFormat.identifier {
            if let version = formatVersion,
               !AdjustmentFormat.canHandle(identifier: AdjustmentFormat.identifier, version: version) {
                return .unreadable("This edit was made by a newer version of the app (format v\(version)).")
            }
            guard let adjustmentData else {
                return .unreadable("The saved edit couldn't be loaded.")
            }
            return decodeRecipeData(adjustmentData)
        }
        if let identifier, !identifier.isEmpty {
            return .foreign(identifier)
        }
        return assetHasAdjustments ? .foreign("another app") : .none
    }

    /// Decodes raw bytes of our own adjustment or sidecar data.
    public static func decodeRecipeData(_ data: Data) -> StoredEdit {
        do {
            return .ours(try AdjustmentFormat.decode(data))
        } catch let error as RecipeCodecError {
            return .unreadable(error.localizedDescription)
        } catch {
            return .unreadable("The saved edit couldn't be read.")
        }
    }
}

/// An open editing session for one asset: the original on disk and its stored edit.
public struct EditingSession: @unchecked Sendable {
    public var asset: PhotoAsset
    public var filename: String
    public var original: PhotoSource
    public var stored: StoredEdit
    /// Opaque library state needed to save, e.g. a `PHContentEditingInput`.
    public var token: AnyObject?

    public init(asset: PhotoAsset, filename: String, original: PhotoSource, stored: StoredEdit, token: AnyObject? = nil) {
        self.asset = asset
        self.filename = filename
        self.original = original
        self.stored = stored
        self.token = token
    }
}

public enum LibraryError: Error, LocalizedError {
    case notAuthorized
    case noOriginal
    case saveFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notAuthorized: "LightEditor doesn't have access to your photos."
        case .noOriginal: "The original file couldn't be loaded."
        case .saveFailed(let reason): "Saving failed: \(reason)"
        }
    }
}

/// One thumbnail delivered for a grid or filmstrip tile.
/// When `isDegraded` is true, it is a low-resolution stand-in while a sharp
/// thumbnail is still being requested.
public struct ThumbnailUpdate: @unchecked Sendable {
    public var image: CGImage
    public var isDegraded: Bool

    public init(image: CGImage, isDegraded: Bool) {
        self.image = image
        self.isDegraded = isDegraded
    }
}

/// Decides whether a delivered thumbnail is sharp enough to stand as a final
/// tile rather than a blurry stand-in, and plans escalating retries when Photos
/// stops early at a tiny stand-in.
public enum ThumbnailQuality {
    /// Minimum share of the requested short edge a final thumbnail must cover.
    /// 68 px or 120 px for a 280 px request (24% / 43%) and 80–96 px for a
    /// 168 px request (48%–57%) all fail this check.
    public static let minimumFillFraction: CGFloat = 0.75

    /// Whether `imageSize` is sharp enough to show as the final tile for a
    /// `requested` aspect-fill size on an asset of `assetSize` pixels (0 when unknown).
    public static func isSharpEnough(
        imageSize: CGSize,
        requested: CGSize,
        assetSize: CGSize = .zero,
        isDegraded: Bool
    ) -> Bool {
        guard !isDegraded else { return false }
        let shortEdge = min(imageSize.width, imageSize.height)
        let wanted = min(requested.width, requested.height)
        guard shortEdge > 0, wanted > 0 else { return false }
        let maxAvailable = (assetSize.width > 0 && assetSize.height > 0)
            ? min(assetSize.width, assetSize.height)
            : wanted
        let target = min(wanted, maxAvailable)
        return shortEdge >= target * minimumFillFraction
    }

    public struct AttemptPlan: Sendable, Equatable {
        public enum Mode: Sendable, Equatable {
            /// Fast path: opportunistic + fast resize (yields a stand-in immediately if needed).
            case opportunistic
            /// Forces high-quality, exact-size delivery instead of a tiny cached stand-in.
            case highQualityExact
            /// Requests a larger target size to bypass an undersized Photos thumbnail bucket.
            case highQualityOversized
        }
        public var mode: Mode
        public var targetSize: CGSize
        public var delayBefore: Duration

        public init(mode: Mode, targetSize: CGSize, delayBefore: Duration) {
            self.mode = mode
            self.targetSize = targetSize
            self.delayBefore = delayBefore
        }
    }

    /// Ordered attempts to get a sharp thumbnail before logging a failure.
    public static func plan(for requested: CGSize, maxAttempts: Int = 6) -> [AttemptPlan] {
        let overshot = CGSize(width: max(requested.width * 2, 512), height: max(requested.height * 2, 512))
        let base: [AttemptPlan] = [
            AttemptPlan(mode: .opportunistic, targetSize: requested, delayBefore: .zero),
            AttemptPlan(mode: .highQualityExact, targetSize: requested, delayBefore: .zero),
            AttemptPlan(mode: .highQualityOversized, targetSize: overshot, delayBefore: .milliseconds(250)),
            AttemptPlan(mode: .highQualityExact, targetSize: requested, delayBefore: .milliseconds(750)),
            AttemptPlan(mode: .highQualityOversized, targetSize: overshot, delayBefore: .seconds(2)),
            AttemptPlan(mode: .highQualityExact, targetSize: requested, delayBefore: .seconds(4)),
        ]
        if maxAttempts <= base.count { return Array(base.prefix(max(maxAttempts, 1))) }
        var result = base
        for i in base.count..<maxAttempts {
            let exact = i.isMultiple(of: 2)
            result.append(AttemptPlan(mode: exact ? .highQualityExact : .highQualityOversized,
                                      targetSize: exact ? requested : overshot,
                                      delayBefore: .seconds(4)))
        }
        return result
    }

    /// One raw delivery from an underlying image loader (PhotoKit or a test fake).
    public struct RawDelivery: @unchecked Sendable {
        public var image: CGImage?
        public var degraded: Bool
        public var errorDomain: String?
        public var errorCode: Int
        public var cancelled: Bool

        public init(image: CGImage?, degraded: Bool = false, errorDomain: String? = nil, errorCode: Int = 0, cancelled: Bool = false) {
            self.image = image
            self.degraded = degraded
            self.errorDomain = errorDomain
            self.errorCode = errorCode
            self.cancelled = cancelled
        }
    }

    /// Runs `plans` (and optionally keeps retrying with `keepRetryingDelay`) until
    /// a sharp image arrives or the task is cancelled. Any undersized or degraded
    /// image is yielded with `isDegraded: true`, never as the final sharp tile.
    public static func run(
        requested: CGSize,
        assetSize: CGSize = .zero,
        plans: [AttemptPlan],
        keepRetryingDelay: Duration? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        attempt: @escaping @Sendable (AttemptPlan) -> AsyncStream<RawDelivery>,
        onUpdate: @escaping @Sendable (ThumbnailUpdate) -> Void,
        onUnresolved: @escaping @Sendable (_ bestWidth: Int, _ errorDomain: String?, _ errorCode: Int) -> Void = { _, _, _ in }
    ) async -> CGImage? {
        var bestStandIn: CGImage?
        var bestStandInShortEdge = 0
        var lastFailure: (domain: String, code: Int)?
        var reportedUnresolved = false

        func runAttempt(_ plan: AttemptPlan) async -> (sharp: CGImage?, cancelled: Bool) {
            if plan.delayBefore > .zero {
                do { try await sleep(plan.delayBefore) } catch { return (nil, true) }
            }
            if Task.isCancelled { return (nil, true) }
            var attemptCancelled = false
            for await delivery in attempt(plan) {
                if let domain = delivery.errorDomain { lastFailure = (domain, delivery.errorCode) }
                if delivery.cancelled { attemptCancelled = true }
                guard let image = delivery.image else { continue }
                let size = CGSize(width: image.width, height: image.height)
                if isSharpEnough(imageSize: size, requested: requested, assetSize: assetSize, isDegraded: delivery.degraded) {
                    onUpdate(ThumbnailUpdate(image: image, isDegraded: false))
                    return (image, false)
                }
                let shortEdge = min(image.width, image.height)
                if shortEdge > bestStandInShortEdge {
                    bestStandIn = image
                    bestStandInShortEdge = shortEdge
                    onUpdate(ThumbnailUpdate(image: image, isDegraded: true))
                }
            }
            return (nil, attemptCancelled || Task.isCancelled)
        }

        for plan in plans {
            let (sharp, cancelled) = await runAttempt(plan)
            if let sharp { return sharp }
            if cancelled { return nil }
        }

        if !reportedUnresolved && !Task.isCancelled {
            reportedUnresolved = true
            onUnresolved(bestStandIn?.width ?? 0, lastFailure?.domain, lastFailure?.code ?? 0)
        }

        if let delay = keepRetryingDelay {
            let overshot = CGSize(width: max(requested.width * 2, 512), height: max(requested.height * 2, 512))
            var toggle = false
            while !Task.isCancelled {
                toggle.toggle()
                let plan = AttemptPlan(mode: toggle ? .highQualityExact : .highQualityOversized,
                                       targetSize: toggle ? requested : overshot,
                                       delayBefore: delay)
                let (sharp, cancelled) = await runAttempt(plan)
                if let sharp { return sharp }
                if cancelled { return nil }
            }
        }
        return nil
    }
}

/// The photo library: Apple Photos in the app, or a folder in tests and demos.
public protocol PhotoLibrary: AnyObject, Sendable {
    var displayName: String { get }
    func authorizationStatus() -> LibraryAuthorization
    func requestAuthorization() async -> LibraryAuthorization
    func albums() async -> [LibraryAlbum]
    func assets(in album: LibraryAlbum) async -> AssetList
    /// A small square-ish thumbnail for grids and filmstrips.
    func thumbnail(for asset: PhotoAsset, pixelSize: CGSize) async -> CGImage?
    /// Progressive thumbnails for grids and filmstrips: may yield a low-res stand-in
    /// (`isDegraded: true`) before the sharp tile (`isDegraded: false`) arrives.
    func thumbnails(for asset: PhotoAsset, pixelSize: CGSize) -> AsyncStream<ThumbnailUpdate>
    /// The asset's current rendition, shown instantly while the original loads.
    func quickPreview(for asset: PhotoAsset, maxPixelSize: Int) async -> CGImage?
    /// Fetches the original (downloading it from iCloud if needed) and the stored edit.
    func beginEditing(_ asset: PhotoAsset, progress: @escaping @Sendable (Double) -> Void) async throws -> EditingSession
    /// Whether this library has a secondary route (`beginEditingWithFallback`) to fetch an original.
    var supportsEditingFallback: Bool { get }
    /// Fetches the original through a secondary route when the primary copy can't be decoded.
    func beginEditingWithFallback(_ asset: PhotoAsset, progress: @escaping @Sendable (Double) -> Void) async throws -> EditingSession?
    /// Forgets any local copy of the asset's original, so the next `beginEditing`
    /// fetches it again: for a copy that turned out not to decode.
    func discardLocalCopy(of asset: PhotoAsset) async
    /// Reads only the stored edit, for bulk edits that build on it.
    func storedEdit(for asset: PhotoAsset) async -> StoredEdit
    /// Saves a non-destructive edit: the rendered image plus the recipe as adjustment data.
    func save(_ session: EditingSession, recipe: Recipe, rendered: Data, format: ExportFormat) async throws
    /// Saves many edits in one library change, so Photos asks for permission once.
    func saveBatch(_ edits: [PendingEdit]) async throws
    func revert(_ asset: PhotoAsset) async throws
    /// Adds a file to the library as a new photo. A RAW+JPEG pair becomes one asset,
    /// with the RAW as the alternate resource, as the camera app does.
    func addPhoto(fileAt url: URL, rawAlternate: URL?) async throws
    /// Yields whenever the library changes.
    func changes() -> AsyncStream<Void>
    /// The size in bytes of the image saved with the asset's edit, when it's on this
    /// device; nil when there's no edit or it isn't known.
    func savedImageBytes(for asset: PhotoAsset) async -> Int?
    /// How to render the image saved with an edit. Photos shows it in place of the
    /// original, so by default it follows the photo's saved image size (`PhotosCopy`);
    /// a folder in Files only needs a preview for its grid.
    func savedImageOptions(for recipe: Recipe, format: ExportFormat) -> ExportOptions
}

extension PhotoLibrary {
    public func thumbnails(for asset: PhotoAsset, pixelSize: CGSize) -> AsyncStream<ThumbnailUpdate> {
        AsyncStream { continuation in
            let task = Task {
                if let image = await thumbnail(for: asset, pixelSize: pixelSize) {
                    continuation.yield(ThumbnailUpdate(image: image, isDegraded: false))
                }
                continuation.finish()
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    public var supportsEditingFallback: Bool { false }

    public func beginEditingWithFallback(_ asset: PhotoAsset, progress: @escaping @Sendable (Double) -> Void) async throws -> EditingSession? { nil }

    public func discardLocalCopy(of asset: PhotoAsset) async {}

    public func addPhoto(fileAt url: URL) async throws {
        try await addPhoto(fileAt: url, rawAlternate: nil)
    }

    public func savedImageBytes(for asset: PhotoAsset) async -> Int? { nil }

    public func savedImageOptions(for recipe: Recipe, format: ExportFormat) -> ExportOptions {
        recipe.photosCopy().exportOptions(format: format)
    }
}

/// A library that can take a photo with an edit attached, as a new photo that stays
/// editable: Photos, for a photo edited in a folder in Files.
public protocol EditablePhotoImport: PhotoLibrary {
    /// Adds `original` (with `companion`, the JPEG of a RAW+JPEG pair) as one new
    /// photo, with `recipe` as its edit and `rendered` as the image it shows.
    func addEditablePhoto(original: URL, companion: URL?, recipe: Recipe, rendered: Data, format: ExportFormat) async throws
}

/// Imports camera files, pairing RAW+JPEG shots that share a base name.
public enum PhotoImporter {
    public struct Group: Sendable, Hashable {
        public var primary: URL
        public var rawAlternate: URL?
    }

    public static func groups(for urls: [URL]) -> [Group] {
        func isRAW(_ url: URL) -> Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) ?? false }
        func isImage(_ url: URL) -> Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false }
        let images = urls.filter(isImage)
        let byName = Dictionary(grouping: images) { $0.deletingPathExtension().lastPathComponent.lowercased() }
        return byName.keys.sorted().compactMap { name in
            let files = byName[name]!
            let raw = files.first(where: isRAW)
            let processed = files.first { !isRAW($0) }
            if let processed { return Group(primary: processed, rawAlternate: raw) }
            if let raw { return Group(primary: raw, rawAlternate: nil) }
            return nil
        }
    }

    /// Imports every group, reporting progress; returns the number of assets created.
    public static func importFiles(_ urls: [URL], into library: any PhotoLibrary, progress: @Sendable (Double) -> Void) async throws -> Int {
        let groups = groups(for: urls)
        for (index, group) in groups.enumerated() {
            try Task.checkCancellation()
            try await library.addPhoto(fileAt: group.primary, rawAlternate: group.rawAlternate)
            progress(Double(index + 1) / Double(max(groups.count, 1)))
        }
        return groups.count
    }
}

/// One edit waiting to be committed by `saveBatch`.
public struct PendingEdit: @unchecked Sendable {
    public var session: EditingSession
    public var recipe: Recipe
    public var rendered: Data
    public var format: ExportFormat

    public init(session: EditingSession, recipe: Recipe, rendered: Data, format: ExportFormat) {
        self.session = session
        self.recipe = recipe
        self.rendered = rendered
        self.format = format
    }
}

/// The format of our recipe inside `PHAdjustmentData`.
public enum AdjustmentFormat {
    public static let identifier = "app.raweditor.recipe"
    public static let version = "1"

    /// Recipes are zlib-compressed JSON to stay well under Photos' size limit.
    public static func encode(_ recipe: Recipe) throws -> Data {
        try (RecipeCodec.encode(recipe) as NSData).compressed(using: .zlib) as Data
    }

    public static func decode(_ data: Data) throws -> Recipe {
        let json = (try? (data as NSData).decompressed(using: .zlib) as Data) ?? data
        return try RecipeCodec.decode(json)
    }

    public static func canHandle(identifier: String, version: String) -> Bool {
        identifier == self.identifier && (Int(version) ?? Int.max) <= (Int(self.version) ?? 0)
    }
}
