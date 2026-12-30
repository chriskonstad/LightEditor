import CoreImage
#if canImport(AppKit)
import AppKit
#endif
import Foundation
import Photos
import Synchronization
import UniformTypeIdentifiers

/// Apple Photos as the library.
///
/// Edits are saved the Photos way: the original is untouched, the rendered result
/// goes in `PHContentEditingOutput`, and our recipe rides along as
/// `PHAdjustmentData`. iCloud Photos syncs all three, and Revert in Photos works.
public final class PhotoKitLibrary: PhotoLibrary, @unchecked Sendable {
    public let displayName = "Photos"
    private let imageManager = PHCachingImageManager()
    /// One cache for every instance, so an original is never downloaded twice at once.
    private static let originals = OriginalsCache(directory: URL.cachesDirectory.appending(path: "Originals", directoryHint: .isDirectory))
    private static let trimmed = Mutex(false)

    public init() {
        // Once per launch, before any download starts.
        let first = Self.trimmed.withLock { done in defer { done = true }; return !done }
        if first { Self.originals.trim(limit: 3 << 30) }
    }

    public func authorizationStatus() -> LibraryAuthorization {
        Self.map(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    public func requestAuthorization() async -> LibraryAuthorization {
        Self.map(await PHPhotoLibrary.requestAuthorization(for: .readWrite))
    }

    private static func map(_ status: PHAuthorizationStatus) -> LibraryAuthorization {
        switch status {
        case .authorized: .authorized
        case .limited: .limited
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    // MARK: Browsing

    public func albums() async -> [LibraryAlbum] {
        var albums: [LibraryAlbum] = [.raw, .recents, .favorites, .recentlyEdited]
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "localizedTitle", ascending: true)]
        let user = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: options)
        user.enumerateObjects { collection, _, _ in
            albums.append(.user(id: collection.localIdentifier, title: collection.localizedTitle ?? "Album"))
        }
        return albums
    }

    /// The photos this device's library actually owns. A fetch returns every
    /// source by default, so a photo that also arrived through a shared album
    /// comes back twice — once as yours, once as the shared copy — and the list
    /// shows it twice while Photos' own album shows it once. Photos from a shared
    /// album can't be edited anyway; photos synced from a Mac can.
    static let ownSources: PHAssetSourceType = [.typeUserLibrary, .typeiTunesSynced]
    /// How far back "Recently Edited" looks.
    static let recentlyEditedLimit = 500

    /// What to ask Photos for: images, newest first, from the sources this
    /// library owns. An empty `includeAssetSourceTypes` means every source, so
    /// leaving it unset is what listed a shared album's copy as a second photo.
    static func fetchOptions(for album: LibraryAlbum) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.includeAssetSourceTypes = ownSources
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        if case .recentlyEdited = album {
            options.sortDescriptors = [NSSortDescriptor(key: "modificationDate", ascending: false)]
            options.fetchLimit = recentlyEditedLimit
        } else {
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        }
        return options
    }

    public func assets(in album: LibraryAlbum) async -> AssetList {
        let options = Self.fetchOptions(for: album)
        let result: PHFetchResult<PHAsset>
        switch album {
        case .raw:
            result = fetch(smartAlbum: .smartAlbumRAW, options: options)
        case .recents:
            result = PHAsset.fetchAssets(with: options)
        case .favorites:
            result = fetch(smartAlbum: .smartAlbumFavorites, options: options)
        case .recentlyEdited:
            let recent = PHAsset.fetchAssets(with: options)
            var edited: [PhotoAsset] = []
            recent.enumerateObjects { asset, _, _ in
                if asset.adjustmentFormatIdentifier == AdjustmentFormat.identifier { edited.append(Self.makeAsset(asset)) }
            }
            return AssetList(edited)
        case .user(let id, _):
            guard let collection = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject else {
                return .empty
            }
            result = PHAsset.fetchAssets(in: collection, options: options)
        }
        return AssetList(count: result.count) { Self.makeAsset(result.object(at: $0)) }
    }

