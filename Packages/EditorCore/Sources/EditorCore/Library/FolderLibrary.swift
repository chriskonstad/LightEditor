import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// A folder of image files acting as the library.
///
/// Used by tests, UI automation and demos, so none of them touch a real Photos
/// library. Edits are stored next to the files in a `.raweditor` folder: the recipe
/// as JSON and the rendered result, mirroring what Photos keeps.
public final class FolderLibrary: PhotoLibrary, @unchecked Sendable {
    public let directory: URL
    public var displayName: String { directory.lastPathComponent }
    private let sidecars: URL
    private let continuations = NSLock()
    private var observers: [UUID: AsyncStream<Void>.Continuation] = [:]
    private let savesToFail = Mutex(0)

    /// Makes the next `count` saves fail, as a folder that can't be written does,
    /// for tests of what happens after a failed save.
    public func failNextSaves(_ count: Int) {
        savesToFail.withLock { $0 = count }
    }

    private func failIfAsked() throws {
        let fail = savesToFail.withLock { remaining -> Bool in
            guard remaining > 0 else { return false }
            remaining -= 1
            return true
        }
        if fail { throw LibraryError.saveFailed("The folder couldn't be written (a test asked for this).") }
    }

    public init(directory: URL) {
        self.directory = directory
        sidecars = directory.appending(path: ".raweditor", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: sidecars, withIntermediateDirectories: true)
    }

    public func authorizationStatus() -> LibraryAuthorization { .authorized }
    public func requestAuthorization() async -> LibraryAuthorization { .authorized }

    public func albums() async -> [LibraryAlbum] { [.raw, .recents, .recentlyEdited] }

    private func files() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]
        )) ?? []
        return urls.filter { url in
            guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
            return type.conforms(to: .image)
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    public func assets(in album: LibraryAlbum) async -> AssetList {
        let assets = files().compactMap { url -> PhotoAsset? in
            let isRAW = UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) ?? false
            let recipe = recipeURL(url.lastPathComponent)
            let edited = FileManager.default.fileExists(atPath: recipe.path)
            switch album {
            case .raw where !isRAW: return nil
            case .recentlyEdited where !edited: return nil
            case .favorites, .user: return nil
            default: break
            }
            // The edit's file, so the grid reloads this photo's thumbnail when it's edited.
            return PhotoAsset(
                id: url.lastPathComponent,
                modificationDate: Self.modified(edited ? recipe : url),
                hasAdjustments: edited
            )
        }
        return AssetList(assets)
    }

    private static func modified(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private func url(for asset: PhotoAsset) -> URL { directory.appending(path: asset.id) }
    func recipeURL(_ name: String) -> URL { sidecars.appending(path: "\(name).recipe.json") }
    func renderedURL(_ name: String) -> URL { sidecars.appending(path: "\(name).rendered") }

    public func thumbnail(for asset: PhotoAsset, pixelSize: CGSize) async -> CGImage? {
        let rendered = renderedURL(asset.id)
        let source = FileManager.default.fileExists(atPath: rendered.path) ? rendered : url(for: asset)
        return await EmbeddedPreview.loadInBackground(source, maxPixelSize: Int(max(pixelSize.width, pixelSize.height)))
    }

    public func quickPreview(for asset: PhotoAsset, maxPixelSize: Int) async -> CGImage? {
        await thumbnail(for: asset, pixelSize: CGSize(width: maxPixelSize, height: maxPixelSize))
    }

    public func beginEditing(_ asset: PhotoAsset, progress: @escaping @Sendable (Double) -> Void) async throws -> EditingSession {
        let file = url(for: asset)
        guard FileManager.default.fileExists(atPath: file.path) else { throw LibraryError.noOriginal }
        progress(1)
        return EditingSession(asset: asset, filename: asset.id, original: PhotoSource(url: file), stored: await storedEdit(for: asset))
    }

    public func storedEdit(for asset: PhotoAsset) async -> StoredEdit {
        guard let data = try? Data(contentsOf: recipeURL(asset.id)) else { return .none }
        return StoredEdit.decodeRecipeData(data)
    }

    public func save(_ session: EditingSession, recipe: Recipe, rendered: Data, format: ExportFormat) async throws {
        try failIfAsked()
        try RecipeCodec.encode(recipe).write(to: recipeURL(session.asset.id), options: .atomic)
        try rendered.write(to: renderedURL(session.asset.id), options: .atomic)
        notify()
    }

    public func saveBatch(_ edits: [PendingEdit]) async throws {
        try failIfAsked()
        for edit in edits {
            try RecipeCodec.encode(edit.recipe).write(to: recipeURL(edit.session.asset.id), options: .atomic)
            try edit.rendered.write(to: renderedURL(edit.session.asset.id), options: .atomic)
        }
        notify()
    }

    public func savedImageBytes(for asset: PhotoAsset) async -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: renderedURL(asset.id).path))?[.size] as? Int
    }

    public func revert(_ asset: PhotoAsset) async throws {
        try? FileManager.default.removeItem(at: recipeURL(asset.id))
        try? FileManager.default.removeItem(at: renderedURL(asset.id))
        notify()
    }

    public func addPhoto(fileAt url: URL, rawAlternate: URL?) async throws {
        for file in [url, rawAlternate].compactMap({ $0 }) {
            let destination = directory.appending(path: file.lastPathComponent)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.copyItem(at: file, to: destination)
        }
        notify()
    }

    public func changes() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let id = UUID()
            continuations.withLock { observers[id] = continuation }
            continuation.onTermination = { @Sendable [weak self] _ in
                self?.continuations.withLock { _ = self?.observers.removeValue(forKey: id) }
            }
        }
    }

    func notify() {
        continuations.withLock { observers.values.forEach { $0.yield() } }
    }
}

extension FolderLibrary: SharedPhotoLookup {
    /// Files whose EXIF capture time matches, read in this device's time zone the way
    /// Photos dates an import.
    public func candidates(for photo: SharedPhoto) async -> [HandoffCandidate] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return files().compactMap { url in
            guard let file = SharedPhoto(imageAt: url), let taken = file.taken else { return nil }
            var date = formatter.date(from: String(taken.prefix(19)))
            if let offset = file.offset.flatMap(SharedPhoto.seconds(fromOffset:)), let local = date {
                date = local.addingTimeInterval(TimeInterval(TimeZone.current.secondsFromGMT(for: local)) - offset)
            }
            guard photo.couldBeTaken(at: date) else { return nil }
            let edited = FileManager.default.fileExists(atPath: recipeURL(url.lastPathComponent).path)
            let asset = PhotoAsset(id: url.lastPathComponent, creationDate: date, pixelWidth: file.pixelWidth, pixelHeight: file.pixelHeight, hasAdjustments: edited)
            return HandoffCandidate(asset: asset, filenames: [url.lastPathComponent])
        }
    }
}

extension FolderLibrary: EditablePhotoImport {
    /// Copies the file in with the edit, as Photos would, so tests can check it.
    public func addEditablePhoto(original: URL, companion: URL?, recipe: Recipe, rendered: Data, format: ExportFormat) async throws {
        try await addPhoto(fileAt: original, rawAlternate: nil)
        if let companion { try await addPhoto(fileAt: companion, rawAlternate: nil) }
        try RecipeCodec.encode(recipe).write(to: recipeURL(original.lastPathComponent), options: .atomic)
        try rendered.write(to: renderedURL(original.lastPathComponent), options: .atomic)
        notify()
    }
}
