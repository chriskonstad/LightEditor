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
        LibraryDiagnostics.log(albums: albums, library: self)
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
        let collections = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil)
        guard let collection = collections.firstObject else {
            Log.library.error("FETCH smart album \(subtype.rawValue, privacy: .public) missing")
            return PHAsset.fetchAssets(withLocalIdentifiers: [], options: nil)
        }
        let result = PHAsset.fetchAssets(in: collection, options: options)
        // Diagnostic (2026-11-30): what each source contributes, so the 103 extra
        // RAWs can be named. `every` asks for all of them, the way we used to.
        let every = PHFetchOptions()
        every.predicate = options.predicate
        every.sortDescriptors = options.sortDescriptors
        let all = PHAsset.fetchAssets(in: collection, options: every)
        var sources: [UInt: Int] = [:]
        var hidden = 0
        all.enumerateObjects { asset, _, _ in
            sources[asset.sourceType.rawValue, default: 0] += 1
            if asset.isHidden { hidden += 1 }
        }
        let tally = sources.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: " ")
        Log.library.notice("FETCH smart=\(subtype.rawValue, privacy: .public) collections=\(collections.count, privacy: .public) ours=\(result.count, privacy: .public) allSources=\(all.count, privacy: .public) hidden=\(hidden, privacy: .public) sources=[\(tally, privacy: .public)]")
        return result
    }

    /// The photo's file name in Photos, for a problem report's log.
    public func diagnosticName(for asset: PhotoAsset) async -> String? {
        guard let phAsset = phAsset(asset) else { return "missing" }
        let resources = PHAssetResource.assetResources(for: phAsset)
        let names = resources.filter { [.photo, .alternatePhoto].contains($0.type) }.compactMap(\.filename)
        let name = names.isEmpty ? (resources.compactMap(\.filename).first ?? "?") : names.joined(separator: "+")
        // Two frames of one burst share a burst identifier, and look alike in a
        // thumbnail: that would explain "duplicates" the library doesn't have.
        let burst = phAsset.burstIdentifier.map { " burst=\(LibraryDiagnostics.short($0))" } ?? ""
        return "\(name)\(burst) src=\(phAsset.sourceType.rawValue) sub=\(phAsset.mediaSubtypes.rawValue)"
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
        guard let phAsset = phAsset(asset) else { return nil }
        // Diagnostic (2026-11-30): a tile drawing the wrong photo would show up as
        // an identifier that doesn't match the one asked for.
        if phAsset.localIdentifier != asset.id {
            Log.library.error("THUMB asked=\(LibraryDiagnostics.short(asset.id), privacy: .public) got=\(LibraryDiagnostics.short(phAsset.localIdentifier), privacy: .public)")
        }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        return await requestImage(phAsset, size: pixelSize, contentMode: .aspectFill, options: options)
    }

    public func quickPreview(for asset: PhotoAsset, maxPixelSize: Int) async -> CGImage? {
        guard let phAsset = phAsset(asset) else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .fastFormat
        options.isNetworkAccessAllowed = false
        let size = CGSize(width: maxPixelSize, height: maxPixelSize)
        return await requestImage(phAsset, size: size, contentMode: .aspectFit, options: options)
    }

    private func requestImage(_ asset: PHAsset, size: CGSize, contentMode: PHImageContentMode, options: PHImageRequestOptions) async -> CGImage? {
        let manager = imageManager
        let stream = AsyncStream<CGImage?> { continuation in
            let id = manager.requestImage(for: asset, targetSize: size, contentMode: contentMode, options: options) { image, info in
                #if os(macOS)
                let cgImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                #else
                let cgImage = image?.cgImage
                #endif
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                continuation.yield(cgImage)
                if !degraded || info?[PHImageErrorKey] != nil || (info?[PHImageCancelledKey] as? Bool) == true {
                    continuation.finish()
                }
            }
            continuation.onTermination = { @Sendable _ in manager.cancelImageRequest(id) }
        }
        var best: CGImage?
        for await image in stream where image != nil { best = image }
        return best
    }

    // MARK: Editing

    public func beginEditing(_ asset: PhotoAsset, progress: @escaping @Sendable (Double) -> Void) async throws -> EditingSession {
        guard let phAsset = phAsset(asset) else { throw LibraryError.noOriginal }
        let signpostID = Signposts.library.makeSignpostID()
        let state = Signposts.library.beginInterval("BeginEditing", id: signpostID)
        defer { Signposts.library.endInterval("BeginEditing", state) }

        async let input = contentEditingInput(phAsset)
        let (resource, filename) = try originalResource(phAsset)
        let url = try await download(resource, asset: phAsset, progress: progress)
        let editingInput = try await input

        var stored = StoredEdit.none
        if let data = editingInput?.adjustmentData, AdjustmentFormat.canHandle(identifier: data.formatIdentifier, version: data.formatVersion) {
            stored = (try? .ours(AdjustmentFormat.decode(data.data))) ?? .none
        } else if phAsset.hasAdjustments {
            stored = .foreign(phAsset.adjustmentFormatIdentifier ?? "another app")
        }
        let key = "\(phAsset.localIdentifier)|\(filename)"
        return EditingSession(
            asset: Self.makeAsset(phAsset),
            filename: filename,
            original: PhotoSource(url: url, key: key),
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
        guard let input = try? await contentEditingInput(phAsset), let data = input.adjustmentData,
              let recipe = try? AdjustmentFormat.decode(data.data) else { return .none }
        return .ours(recipe)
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

    private func download(_ resource: PHAssetResource, asset: PHAsset, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let box = UncheckedBox(resource)
        return try await Self.originals.file(named: Self.cacheName(resource, asset: asset)) { destination in
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = true
            options.progressHandler = { value in progress(value) }
            try await PHAssetResourceManager.default().writeData(for: box.value, toFile: destination, options: options)
        }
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
        options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@", range.lowerBound as NSDate, range.upperBound as NSDate)
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var candidates: [HandoffCandidate] = []
        result.enumerateObjects { asset, _, _ in
            guard photo.couldBeTaken(at: asset.creationDate) else { return }
            let resources = PHAssetResource.assetResources(for: asset)
            let names = resources.compactMap(\.filename)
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