    private func fetch(smartAlbum subtype: PHAssetCollectionSubtype, options: PHFetchOptions) -> PHFetchResult<PHAsset> {
        guard let collection = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil).firstObject else {
            Log.library.error("Photos has no smart album \(subtype.rawValue, privacy: .public), so that album lists nothing")
            return PHAsset.fetchAssets(withLocalIdentifiers: [], options: nil)
        }
        return PHAsset.fetchAssets(in: collection, options: options)
    }

    static func makeAsset(_ asset: PHAsset) -> PhotoAsset {
        PhotoAsset(
            id: asset.localIdentifier,
            creationDate: asset.creationDate,
            modificationDate: asset.modificationDate,
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            hasAdjustments: asset.hasAdjustments,
            isFavorite: asset.isFavorite
        )
    }

    private func phAsset(_ asset: PhotoAsset) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [asset.id], options: nil).firstObject
    }

    public func thumbnail(for asset: PhotoAsset, pixelSize: CGSize) async -> CGImage? {
        guard let phAsset = phAsset(asset) else {
            Log.library.error("A photo in the list is no longer in the library, so it has no thumbnail")
            return nil
        }
        let assetSize = CGSize(width: phAsset.pixelWidth, height: phAsset.pixelHeight)
        let wanted = Int(pixelSize.width.rounded())
        return await ThumbnailQuality.run(
            requested: pixelSize,
            assetSize: assetSize,
            plans: ThumbnailQuality.plan(for: pixelSize),
            attempt: { [self] plan in
                self.requestImageStream(phAsset, size: plan.targetSize, contentMode: .aspectFill, options: Self.thumbnailOptions(for: plan.mode))
            },
            onUpdate: { _ in },
            onUnresolved: { bestWidth, domain, code in
                Self.logUnresolvedThumbnail(bestWidth: bestWidth, wanted: wanted, domain: domain, code: code)
            }
        )
    }

    public func thumbnails(for asset: PhotoAsset, pixelSize: CGSize) -> AsyncStream<ThumbnailUpdate> {
        AsyncStream { continuation in
            let task = Task { [self] in
                defer { continuation.finish() }
                guard let phAsset = phAsset(asset) else {
                    Log.library.error("A photo in the list is no longer in the library, so it has no thumbnail")
                    return
                }
                let assetSize = CGSize(width: phAsset.pixelWidth, height: phAsset.pixelHeight)
                let wanted = Int(pixelSize.width.rounded())
                _ = await ThumbnailQuality.run(
                    requested: pixelSize,
                    assetSize: assetSize,
                    plans: ThumbnailQuality.plan(for: pixelSize),
                    keepRetryingDelay: .seconds(5),
                    attempt: { [self] plan in
                        self.requestImageStream(phAsset, size: plan.targetSize, contentMode: .aspectFill, options: Self.thumbnailOptions(for: plan.mode))
                    },
                    onUpdate: { update in continuation.yield(update) },
                    onUnresolved: { bestWidth, domain, code in
                        Self.logUnresolvedThumbnail(bestWidth: bestWidth, wanted: wanted, domain: domain, code: code)
                    }
                )
            }
            continuation.onTermination = { @Sendable _ in task.cancel() }
        }
    }

    static func thumbnailOptions(for mode: ThumbnailQuality.AttemptPlan.Mode) -> PHImageRequestOptions {
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        switch mode {
        case .opportunistic:
            options.deliveryMode = .opportunistic
            options.resizeMode = .fast
        case .highQualityExact, .highQualityOversized:
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .exact
        }
        return options
    }

    private static func logUnresolvedThumbnail(bestWidth: Int, wanted: Int, domain: String?, code: Int) {
        if bestWidth == 0 {
            Log.library.error("No image at all for a \(wanted, privacy: .public) px request after retries: \(domain ?? "no error given", privacy: .public) \(code, privacy: .public)")
        } else if let domain {
            Log.library.error("Only a \(bestWidth, privacy: .public) px stand-in for a \(wanted, privacy: .public) px request after retries: \(domain, privacy: .public) \(code, privacy: .public)")
        } else {
            Log.library.error("Photos still returned only a \(bestWidth, privacy: .public) px stand-in for a \(wanted, privacy: .public) px request after retries; keeping loading state")
        }
    }

    public func quickPreview(for asset: PhotoAsset, maxPixelSize: Int) async -> CGImage? {
        guard let phAsset = phAsset(asset) else {
            Log.library.error("A photo being opened is no longer in the library")
            return nil
        }
        let options = PHImageRequestOptions()
        options.deliveryMode = .fastFormat
        options.isNetworkAccessAllowed = false
        let size = CGSize(width: maxPixelSize, height: maxPixelSize)
        var best: CGImage?
        for await delivery in requestImageStream(phAsset, size: size, contentMode: .aspectFit, options: options) {
            if let image = delivery.image { best = image }
        }
        return best
    }

    private func requestImageStream(_ asset: PHAsset, size: CGSize, contentMode: PHImageContentMode, options: PHImageRequestOptions) -> AsyncStream<ThumbnailQuality.RawDelivery> {
        let manager = imageManager
        return AsyncStream<ThumbnailQuality.RawDelivery> { continuation in
            let id = manager.requestImage(for: asset, targetSize: size, contentMode: contentMode, options: options) { image, info in
                #if os(macOS)
                let cgImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                #else
                let cgImage = image?.cgImage
                #endif
                let failure = info?[PHImageErrorKey] as? NSError
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                continuation.yield(ThumbnailQuality.RawDelivery(
                    image: cgImage, degraded: degraded,
                    errorDomain: failure?.domain, errorCode: failure?.code ?? 0,
                    cancelled: cancelled
                ))
                if !degraded || failure != nil || cancelled { continuation.finish() }
            }
            continuation.onTermination = { @Sendable _ in manager.cancelImageRequest(id) }
        }
    }

    // MARK: Editing

    public var supportsEditingFallback: Bool { true }

    #if DEBUG
    private static let forcedOpenFailuresRemaining = Mutex<Int?>(nil)

    /// Consumes one forced open failure configured via `-FailOriginalOpens N`.
    private static func consumeForcedOpenFailure() -> Bool {
        forcedOpenFailuresRemaining.withLock { remaining in
            if remaining == nil {
                remaining = UserDefaults.standard.integer(forKey: "FailOriginalOpens")
            }
            guard let count = remaining, count > 0 else { return false }
            remaining = count - 1
            return true
        }
    }
    #endif

    public func beginEditing(_ asset: PhotoAsset, progress: @escaping @Sendable (Double) -> Void) async throws -> EditingSession {
        guard let phAsset = phAsset(asset) else { throw LibraryError.noOriginal }
        let signpostID = Signposts.library.makeSignpostID()
        let state = Signposts.library.beginInterval("BeginEditing", id: signpostID)
        defer { Signposts.library.endInterval("BeginEditing", state) }

        async let input = contentEditingInput(phAsset)
        let resourceInfo = try? originalResource(phAsset)
        let filename = resourceInfo?.1 ?? "Photo"
        let url: URL
        let primaryCacheName: String?
        if let (resource, _) = resourceInfo {
            primaryCacheName = Self.cacheName(resource, asset: phAsset)
            url = try await download(resource, asset: phAsset, filename: filename, progress: progress)
        } else {
            primaryCacheName = nil
            let placeholderName = Self.cachePrefix(phAsset.localIdentifier) + filename
            guard let fallbackURL = try await Self.originals.storeFallback(
                for: placeholderName,
                fallbacks: imageDataFallbacks(for: phAsset, original: nil, filename: filename, progress: progress)
            ) else {
                throw LibraryError.noOriginal
            }
            url = fallbackURL
        }
        let editingInput = try await input
        let stored = Self.resolveStoredEdit(for: phAsset, input: editingInput)
        let usedFallback = primaryCacheName == nil || url.lastPathComponent != primaryCacheName
        Log.library.notice("Opening \(filename, privacy: .public) from Photos: \(Self.resourceSummary(phAsset, chosen: resourceInfo?.0), privacy: .public)\(usedFallback ? "; using Photos' copy \(OriginalsCache.originalName(url.lastPathComponent))" : "", privacy: .public)")
        let key = usedFallback
            ? "\(phAsset.localIdentifier)|fallback|\(url.lastPathComponent)"
            : "\(phAsset.localIdentifier)|\(filename)"
        return EditingSession(
            asset: Self.makeAsset(phAsset),
            filename: filename,
            original: PhotoSource(url: url, key: key),
            stored: stored,
            token: editingInput
        )
    }

    public func beginEditingWithFallback(_ asset: PhotoAsset, progress: @escaping @Sendable (Double) -> Void) async throws -> EditingSession? {
        guard let phAsset = phAsset(asset) else { throw LibraryError.noOriginal }
        async let input = contentEditingInput(phAsset)
        let resourceInfo = try? originalResource(phAsset)
        let filename = resourceInfo?.1 ?? "Photo"
        let primaryCacheName = resourceInfo.map { Self.cacheName($0.0, asset: phAsset) }
            ?? (Self.cachePrefix(phAsset.localIdentifier) + filename)
        guard let url = try await Self.originals.storeFallback(
            for: primaryCacheName,
            fallbacks: imageDataFallbacks(for: phAsset, original: resourceInfo?.0, filename: filename, progress: progress)
        ) else {
            return nil
        }
        let editingInput = try await input
        let stored = Self.resolveStoredEdit(for: phAsset, input: editingInput)
        Log.library.notice("Opening \(filename, privacy: .public) from Photos' fallback copy \(OriginalsCache.originalName(url.lastPathComponent), privacy: .public): \(Self.resourceSummary(phAsset, chosen: resourceInfo?.0), privacy: .public)")
        return EditingSession(
            asset: Self.makeAsset(phAsset),
            filename: filename,
            original: PhotoSource(url: url, key: "\(phAsset.localIdentifier)|fallback|\(url.lastPathComponent)"),
            stored: stored,
            token: editingInput
        )
    }

    public func storedEdit(for asset: PhotoAsset) async -> StoredEdit {
        guard let phAsset = phAsset(asset) else { return .none }
        guard phAsset.hasAdjustments else { return .none }
        guard phAsset.adjustmentFormatIdentifier == AdjustmentFormat.identifier else {
            return .foreign(phAsset.adjustmentFormatIdentifier ?? "another app")
        }
        let input = try? await contentEditingInput(phAsset)
        return Self.resolveStoredEdit(for: phAsset, input: input)
    }

    private static func resolveStoredEdit(for phAsset: PHAsset, input: PHContentEditingInput?) -> StoredEdit {
        let adjustment = input?.adjustmentData
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "ForceCorruptStoredEdit"),
           phAsset.hasAdjustments,
           (adjustment?.formatIdentifier ?? phAsset.adjustmentFormatIdentifier) == AdjustmentFormat.identifier {
            return StoredEdit.decode(
                adjustmentData: Data("corrupt-edit-debug-hook".utf8),
                formatIdentifier: AdjustmentFormat.identifier,
                formatVersion: AdjustmentFormat.version,
                assetHasAdjustments: true,
                assetFormatIdentifier: AdjustmentFormat.identifier
            )
        }
        #endif
        return StoredEdit.decode(
            adjustmentData: adjustment?.data,
            formatIdentifier: adjustment?.formatIdentifier,
            formatVersion: adjustment?.formatVersion,
            assetHasAdjustments: phAsset.hasAdjustments,
            assetFormatIdentifier: phAsset.adjustmentFormatIdentifier
        )
    }

    /// Picks the RAW resource when there is one (RAW-only or RAW+JPEG), else the photo.
    private func originalResource(_ asset: PHAsset) throws -> (PHAssetResource, String) {
        let resources = PHAssetResource.assetResources(for: asset)
        func isRAW(_ resource: PHAssetResource) -> Bool {
            UTType(resource.uniformTypeIdentifier)?.conforms(to: .rawImage) ?? false
        }
        let originals = resources.filter { [.photo, .alternatePhoto].contains($0.type) }
        guard let chosen = originals.first(where: isRAW) ?? originals.first(where: { $0.type == .photo }) ?? originals.first else {
            throw LibraryError.noOriginal
        }
        return (chosen, chosen.filename ?? "Photo")
    }

    /// "original com.olympus.or-raw-image, of: photo public.jpeg, alternate
    /// com.olympus.or-raw-image", for the log: what Photos holds and which we picked.
    private static func resourceSummary(_ asset: PHAsset, chosen: PHAssetResource?) -> String {
        func name(_ type: PHAssetResourceType) -> String {
            switch type {
            case .photo: "photo"
            case .alternatePhoto: "alternate"
            case .fullSizePhoto: "edited"
            case .adjustmentData: "adjustment data"
            case .adjustmentBasePhoto: "adjustment base"
            case .photoProxy: "proxy"
            default: "type \(type.rawValue)"
            }
        }
        let resources = PHAssetResource.assetResources(for: asset)
        let all = resources.map { "\(name($0.type)) \($0.uniformTypeIdentifier)" }.joined(separator: ", ")
        let picked = chosen.map { "original \(name($0.type)) \($0.uniformTypeIdentifier)" } ?? "no original resource"
        return "\(picked), of: \(all.isEmpty ? "none" : all)"
    }

    /// Cached originals are named "<local identifier, / as _>-<filename>".
    private static func cachePrefix(_ localIdentifier: String) -> String {
        localIdentifier.replacingOccurrences(of: "/", with: "_") + "-"
    }

    /// The name to cache a resource's copy under: its own filename, given the
    /// extension of its type when it has none. ImageIO types a file by its
    /// extension before its bytes — a RAW under an extensionless name reads as a
    /// plain TIFF — and `PHAssetResource.filename` is nullable in OS 27.
    private static func cacheName(_ resource: PHAssetResource, asset: PHAsset) -> String {
        var filename = resource.filename ?? "original"
        if URL(fileURLWithPath: filename).pathExtension.isEmpty,
           let suffix = UTType(resource.uniformTypeIdentifier)?.preferredFilenameExtension {
            filename += ".\(suffix)"
        }
        return cachePrefix(asset.localIdentifier) + filename
    }

    public func discardLocalCopy(of asset: PhotoAsset) async {
        await Self.originals.discard(prefix: Self.cachePrefix(asset.id))
    }

    private func download(_ resource: PHAssetResource, asset: PHAsset, filename: String, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let box = UncheckedBox(resource)
        let cacheName = Self.cacheName(resource, asset: asset)
        #if DEBUG
        let failAll = Self.consumeForcedOpenFailure()
        let failPrimary = failAll || UserDefaults.standard.bool(forKey: "ForcePrimaryOriginalFailure")
        if failAll || failPrimary {
            await Self.originals.discard(prefix: Self.cachePrefix(asset.localIdentifier))
        }
        let fallbacks: [@Sendable () async throws -> OriginalsCache.FallbackSource?] = failAll
            ? []
            : imageDataFallbacks(for: asset, original: resource, filename: filename, progress: progress)
        #else
        let failPrimary = false
        let fallbacks = imageDataFallbacks(for: asset, original: resource, filename: filename, progress: progress)
        #endif
        return try await Self.originals.file(named: cacheName, fetch: { destination in
            if failPrimary {
                try Data("corrupted-by-debug-hook".utf8).write(to: destination, options: .atomic)
                return
            }
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            options.progressHandler = { value in progress(value) }
            try await PHAssetResourceManager.default().writeData(for: box.value, toFile: destination, options: options)
        }, fallbacks: fallbacks)
    }

    /// PhotoKit's other route to an asset's bytes: `PHImageManager.requestImageDataAndOrientation`
    /// for `.original`, then `.unadjusted`, with network access allowed. `original` is
    /// the resource the primary route downloads, when the asset has one.
    private func imageDataFallbacks(
        for asset: PHAsset,
        original: PHAssetResource?,
        filename: String,
        progress: @escaping @Sendable (Double) -> Void
    ) -> [@Sendable () async throws -> OriginalsCache.FallbackSource?] {
        let assetBox = UncheckedBox(asset)
        let originalType = original.flatMap { UTType($0.uniformTypeIdentifier) }
        return [PHImageRequestOptionsVersion.original, .unadjusted].map { version in
            { [self] in
                guard let (data, dataUTI) = await self.requestImageData(for: assetBox.value, version: version, progress: progress) else {
                    return nil
                }
                guard Self.fallback(delivering: dataUTI, canStandInFor: originalType) else {
                    OriginalsCache.log.error("PHImageManager fallback (version \(version.rawValue, privacy: .public)) delivered \(dataUTI ?? "an unknown type", privacy: .public) for a RAW original; not using it")
                    return nil
                }
                let fallbackName = Self.fallbackCacheName(asset: assetBox.value, filename: filename, dataUTI: dataUTI, version: version)
                return OriginalsCache.FallbackSource(name: fallbackName) { destination in
                    try data.write(to: destination, options: .atomic)
                }
            }
        }
    }

    private func requestImageData(
        for asset: PHAsset,
        version: PHImageRequestOptionsVersion,
        progress: @escaping @Sendable (Double) -> Void
    ) async -> (data: Data, dataUTI: String?)? {
        guard !Task.isCancelled else { return nil }
        let options = PHImageRequestOptions()
        options.version = version
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true
        options.isSynchronous = false
        options.progressHandler = { value, _, _, _ in progress(value) }
        let manager = imageManager
        let assetBox = UncheckedBox(asset)
        let optionsBox = UncheckedBox(options)
        struct RequestState {
            var id: PHImageRequestID?
            var cancelled = false
        }
        let state = Mutex(RequestState())
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumed = Mutex(false)
                let id = manager.requestImageDataAndOrientation(for: assetBox.value, options: optionsBox.value) { data, dataUTI, _, info in
                    let first = resumed.withLock { done in defer { done = true }; return !done }
                    guard first else { return }
                    if let error = info?[PHImageErrorKey] as? NSError {
                        OriginalsCache.log.error("PHImageManager fallback (version \(version.rawValue, privacy: .public)) failed: \(error.domain, privacy: .public) \(error.code, privacy: .public) \(error.localizedDescription, privacy: .public)")
                    }
                    guard let data, !data.isEmpty else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: (data, dataUTI))
                }
                let alreadyCancelled = state.withLock { current -> Bool in
                    current.id = id
                    return current.cancelled
                }
                if alreadyCancelled {
                    manager.cancelImageRequest(id)
                }
            }
        } onCancel: {
            let id = state.withLock { current -> PHImageRequestID? in
                current.cancelled = true
                return current.id
            }
            if let id { manager.cancelImageRequest(id) }
        }
    }

    /// Whether bytes from the fallback route can stand in for the original. A RAW
    /// original never falls back to a non-RAW rendition: for a RAW+JPEG pair,
    /// `requestImageDataAndOrientation` hands over the JPEG, and editing that in
    /// place of the RAW (and saving the result) would quietly lose the RAW's range.
    static func fallback(delivering deliveredUTI: String?, canStandInFor originalType: UTType?) -> Bool {
        guard let originalType, originalType.conforms(to: .rawImage) else { return true }
        guard let deliveredUTI, let delivered = UTType(deliveredUTI) else { return false }
        return delivered.conforms(to: .rawImage)
    }

    /// Names a fallback copy after the asset and the UTI PhotoKit actually delivered,
    /// so ImageIO and `PhotoSource.isRAW` always match the bytes on disk.
    private static func fallbackCacheName(
        asset: PHAsset,
        filename: String,
        dataUTI: String?,
        version: PHImageRequestOptionsVersion
    ) -> String {
        let base = (filename as NSString).deletingPathExtension
        let originalExt = (filename as NSString).pathExtension
        let ext: String
        if let dataUTI, let delivered = UTType(dataUTI) {
            if !originalExt.isEmpty, UTType(filenameExtension: originalExt)?.conforms(to: delivered) == true {
                ext = originalExt
            } else {
                ext = delivered.preferredFilenameExtension ?? originalExt
            }
        } else {
            ext = originalExt
        }
        let tag = version == .original ? "fallback" : "unadjusted"
        let leaf = ext.isEmpty ? "\(tag)-\(base)" : "\(tag)-\(base).\(ext)"
        return cachePrefix(asset.localIdentifier) + leaf
    }

    private func contentEditingInput(_ asset: PHAsset) async throws -> PHContentEditingInput? {
        let options = PHContentEditingInputRequestOptions()
        options.isNetworkAccessAllowed = true
        options.canHandleAdjustmentData = { data in
            AdjustmentFormat.canHandle(identifier: data.formatIdentifier, version: data.formatVersion)
        }
        let box = UncheckedBox(asset)
        return await withCheckedContinuation { continuation in
            box.value.requestContentEditingInput(with: options) { input, _ in
                continuation.resume(returning: UncheckedBox(input))
            }
        }.value
    }

    public func save(_ session: EditingSession, recipe: Recipe, rendered: Data, format: ExportFormat) async throws {
        try await saveBatch([PendingEdit(session: session, recipe: recipe, rendered: rendered, format: format)])
    }

    public func saveBatch(_ edits: [PendingEdit]) async throws {
        var changes: [(PHAsset, PHContentEditingOutput)] = []
        for edit in edits {
            guard let phAsset = phAsset(edit.session.asset) else { throw LibraryError.noOriginal }
            guard let input = edit.session.token as? PHContentEditingInput else { throw LibraryError.saveFailed("no editing input") }
            let output = PHContentEditingOutput(contentEditingInput: input)
            output.adjustmentData = PHAdjustmentData(
                formatIdentifier: AdjustmentFormat.identifier,
                formatVersion: AdjustmentFormat.version,
                data: try AdjustmentFormat.encode(edit.recipe)
            )
            let type: UTType = output.supportedRenderedContentTypes.contains(edit.format.utType)
                ? edit.format.utType : (output.defaultRenderedContentType ?? .jpeg)
            try edit.rendered.write(to: try output.renderedContentURL(for: type), options: .atomic)
            changes.append((phAsset, output))
        }
        let box = UncheckedBox(changes)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for (asset, output) in box.value {
                    PHAssetChangeRequest(for: asset).contentEditingOutput = output
                }
            }
        } catch {
            throw LibraryError.saveFailed(error.localizedDescription)
        }
    }

    public func savedImageBytes(for asset: PhotoAsset) async -> Int? {
        guard let phAsset = phAsset(asset),
              let resource = PHAssetResource.assetResources(for: phAsset).first(where: { $0.type == .fullSizePhoto })
        else { return nil }
        // PHAssetResource has no public file size, so count the bytes as they stream
        // in, only from this device.
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        let count = ByteCount()
        return await withCheckedContinuation { continuation in
            PHAssetResourceManager.default().requestData(for: resource, options: options) { data in
                count.add(data.count)
            } completionHandler: { error in
                continuation.resume(returning: error == nil ? count.total : nil)
            }
        }
    }

    public func revert(_ asset: PhotoAsset) async throws {
        guard let phAsset = phAsset(asset) else { throw LibraryError.noOriginal }
        let box = UncheckedBox(phAsset)
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: box.value).revertAssetContentToOriginal()
        }
    }

    /// Adds a file as a new photo. Needs only permission to add photos, so someone
    /// who edits in Files can save edited copies without giving access to their library.
    public func addPhoto(fileAt url: URL, rawAlternate: URL?) async throws {
        try await Self.ensureAccess(.addOnly)
        try await PHPhotoLibrary.shared().performChanges {
            Self.creationRequest(primary: url, rawAlternate: rawAlternate)
        }
    }

    @discardableResult
    private static func creationRequest(primary: URL, rawAlternate: URL?) -> PHAssetCreationRequest {
        let request = PHAssetCreationRequest.forAsset()
        let options = PHAssetResourceCreationOptions()
        options.originalFilename = primary.lastPathComponent
        request.addResource(with: .photo, fileURL: primary, options: options)
        if let rawAlternate {
            let rawOptions = PHAssetResourceCreationOptions()
            rawOptions.originalFilename = rawAlternate.lastPathComponent
            request.addResource(with: .alternatePhoto, fileURL: rawAlternate, options: rawOptions)
        }
        return request
    }

    /// Asks for access when it hasn't been decided; full access covers adding.
    private static func ensureAccess(_ level: PHAccessLevel) async throws {
        let full = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if full == .authorized || full == .limited { return }
        var status = PHPhotoLibrary.authorizationStatus(for: level)
        if status == .notDetermined { status = await PHPhotoLibrary.requestAuthorization(for: level) }
        guard status == .authorized || status == .limited else { throw LibraryError.notAuthorized }
    }

    public func changes() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let observer = ChangeObserver { continuation.yield() }
            PHPhotoLibrary.shared().register(observer)
            continuation.onTermination = { @Sendable _ in PHPhotoLibrary.shared().unregisterChangeObserver(observer) }
        }
    }

    private final class ChangeObserver: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
        let handler: @Sendable () -> Void
        init(_ handler: @escaping @Sendable () -> Void) { self.handler = handler }
        func photoLibraryDidChange(_ changeInstance: PHChange) { handler() }
    }
}

