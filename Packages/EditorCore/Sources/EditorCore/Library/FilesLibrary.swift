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
/// exactly the bytes Photos stores as our adjustment data (`AdjustmentFormat`). When
/// the folder can't be written (some SD cards and shares), the sidecar is kept in the
/// app and moves next to the photo on a later save. The image saved with an edit is
/// only a preview for the grid, so it's small and lives in the app too.
///
/// A RAW and a JPEG or HEIC with the same name (a camera's RAW+JPEG) are one photo,
/// and the RAW is the one edited. Subfolders, one level deep, are albums.
public final class FilesLibrary: PhotoLibrary, @unchecked Sendable {
    public static let sidecarExtension = "lightedit"
    /// The long edge of the preview saved with each edit, for the grid and quick open.
    public static let previewLongEdge = 1024

    /// Where the edit of a photo is kept.
    public enum SidecarLocation: Sendable, Equatable {
        case none
        /// Next to the photo, so it moves along with it.
        case nextToPhoto
        /// In the app, because the folder couldn't be written.
        case onDevice
    }

    public let directory: URL
    /// Prefixes every asset ID, so drafts and caches never mix two folders. Empty for
    /// a folder that's the only library (tests).
    public let locationID: String
    public let displayName: String
    private let sidecars: URL
    private let previews: URL
    private let luts: (any LUTProvider)?
    private let accessing: Bool
    private let presenter: FolderPresenter
    private let queue: OperationQueue
    private let scanned = Mutex<Scan?>(nil)

