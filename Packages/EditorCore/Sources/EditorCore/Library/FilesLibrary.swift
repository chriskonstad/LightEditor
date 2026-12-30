import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import QuickLookThumbnailing
import Synchronization
import UniformTypeIdentifiers

/// A folder in Files (iCloud Drive, On My iPhone, an SD card, a share) as a library,
/// edited in place.
///
/// Photos in the folder are never modified, and the only thing written into it is
/// each photo's edit: a sidecar next to the photo, `<file name>.lightedit`, holding
/// exactly the bytes Photos stores as our adjustment data (`AdjustmentFormat`). A
/// folder that can't be written (some SD cards and shares) can be browsed but not
/// edited. The image saved with an edit is only a preview for the grid, so it's small
/// and lives in the app.
///
/// A RAW and a JPEG or HEIC with the same name (a camera's RAW+JPEG) are one photo,
/// and the RAW is the one edited. Subfolders, one level deep, are albums.
public final class FilesLibrary: PhotoLibrary, @unchecked Sendable {
    public static let sidecarExtension = "lightedit"
    /// The long edge of the preview saved with each edit, for the grid and quick open.
    public static let previewLongEdge = 1024

    public let directory: URL
    /// Prefixes every asset ID, so drafts and caches never mix two folders. Empty for
    /// a folder that's the only library (tests).
    public let locationID: String
    public let displayName: String
    private let previews: URL
    private let luts: (any LUTProvider)?
    private let crashGuard: any CrashGuarding
    /// Where previews of edits made elsewhere wait their turn to render.
    private let renderGate: RenderGate
    private let accessing: Bool
    private let presenter: FolderPresenter
    private let queue: OperationQueue

    private struct ScanState {
        var scan: Scan?
        /// Goes up whenever the listing is invalidated, so a scan that was already
        /// running then isn't kept: it may have missed the change.
        var generation = 0
        /// Scans run so far, for tests.
        var count = 0
        /// Set while folder changes are being gathered into one rescan and notification.
        var changePending = false
    }
    private let scanState = Mutex(ScanState())
    /// One scan at a time: callers that arrive meanwhile wait and share its result.
    private let scanning = NSLock()
    /// How long folder changes are gathered before one rescan: iCloud Drive reports
    /// every file it finishes downloading, many a second.
    static let changeDelay = Duration.milliseconds(300)

    /// - Parameters:
    ///   - storage: the app's own folder for this location's previews. Defaults to
    ///     Application Support.
    ///   - luts: the LUTs and logos edits refer to, for previews of edits made elsewhere.
    ///   - crashGuard: guards edited preview renders against crash loops.
    ///   - renderGate: where those preview renders queue (tests use their own).
    public init(
        directory: URL, locationID: String = "", displayName: String? = nil, storage: URL? = nil, luts: (any LUTProvider)? = nil,
        crashGuard: any CrashGuarding = CrashGuard.shared, renderGate: RenderGate = .fullSize
    ) {
        self.directory = directory.standardizedFileURL
        self.locationID = locationID
        self.displayName = displayName ?? directory.lastPathComponent
        self.luts = luts
        self.crashGuard = crashGuard
        self.renderGate = renderGate
        let storage = storage ?? Self.defaultStorage(for: locationID.isEmpty ? directory.path : locationID)
        previews = storage.appending(path: "Previews", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true)
        accessing = directory.startAccessingSecurityScopedResource()
        queue = OperationQueue()
        queue.name = "FilesLibrary"
        queue.maxConcurrentOperationCount = 4
        presenter = FolderPresenter(url: self.directory)
        presenter.onChange = { [weak self] in self?.folderChanged() }
        NSFileCoordinator.addFilePresenter(presenter)
    }

    deinit {
        NSFileCoordinator.removeFilePresenter(presenter)
        if accessing { directory.stopAccessingSecurityScopedResource() }
    }