/// Bytes received so far; Photos calls back on one queue at a time.
private final class ByteCount: @unchecked Sendable {
    private(set) var total = 0
    func add(_ bytes: Int) { total += bytes }
}

extension PhotoKitLibrary: SharedPhotoLookup {
    /// Photos from the shared photo's capture time; only those few get their resources read.
    public func candidates(for photo: SharedPhoto) async -> [HandoffCandidate] {
        guard let range = photo.searchRange else { return [] }
        let options = PHFetchOptions()
        options.includeAssetSourceTypes = Self.ownSources
        options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@", range.lowerBound as NSDate, range.upperBound as NSDate)
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var candidates: [HandoffCandidate] = []
        result.enumerateObjects { asset, _, _ in
            guard photo.couldBeTaken(at: asset.creationDate) else { return }
            let resources = PHAssetResource.assetResources(for: asset)
            let originals = resources.filter { [.photo, .alternatePhoto].contains($0.type) }
            let names = (originals.isEmpty ? resources : originals).compactMap(\.filename)
            candidates.append(HandoffCandidate(asset: Self.makeAsset(asset), filenames: names))
        }
        return candidates
    }
}

extension PhotoKitLibrary: EditablePhotoImport {
    /// A new asset with the file as its original and our edit already applied, in one
    /// change (`PHContentEditingOutput(placeholderForCreatedAsset:)`), so Photos shows
    /// the edit and LightEditor reopens it like any of its edits. A RAW+JPEG pair goes
    /// in as the camera app adds it: JPEG as the photo, RAW as the alternate.
    public func addEditablePhoto(original: URL, companion: URL?, recipe: Recipe, rendered: Data, format: ExportFormat) async throws {
        try await Self.ensureAccess(.readWrite)
        let adjustment = PHAdjustmentData(formatIdentifier: AdjustmentFormat.identifier, formatVersion: AdjustmentFormat.version, data: try AdjustmentFormat.encode(recipe))
        let failure = Mutex<(any Error)?>(nil)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = companion.map { Self.creationRequest(primary: $0, rawAlternate: original) }
                    ?? Self.creationRequest(primary: original, rawAlternate: nil)
                guard let placeholder = request.placeholderForCreatedAsset else { return }
                let output = PHContentEditingOutput(placeholderForCreatedAsset: placeholder)
                output.adjustmentData = adjustment
                let type: UTType = output.supportedRenderedContentTypes.contains(format.utType) ? format.utType : (output.defaultRenderedContentType ?? .jpeg)
                do {
                    try rendered.write(to: try output.renderedContentURL(for: type), options: .atomic)
                    request.contentEditingOutput = output
                } catch {
                    failure.withLock { $0 = error }
                }
            }
        } catch {
            throw LibraryError.saveFailed(error.localizedDescription)
        }
        // The photo was added either way; without the rendered image, it's unedited.
        if let error = failure.withLock({ $0 }) { throw LibraryError.saveFailed("The photo was added without its edit: \(error.localizedDescription)") }
    }
}