    /// - Parameters:
    ///   - storage: the app's own folder for this location: sidecars that couldn't be
    ///     written next to their photo, and previews. Defaults to Application Support.
    ///   - luts: the LUTs and logos edits refer to, for previews of edits made elsewhere.
    public init(directory: URL, locationID: String = "", displayName: String? = nil, storage: URL? = nil, luts: (any LUTProvider)? = nil) {
        self.directory = directory.standardizedFileURL
        self.locationID = locationID
        self.displayName = displayName ?? directory.lastPathComponent
        self.luts = luts
        let storage = storage ?? Self.defaultStorage(for: locationID.isEmpty ? directory.path : locationID)
        sidecars = storage.appending(path: "Sidecars", directoryHint: .isDirectory)
        previews = storage.appending(path: "Previews", directoryHint: .isDirectory)
        for folder in [sidecars, previews] { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        accessing = directory.startAccessingSecurityScopedResource()
        queue = OperationQueue()
        queue.name = "FilesLibrary"
        queue.maxConcurrentOperationCount = 4
        presenter = FolderPresenter(url: self.directory)
        presenter.onChange = { [weak self] in
            self?.scanned.withLock { $0 = nil }
            self?.notify()
        }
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
        SHA256.hash(data: Data(text.utf8)).prefix(bytes).map { String(format: "%02x", $0) }.joined()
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
    }

    /// Lists the folder's photos, newest first, pairing RAW+JPEG shots. Names and
    /// dates only, so a folder of thousands lists quickly; the result is kept until
    /// the folder changes.
    func scan() -> Scan {
        if let scan = scanned.withLock({ $0 }) { return scan }
        let scan = Self.scan(directory)
        scanned.withLock { $0 = scan }
        return scan
    }

    static func scan(_ directory: URL) -> Scan {
        let keys: [URLResourceKey] = [.creationDateKey, .isDirectoryKey]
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
        var sidecars: Set<String> = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: Set(keys))
            let path = relative(url)
            if values?.isDirectory == true {
                if !path.contains("/") { folders.append(path) }
                continue
            }
            let ext = url.pathExtension.lowercased()
            if ext == sidecarExtension {
                sidecars.insert(String(path.dropLast(sidecarExtension.count + 1)))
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
        var edited = sidecars.intersection(photos.map(\.relativePath))
        for photo in photos where photo.companion.map(sidecars.contains) == true { edited.insert(photo.relativePath) }
        return Scan(photos: photos, folders: folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, edited: edited)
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
        let onDevice = Set((try? FileManager.default.contentsOfDirectory(atPath: sidecars.path)) ?? [])
        return AssetList(count: photos.count) { [self] index in
            let photo = photos[index]
            let edited = scan.edited.contains(photo.relativePath) || onDevice.contains(appSidecarName(photo.relativePath))
            return PhotoAsset(id: id(for: photo.relativePath), creationDate: photo.created, hasAdjustments: edited)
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

    private func appSidecarName(_ relativePath: String) -> String { "\(Self.digest(relativePath)).\(Self.sidecarExtension)" }
    private func appSidecarURL(_ asset: PhotoAsset) -> URL { sidecars.appending(path: appSidecarName(relativePath(of: asset))) }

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
    /// Nil when the photo has no edit, or isn't downloaded yet.
    private func preview(for asset: PhotoAsset) async -> URL? {
        guard let (data, _) = await sidecarData(for: asset) else { return nil }
        let preview = previewURL(asset, sidecar: data)
        if FileManager.default.fileExists(atPath: preview.path) { return preview }
        let file = url(for: asset)
        guard Self.isLocal(file), let recipe = try? AdjustmentFormat.decode(data) else { return nil }
        let options = ExportOptions(format: .heic, longEdge: Self.previewLongEdge, quality: 0.8)
        guard let rendered = try? await Exporter.render(source: source(for: file), recipe: recipe.look, luts: luts, options: options, priority: .background) else { return nil }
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
        return EditingSession(asset: asset, filename: file.lastPathComponent, original: source(for: file), stored: await storedEdit(for: asset))
    }

    public func storedEdit(for asset: PhotoAsset) async -> StoredEdit {
        guard let (data, _) = await sidecarData(for: asset) else { return .none }
        do {
            return .ours(try AdjustmentFormat.decode(data))
        } catch let error as RecipeCodecError {
            return .foreign(error.localizedDescription)
        } catch {
            return .foreign("The edit next to this photo can't be read.")
        }
    }

    /// Where the photo's edit is kept.
    public func sidecarLocation(for asset: PhotoAsset) -> SidecarLocation {
        let file = url(for: asset)
        if FileManager.default.fileExists(atPath: Self.sidecarURL(for: file).path) { return .nextToPhoto }
        if let companion = companionSidecar(for: asset), FileManager.default.fileExists(atPath: companion.path) { return .nextToPhoto }
        return FileManager.default.fileExists(atPath: appSidecarURL(asset).path) ? .onDevice : .none
    }

    /// The sidecar named after the JPEG of a RAW+JPEG pair, which other copies of the
    /// app may have written before the RAW was there.
    private func companionSidecar(for asset: PhotoAsset) -> URL? {
        let path = relativePath(of: asset)
        guard let companion = scan().photos.first(where: { $0.relativePath == path })?.companion else { return nil }
        return Self.sidecarURL(for: directory.appending(path: companion))
    }

    /// The sidecar's bytes, from next to the photo (resolving iCloud conflicts) or
    /// from the app.
    private func sidecarData(for asset: PhotoAsset) async -> (Data, SidecarLocation)? {
        let file = url(for: asset)
        for sidecar in [Self.sidecarURL(for: file), companionSidecar(for: asset)].compactMap({ $0 })
        where FileManager.default.fileExists(atPath: sidecar.path) {
            guard var data = try? await coordinate(.readingIntent(with: sidecar, options: []), { try Data(contentsOf: $0) }) else { continue }
            if let merged = try? await resolveConflicts(at: sidecar, current: data) { data = merged }
            return (data, .nextToPhoto)
        }
        if let data = try? Data(contentsOf: appSidecarURL(asset)) { return (data, .onDevice) }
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

    /// Several versions of one sidecar as one edit. Unreadable versions are skipped.
    static func merge(_ versions: [Data]) -> Recipe? {
        let recipes = versions.compactMap { try? AdjustmentFormat.decode($0) }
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

    /// Writes the sidecar next to the photo, or into the app when the folder can't be
    /// written; a sidecar kept in the app moves next to the photo once it can.
    private func write(_ recipe: Recipe, rendered: Data, for asset: PhotoAsset) async throws {
        let data = try AdjustmentFormat.encode(recipe)
        let sidecar = Self.sidecarURL(for: url(for: asset))
        let appCopy = appSidecarURL(asset)
        do {
            try await coordinate(.writingIntent(with: sidecar, options: .forReplacing)) { try data.write(to: $0, options: .atomic) }
            try? FileManager.default.removeItem(at: appCopy)
            if let companion = companionSidecar(for: asset), companion != sidecar {
                try? await coordinate(.writingIntent(with: companion, options: .forDeleting)) { try FileManager.default.removeItem(at: $0) }
            }
            scanned.withLock { $0?.edited.insert(relativePath(of: asset)) }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try data.write(to: appCopy, options: .atomic)
        }
        try? writePreview(Self.downsampled(rendered), for: asset, sidecar: data)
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
        try? FileManager.default.removeItem(at: appSidecarURL(asset))
        let prefix = Self.digest(relativePath(of: asset)) + "-"
        for old in (try? FileManager.default.contentsOfDirectory(atPath: previews.path)) ?? [] where old.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: previews.appending(path: old))
        }
        scanned.withLock { $0?.edited.remove(relativePath(of: asset)) }
        notify()
    }

    /// Copies files into the folder, never replacing one: a name that's taken gets a
    /// number, as Finder does.
    public func addPhoto(fileAt url: URL, rawAlternate: URL?) async throws {
        for file in [url, rawAlternate].compactMap({ $0 }) {
            let destination = Self.unusedName(for: file.lastPathComponent, in: directory)
            try await coordinate(.writingIntent(with: destination, options: [])) { try FileManager.default.copyItem(at: file, to: $0) }
        }
        scanned.withLock { $0 = nil }
        notify()
    }

    static func unusedName(for name: String, in directory: URL) -> URL {
        var candidate = directory.appending(path: name)
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appending(path: ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)")
            number += 1
        }
        return candidate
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