    static func defaultStorage(for key: String) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return support.appending(path: "FilesLibrary/\(digest(key))", directoryHint: .isDirectory)
    }

    static func digest(_ text: String, bytes: Int = 16) -> String {
        digest(Data(text.utf8), bytes: bytes)
    }

    static func digest(_ data: Data, bytes: Int = 16) -> String {
        SHA256.hash(data: data).prefix(bytes).map { String(format: "%02x", $0) }.joined()
    }

    public func authorizationStatus() -> LibraryAuthorization { .authorized }
    public func requestAuthorization() async -> LibraryAuthorization { .authorized }

    // MARK: Scanning

    struct Photo: Sendable {
        var relativePath: String
        var created: Date?
        /// The JPEG or HEIC shot alongside a RAW.
        var companion: String?
        var isRAW: Bool
    }

    struct Scan: Sendable {
        var photos: [Photo]
        var folders: [String]
        /// Relative paths of photos with a sidecar next to them.
        var edited: Set<String>
        /// When each edited photo's sidecar was last written, so the grid reloads
        /// that one photo's thumbnail when its edit changes.
        var editDates: [String: Date] = [:]
    }

    /// Lists the folder's photos, newest first, pairing RAW+JPEG shots. Names and
    /// dates only, so a folder of thousands lists quickly; the result is kept until
    /// the folder changes.
    func scan() -> Scan {
        if let scan = scanState.withLock({ $0.scan }) { return scan }
        return scanning.withLock {
            let (cached, generation) = scanState.withLock { ($0.scan, $0.generation) }
            if let cached { return cached }  // Scanned while this caller waited.
            let scan = Self.scan(directory)
            scanState.withLock { state in
                state.count += 1
                if state.generation == generation { state.scan = scan }
            }
            return scan
        }
    }

    /// Scans run so far, for tests.
    var scanCount: Int { scanState.withLock { $0.count } }

    /// Forgets the listing, so the next request scans the folder again.
    private func invalidateScan() {
        scanState.withLock { state in
            state.scan = nil
            state.generation += 1
        }
    }

    /// Another app or device changed the folder. Changes are gathered for
    /// `changeDelay` into one rescan and one notification, rather than one per file.
    func folderChanged() {
        let first = scanState.withLock { state -> Bool in
            defer { state.changePending = true }
            return !state.changePending
        }
        guard first else { return }
        Task { [weak self] in
            try? await Task.sleep(for: Self.changeDelay)
            guard let self else { return }
            self.scanState.withLock { state in
                state.changePending = false
                state.scan = nil
                state.generation += 1
            }
            self.notify()
        }
    }

    static func scan(_ directory: URL) -> Scan {
        let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey, .isDirectoryKey]
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return Scan(photos: [], folders: [], edited: []) }
        let base = directory.resolvingSymlinksInPath().path
        func relative(_ url: URL) -> String {
            for prefix in [directory.path, base] where url.path.hasPrefix(prefix + "/") {
                return String(url.path.dropFirst(prefix.count + 1))
            }
            return String(url.resolvingSymlinksInPath().path.dropFirst(base.count + 1))
        }
        var images: [(path: String, created: Date?, isRAW: Bool)] = []
        var folders: [String] = []
        var sidecars: [String: Date] = [:]
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: Set(keys))
            let path = relative(url)
            if values?.isDirectory == true {
                if !path.contains("/") { folders.append(path) }
                continue
            }
            let ext = url.pathExtension.lowercased()
            if ext == sidecarExtension {
                sidecars[String(path.dropLast(sidecarExtension.count + 1))] = values?.contentModificationDate ?? .distantPast
                continue
            }
            guard let type = UTType(filenameExtension: ext), type.conforms(to: .image) else { continue }
            images.append((path, values?.creationDate, type.conforms(to: .rawImage)))
        }
        // A RAW with a JPEG or HEIC of the same name in the same folder is one photo.
        let groups = Dictionary(grouping: images) { ($0.path as NSString).deletingPathExtension.lowercased() }
        var photos: [Photo] = []
        for files in groups.values {
            let raw = files.first(where: \.isRAW)
            let processed = files.first { !$0.isRAW }
            if let raw {
                photos.append(Photo(relativePath: raw.path, created: raw.created, companion: processed?.path, isRAW: true))
                for extra in files where extra.isRAW && extra.path != raw.path {
                    photos.append(Photo(relativePath: extra.path, created: extra.created, isRAW: true))
                }
            } else {
                for file in files { photos.append(Photo(relativePath: file.path, created: file.created, isRAW: false)) }
            }
        }
        photos.sort { a, b in
            if a.created != b.created { return (a.created ?? .distantPast) > (b.created ?? .distantPast) }
            return a.relativePath.localizedStandardCompare(b.relativePath) == .orderedAscending
        }
        // A sidecar named after the JPEG of a RAW+JPEG pair counts for the pair.
        var edited: Set<String> = [], editDates: [String: Date] = [:]
        for photo in photos {
            guard let written = sidecars[photo.relativePath] ?? photo.companion.flatMap({ sidecars[$0] }) else { continue }
            edited.insert(photo.relativePath)
            editDates[photo.relativePath] = written
        }
        return Scan(
            photos: photos,
            folders: folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
            edited: edited,
            editDates: editDates
        )
    }

    // MARK: Browsing

    static let folderAlbumPrefix = "folder/"

    public func albums() async -> [LibraryAlbum] {
        [.recents, .raw, .recentlyEdited] + scan().folders.map { .user(id: Self.folderAlbumPrefix + $0, title: $0) }
    }

    public func assets(in album: LibraryAlbum) async -> AssetList {
        let scan = scan()
        let photos = scan.photos.filter { photo in
            switch album {
            case .raw: photo.isRAW
            case .recentlyEdited: scan.edited.contains(photo.relativePath)
            case .favorites: false
            case .recents: true
            case .user(let id, _):
                id.hasPrefix(Self.folderAlbumPrefix) && photo.relativePath.hasPrefix(id.dropFirst(Self.folderAlbumPrefix.count) + "/")
            }
        }
        return AssetList(count: photos.count) { [self] index in
            let photo = photos[index]
            return PhotoAsset(
                id: id(for: photo.relativePath),
                creationDate: photo.created,
                modificationDate: scan.editDates[photo.relativePath] ?? photo.created,
                hasAdjustments: scan.edited.contains(photo.relativePath)
            )
        }
    }

    public func id(for relativePath: String) -> String {
        locationID.isEmpty ? relativePath : "\(locationID)/\(relativePath)"
    }

    func relativePath(of asset: PhotoAsset) -> String {
        locationID.isEmpty ? asset.id : String(asset.id.dropFirst(locationID.count + 1))
    }

    public func url(for asset: PhotoAsset) -> URL {
        directory.appending(path: relativePath(of: asset), directoryHint: .notDirectory)
    }

    /// The sidecar next to a photo: its whole file name plus `.lightedit`.
    public static func sidecarURL(for photo: URL) -> URL {
        photo.deletingLastPathComponent().appending(path: "\(photo.lastPathComponent).\(sidecarExtension)", directoryHint: .notDirectory)
    }

    /// Whether the file is on this device, rather than a cloud placeholder.
    static func isLocal(_ url: URL) -> Bool {
        guard let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus else { return true }
        return status == .current || status == .downloaded
    }

    public func thumbnail(for asset: PhotoAsset, pixelSize: CGSize) async -> CGImage? {
        let maxPixelSize = Int(max(pixelSize.width, pixelSize.height))
        if let preview = await preview(for: asset) {
            return await EmbeddedPreview.loadInBackground(preview, maxPixelSize: maxPixelSize)
        }
        let file = url(for: asset)
        guard Self.isLocal(file) else {
            // Not downloaded: the file provider's own thumbnail, without fetching the RAW.
            let request = QLThumbnailGenerator.Request(fileAt: file, size: pixelSize, scale: 1, representationTypes: .thumbnail)
            return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
        }
        return await EmbeddedPreview.loadInBackground(file, maxPixelSize: maxPixelSize)
    }

    public func quickPreview(for asset: PhotoAsset, maxPixelSize: Int) async -> CGImage? {
        await thumbnail(for: asset, pixelSize: CGSize(width: maxPixelSize, height: maxPixelSize))
    }

    // MARK: Previews of edits

    /// Previews are named after the photo and the sidecar's bytes, so an edit changed
    /// on another device (a newer sidecar in iCloud Drive) never shows a stale one.
    private func previewURL(_ asset: PhotoAsset, sidecar: Data) -> URL {
        previews.appending(path: "\(Self.digest(relativePath(of: asset)))-\(Self.digest(sidecar.base64EncodedString(), bytes: 8)).heic")
    }

    /// The preview of the photo's edit, rendering it if the edit came from elsewhere.
    /// Nil when the photo has no edit, isn't downloaded yet, or previously crashed
    /// while rendering this edit.
    private func preview(for asset: PhotoAsset) async -> URL? {
        guard let data = await sidecarData(for: asset) else { return nil }
        let sidecarDigest = Self.digest(data, bytes: 32)
        if crashGuard.shouldSkipPreview(for: asset.id, digest: sidecarDigest) { return nil }
        let preview = previewURL(asset, sidecar: data)
        if FileManager.default.fileExists(atPath: preview.path) { return preview }
        let file = url(for: asset)
        guard Self.isLocal(file), let recipe = try? AdjustmentFormat.decode(data) else { return nil }
        let options = ExportOptions(format: .heic, longEdge: Self.previewLongEdge, quality: 0.8)
        let crashGuard = crashGuard, assetID = asset.id
        // Marked only while it renders, not while it waits behind other renders: a
        // crash anywhere in the app while a screenful of previews is queued would
        // otherwise mark every one of them, and the grid would show them unedited.
        guard let rendered = try? await Exporter.render(
            source: source(for: file), recipe: recipe.look, luts: luts, options: options, priority: .background, gate: renderGate,
            rendering: { started in
                if started {
                    crashGuard.beginPreviewRender(assetID: assetID, digest: sidecarDigest)
                } else {
                    crashGuard.endPreviewRender(assetID: assetID, digest: sidecarDigest)
                }
            }
        ) else { return nil }
        try? writePreview(rendered, for: asset, sidecar: data)
        return preview
    }

    private func writePreview(_ image: Data, for asset: PhotoAsset, sidecar: Data) throws {
        let prefix = Self.digest(relativePath(of: asset)) + "-"
        for old in (try? FileManager.default.contentsOfDirectory(atPath: previews.path)) ?? [] where old.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: previews.appending(path: old))
        }
        try image.write(to: previewURL(asset, sidecar: sidecar), options: .atomic)
    }

    // MARK: Editing

    private func source(for file: URL) -> PhotoSource {
        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let stamp = values?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0
        return PhotoSource(url: file, key: "files|\(file.path)|\(stamp)|\(values?.fileSize ?? 0)")
    }

    public func beginEditing(_ asset: PhotoAsset, progress: @escaping @Sendable (Double) -> Void) async throws -> EditingSession {
        let file = url(for: asset)
        guard FileManager.default.fileExists(atPath: file.path) else { throw LibraryError.noOriginal }
        if !Self.isLocal(file) {
            progress(0)
            // A coordinated read makes iCloud Drive or the file provider download it.
            try await coordinate(.readingIntent(with: file, options: [])) { _ in }
        }
        progress(1)
        Log.library.notice("Opening \(file.lastPathComponent, privacy: .public) from a folder: \(FileDiagnostics.location(file), privacy: .public), \(FileDiagnostics.storage(file), privacy: .public)")
        return EditingSession(asset: asset, filename: file.lastPathComponent, original: source(for: file), stored: await storedEdit(for: asset))
    }

    public func storedEdit(for asset: PhotoAsset) async -> StoredEdit {
        guard let data = await sidecarData(for: asset) else { return .none }
        return StoredEdit.decodeRecipeData(data)
    }

    /// The JPEG or HEIC shot alongside a RAW, for adding the pair to Photos.
    public func companionURL(for asset: PhotoAsset) -> URL? {
        let path = relativePath(of: asset)
        return scan().photos.first(where: { $0.relativePath == path })?.companion.map { directory.appending(path: $0) }
    }

    /// The sidecar named after the JPEG of a RAW+JPEG pair, which other copies of the
    /// app may have written before the RAW was there.
    private func companionSidecar(for asset: PhotoAsset) -> URL? {
        companionURL(for: asset).map(Self.sidecarURL(for:))
    }

    /// The sidecar's bytes, with any iCloud conflicts resolved.
    private func sidecarData(for asset: PhotoAsset) async -> Data? {
        let file = url(for: asset)
        for sidecar in [Self.sidecarURL(for: file), companionSidecar(for: asset)].compactMap({ $0 })
        where FileManager.default.fileExists(atPath: sidecar.path) {
            guard var data = try? await coordinate(.readingIntent(with: sidecar, options: []), { try Data(contentsOf: $0) }) else { continue }
            if let merged = try? await resolveConflicts(at: sidecar, current: data) { data = merged }
            return data
        }
        return nil
    }

    /// Conflicting versions iCloud Drive kept of a sidecar, merged parameter by
    /// parameter (newest stamp wins) and written back, so nobody is asked to choose.
    private func resolveConflicts(at sidecar: URL, current: Data) async throws -> Data? {
        let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: sidecar) ?? []
        guard !conflicts.isEmpty else { return nil }
        let others = conflicts.compactMap { try? Data(contentsOf: $0.url) }
        guard let merged = Self.merge([current] + others) else { return nil }
        let data = try AdjustmentFormat.encode(merged)
        try await coordinate(.writingIntent(with: sidecar, options: .forReplacing)) { try data.write(to: $0, options: .atomic) }
        for conflict in conflicts { conflict.isResolved = true }
        try? NSFileVersion.removeOtherVersionsOfItem(at: sidecar)
        return data
    }

    /// Several versions of one sidecar as one edit. Unreadable versions are skipped,
    /// but nil when any was written by a newer version of the app: merging here would
    /// drop what this version can't read and write the rest over it, so the conflict
    /// is left for a version that reads them all.
    static func merge(_ versions: [Data]) -> Recipe? {
        var recipes: [Recipe] = []
        for data in versions {
            do {
                recipes.append(try AdjustmentFormat.decode(data))
            } catch RecipeCodecError.newerSchema {
                return nil
            } catch {
                continue
            }
        }
        guard let first = recipes.first else { return nil }
        return recipes.dropFirst().reduce(first) { $0.merging($1) }
    }

    public func savedImageOptions(for recipe: Recipe, format: ExportFormat) -> ExportOptions {
        ExportOptions(format: format, longEdge: Self.previewLongEdge, quality: 0.8)
    }

    public func save(_ session: EditingSession, recipe: Recipe, rendered: Data, format: ExportFormat) async throws {
        try await write(recipe, rendered: rendered, for: session.asset)
        notify()
    }

    public func saveBatch(_ edits: [PendingEdit]) async throws {
        for edit in edits { try await write(edit.recipe, rendered: edit.rendered, for: edit.session.asset) }
        notify()
    }

    /// Writes the sidecar next to the photo, replacing one named after a RAW+JPEG
    /// pair's JPEG.
    private func write(_ recipe: Recipe, rendered: Data, for asset: PhotoAsset) async throws {
        let data = try AdjustmentFormat.encode(recipe)
        let sidecar = Self.sidecarURL(for: url(for: asset))
        do {
            try await coordinate(.writingIntent(with: sidecar, options: .forReplacing)) { try data.write(to: $0, options: .atomic) }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Self.saveError(error, folder: displayName)
        }
        if let companion = companionSidecar(for: asset), companion != sidecar {
            try? await coordinate(.writingIntent(with: companion, options: .forDeleting)) { try FileManager.default.removeItem(at: $0) }
        }
        scanState.withLock {
            $0.scan?.edited.insert(relativePath(of: asset))
            $0.scan?.editDates[relativePath(of: asset)] = Date()
        }
        try? writePreview(Self.downsampled(rendered), for: asset, sidecar: data)
        crashGuard.clearPreviewCrash(for: asset.id)
    }

    /// What to tell someone whose edit couldn't be written next to the photo. Only a
    /// folder that can't be written is the folder's fault; a full disk, say, isn't.
    static func saveError(_ error: any Error, folder: String) -> LibraryError {
        if isPermissionError(error) {
            return .saveFailed("\(folder) can't be changed, so the edit can't be saved next to the photo. Copy the photos to a folder you can edit, such as On My iPhone or iCloud Drive.")
        }
        return .saveFailed("The edit couldn't be saved next to the photo in \(folder): \(error.localizedDescription)")
    }

    private static func isPermissionError(_ error: any Error) -> Bool {
        let error = error as NSError
        switch error.domain {
        case NSCocoaErrorDomain where [NSFileWriteNoPermissionError, NSFileWriteVolumeReadOnlyError, NSFileReadNoPermissionError].contains(error.code):
            return true
        case NSPOSIXErrorDomain where [EACCES, EPERM, EROFS].contains(Int32(error.code)):
            return true
        default:
            return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isPermissionError) ?? false
        }
    }

    /// The render as a preview no larger than `previewLongEdge`.
    static func downsampled(_ image: Data) -> Data {
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              max(width, height) > previewLongEdge,
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: previewLongEdge,
              ] as CFDictionary)
        else { return image }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.heic.identifier as CFString, 1, nil) else { return image }
        CGImageDestinationAddImage(destination, thumbnail, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : image
    }

    public func revert(_ asset: PhotoAsset) async throws {
        for sidecar in [Self.sidecarURL(for: url(for: asset)), companionSidecar(for: asset)].compactMap({ $0 })
        where FileManager.default.fileExists(atPath: sidecar.path) {
            try await coordinate(.writingIntent(with: sidecar, options: .forDeleting)) { try FileManager.default.removeItem(at: $0) }
        }
        let prefix = Self.digest(relativePath(of: asset)) + "-"
        for old in (try? FileManager.default.contentsOfDirectory(atPath: previews.path)) ?? [] where old.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: previews.appending(path: old))
        }
        scanState.withLock {
            $0.scan?.edited.remove(relativePath(of: asset))
            $0.scan?.editDates[relativePath(of: asset)] = nil
        }
        crashGuard.clearPreviewCrash(for: asset.id)
        notify()
    }

    /// Copies files into the folder, never replacing one: a name that's taken gets a
    /// number, as Finder does. A RAW+JPEG pair keeps matching names.
    public func addPhoto(fileAt url: URL, rawAlternate: URL?) async throws {
        let files = [url, rawAlternate].compactMap { $0 }
        for (file, destination) in zip(files, Self.unusedNames(for: files.map(\.lastPathComponent), in: directory)) {
            try await coordinate(.writingIntent(with: destination, options: [])) { try FileManager.default.copyItem(at: file, to: $0) }
        }
        invalidateScan()
        notify()
    }

    static func unusedName(for name: String, in directory: URL) -> URL {
        unusedNames(for: [name], in: directory)[0]
    }

    /// Names for files copied in together, none of them taken. Files that go together
    /// (a RAW+JPEG pair) get the same number, and a pair never takes a name another
    /// photo in the folder goes by, or the scan would pair it with that photo instead.
    static func unusedNames(for names: [String], in directory: URL) -> [URL] {
        let photoNames: Set<String> = names.count < 2 ? [] : Set(
            ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
                .filter { UTType(filenameExtension: ($0 as NSString).pathExtension)?.conforms(to: .image) == true }
                .map { ($0 as NSString).deletingPathExtension.lowercased() }
        )
        for number in 1... {
            let candidates = names.map { name -> URL in
                guard number > 1 else { return directory.appending(path: name) }
                let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
                return directory.appending(path: ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            }
            let free = candidates.allSatisfy { candidate in
                !FileManager.default.fileExists(atPath: candidate.path)
                    && !photoNames.contains(candidate.deletingPathExtension().lastPathComponent.lowercased())
            }
            if free { return candidates }
        }
        fatalError("unreachable")
    }

    // MARK: Coordination and changes

    /// Runs `body` under a file coordinator, which waits for other apps and devices
    /// writing the file, and downloads a cloud placeholder before a read.
    private func coordinate<T: Sendable>(_ intent: NSFileAccessIntent, _ body: @escaping @Sendable (URL) throws -> T) async throws -> T {
        // NSFileCoordinator and its intents are thread-safe, but not marked Sendable.
        let coordinator = UncheckedBox(NSFileCoordinator(filePresenter: presenter))
        let intent = UncheckedBox(intent), queue = UncheckedBox(queue)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                coordinator.value.coordinate(with: [intent.value], queue: queue.value) { error in
                    if let error { return continuation.resume(throwing: error) }
                    continuation.resume(with: Result { try body(intent.value.url) })
                }
            }
        } onCancel: {
            coordinator.value.cancel()
        }
    }

    private let observers = Mutex<[UUID: AsyncStream<Void>.Continuation]>([:])

    public func changes() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let id = UUID()
            observers.withLock { $0[id] = continuation }
            continuation.onTermination = { @Sendable [weak self] _ in
                self?.observers.withLock { _ = $0.removeValue(forKey: id) }
            }
        }
    }

    private func notify() {
        observers.withLock { $0.values.forEach { $0.yield() } }
    }
}

/// Hears about files added, removed or changed in the folder by other apps and
/// devices (iCloud Drive, Files, Finder). Our own coordinated writes don't call it.
private final class FolderPresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue
    var onChange: @Sendable () -> Void = {}

    init(url: URL) {
        presentedItemURL = url
        presentedItemOperationQueue = OperationQueue()
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
    }

    func presentedItemDidChange() { onChange() }
    func presentedSubitemDidChange(at url: URL) { onChange() }
    func presentedSubitemDidAppear(at url: URL) { onChange() }
    func accommodatePresentedSubitemDeletion(at url: URL) async throws { onChange() }
}
