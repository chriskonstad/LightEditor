import CoreGraphics
import EditorCore
import Foundation
import Observation
#if os(iOS)
import UIKit
#endif

/// App-wide state: the library, jobs, clipboard and presets.
///
/// Views stay thin and talk to this model and to `EditorModel`; all real logic
/// lives in EditorCore.
@MainActor
@Observable
final class AppModel {
    /// The library on screen: this device's, or another device's while editing it remotely.
    private(set) var library: any PhotoLibrary
    /// This device's own library (Apple Photos, or a folder in tests).
    let localLibrary: any PhotoLibrary
    let remote = RemoteModel()
    let jobs = JobCenter()
    let clock: HybridLogicalClock
    /// Imported LUTs, and watermark logos (`lutStore.logos`): the files recipes refer to by hash.
    let lutStore = LUTStore(directory: LUTStore.defaultDirectory(), logos: WatermarkLogoStore(directory: WatermarkLogoStore.defaultDirectory()))
    private let presetStore = PresetStore(directory: PresetStore.defaultDirectory())

    var authorization: LibraryAuthorization
    private(set) var albums: [LibraryAlbum] = []
    var album: LibraryAlbum = .raw {
        didSet { if oldValue != album, !switchingQuietly { Task { await reloadAssets() } } }
    }
    /// Set while `selectAlbum` changes the album for a caller that reloads itself,
    /// so switching never costs a second load of the grid.
    private var switchingQuietly = false
    private(set) var assets: AssetList = .empty

    /// The photo open in the editor, if any.
    var editing: PhotoAsset?
    /// The live editor, so leaving the app can save it.
    @ObservationIgnored weak var activeEditor: EditorModel?
    /// A photo shared from Apple Photos ("Edit in LightEditor"), waiting for library access.
    @ObservationIgnored private var pendingHandoff: PhotoHandoff?

    var clipboard: RecipeClip? { didSet { persistClipboard() } }
    /// The last photo's edit, for "Match previous".
    var previousEdit: RecipeClip?
    /// Thumbnails rendered by a bulk edit before Photos has the full render.
    var pendingThumbnails: [String: CGImage] = [:]
    /// Thumbnails and previews already in memory, so a photo being opened shows at once.
    @ObservationIgnored let previews = PreviewCache()
    @ObservationIgnored private var prefetch: (task: Task<Void, Never>, index: Int)?

    private(set) var userPresets: [Preset] = []
    private(set) var luts: [LUTRef] = []
    /// Reloads presets and LUTs when another device changes them in iCloud Drive.
    @ObservationIgnored private var cloudWatcher: UbiquitousFolderWatcher?
    @ObservationIgnored private var identityObserver: Task<Void, Never>?
    var toast: String?
    /// Tracks an in-progress or completed batch "Export to Share" so its progress
    /// and rendered files survive the sheet dismissing or the phone going to standby.
    struct BatchShare: Equatable {
        let assetIDs: [String]
        let options: ExportOptions
        var urls: [URL] = []
        var progress: Double = 0
        var detail: String = "Starting…"
        var isWorking: Bool = true
        var errorMessage: String?
    }
    var batchShare: BatchShare?

    var presets: [Preset] { BuiltInPresets.all + FilmStocks.presets + FilmSimulations.presets + SonyLooks.presets + AdaptivePresets.all + userPresets }

    /// While editing another device's library, the remote library.
    var remoteLibrary: RemoteLibrary? { library as? RemoteLibrary }

    /// The folders in Files added as libraries (`FilesLibrary`), kept on this device.
    @ObservationIgnored let locationStore = LocationStore()
    private(set) var locations: [Location] = []
    /// While a folder is the library, the folder.
    var filesLibrary: FilesLibrary? { library as? FilesLibrary }
    /// Set by the Mac sidebar's Add Folder; the library view shows the folder picker.
    var addFolderRequested = false
    var currentLocationID: String? { filesLibrary?.locationID }
    /// Where "Save to Photos" goes: Apple Photos (or the test folder that stands in
    /// for it), also while a folder in Files is the library.
    var photosLibrary: any PhotoLibrary { localLibrary }

    init(library: any PhotoLibrary) {
        self.library = library
        self.localLibrary = library
        authorization = library.authorizationStatus()
        let defaults = UserDefaults.standard
        let node = defaults.string(forKey: "clockNode") ?? String(UUID().uuidString.prefix(8)).lowercased()
        defaults.set(node, forKey: "clockNode")
        clock = HybridLogicalClock(node: node)
        if let data = defaults.data(forKey: "clipboard") {
            clipboard = try? JSONDecoder().decode(RecipeClip.self, from: data)
        }
        userPresets = presetStore.load()
        luts = lutStore.all()
        Task { await syncPresetsWithICloud() }
        identityObserver = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .NSUbiquityIdentityDidChange) {
                await self?.syncPresetsWithICloud()
            }
        }
        Task.detached(priority: .utility) { Kernels.warmUp() }
        NotificationCenter.default.addObserver(forName: .memoryPressure, object: nil, queue: nil) { [previews] _ in
            previews.removeAll()
        }
        remote.attach(self)
        locations = locationStore.all
        FeedbackCenter.shared.context = { [weak self] in self?.feedbackContext() ?? [] }
        Log.app.notice("Launched \(AppInfo.version, privacy: .public)")
    }

    /// The app's part of a problem report's "App and device" list.
    private func feedbackContext() -> [FeedbackField] {
        var fields = [FeedbackField("Screen", editing == nil ? "Library" : "Editor")]
        if let editor = activeEditor {
            if !editor.badge.isEmpty { fields.append(FeedbackField("Photo", editor.badge)) }
            // A photo that didn't open has no badge: its name and why, so the report's
            // log lines about it are easy to find.
            if case .failed(let message) = editor.phase {
                if !editor.filename.isEmpty { fields.append(FeedbackField("Photo file", editor.filename)) }
                fields.append(FeedbackField("Couldn't open", message))
            }
        }
        let access = switch authorization {
        case .authorized: "Full"
        case .limited: "Limited"
        case .denied: "Denied"
        case .notDetermined: "Not asked yet"
        }
        fields.append(FeedbackField("Photos access", access))
        if remoteLibrary != nil {
            fields.append(FeedbackField("Library", "Another device's, remotely"))
        } else if remote.sharing {
            fields.append(FeedbackField("Remote editing", "Sharing this library"))
        }
        if jobs.activeCount > 0 { fields.append(FeedbackField("Running jobs", "\(jobs.activeCount)")) }
        let monitor = MemoryMonitor.shared
        fields.append(FeedbackField("Memory use", "\(MemorySnapshot.current().summary) now, \(MemoryMonitor.format(monitor.peak.footprint)) at most\(monitor.warnings > 0 ? ", \(monitor.warnings) memory warnings" : "")"))
        return fields
    }

    /// Picks Apple Photos, or a folder when launched with `-FixtureLibrary <path>`
    /// (used for UI automation and on the Mac during development).
    static func makeLibrary() -> any PhotoLibrary {
        #if DEBUG
        // UI tests (`-ResetState YES`): start without drafts or a clipboard left by a
        // previous launch. Runs here because this is called before `AppModel.init`.
        if UserDefaults.standard.bool(forKey: "ResetState") {
            if let drafts = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appending(path: "Drafts") {
                try? FileManager.default.removeItem(at: drafts)
            }
            CrashGuard.shared.reset()
            LastSession.reset()
            UserDefaults.standard.removeObject(forKey: "clipboard")
            UserDefaults.standard.removeObject(forKey: "currentLocation")
            UserDefaults.standard.removeObject(forKey: CanvasBackground.defaultsKey)
            UserDefaults.standard.removeObject(forKey: InterfaceTheme.defaultsKey)
            try? FileManager.default.removeItem(at: LocationStore.defaultFile)
            for part in LastUsedFinishing.Part.allCases { part.clear() }
        }
        // UI tests (`-ClearAIMaskCache YES`): AI masks computed by earlier runs would
        // hide whether this run computes them.
        if UserDefaults.standard.bool(forKey: "ClearAIMaskCache"), let masks = AIMaskStore.defaultDirectory {
            try? FileManager.default.removeItem(at: masks)
        }
        #endif
        if let path = UserDefaults.standard.string(forKey: "FixtureLibrary"), !path.isEmpty {
            var directory = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            #if DEBUG
            // Mac UI tests (`-FixtureLibraryCopy <name>`): the sandboxed test runner can't
            // write anywhere the app can read, so the app makes each test's fresh copy
            // of the sample folder itself, in its own temporary folder. The same name
            // on a later launch reuses the copy (edits and all) unless -ResetState.
            if let name = UserDefaults.standard.string(forKey: "FixtureLibraryCopy"), !name.isEmpty {
                let copy = FileManager.default.temporaryDirectory.appending(path: "FixtureLibraries/\(name)", directoryHint: .isDirectory)
                if UserDefaults.standard.bool(forKey: "ResetState") || !FileManager.default.fileExists(atPath: copy.path) {
                    try? FileManager.default.removeItem(at: copy)
                    try? FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? FileManager.default.copyItem(at: directory, to: copy)
                }
                directory = copy
            }
            #endif
            let library = FolderLibrary(directory: directory)
            #if DEBUG
            // UI tests (`-FailSaves <n>`): the next n saves fail.
            library.failNextSaves(UserDefaults.standard.integer(forKey: "FailSaves"))
            #endif
            return library
        }
        return PhotoKitLibrary()
    }

    // MARK: Presets in iCloud Drive

    /// Keeps presets, imported LUTs and watermark logos in the app's iCloud Drive container, so
    /// they're on every device signed in to the same Apple ID. Always on; without
    /// iCloud they stay on this device and move into iCloud Drive once it's there.
    func syncPresetsWithICloud() async {
        let presetStore = presetStore, lutStore = lutStore
        let found = await Task.detached(priority: .utility) { () -> Bool in
            guard let container = UbiquitousStorage.container() else { return false }
            presetStore.folder.move(to: container.appending(path: "Presets", directoryHint: .isDirectory))
            lutStore.folder.move(to: container.appending(path: "LUTs", directoryHint: .isDirectory))
            lutStore.logos?.folder.move(to: container.appending(path: "Watermarks", directoryHint: .isDirectory))
            return true
        }.value
        reloadPresets()
        if found, cloudWatcher == nil {
            cloudWatcher = UbiquitousFolderWatcher { [weak self] in self?.reloadPresets() }
        }
    }

    private func reloadPresets() {
        let presets = presetStore.load(), all = lutStore.all()
        let logos = Set(["pdf", "png"].flatMap { lutStore.logos?.folder.files(withExtension: $0) ?? [] })
        if presets != userPresets { userPresets = presets }
        if all != luts || logos != logoFiles {
            luts = all
            logoFiles = logos
            // A LUT or logo the open photo uses may just have arrived.
            activeEditor?.render()
        }
    }

    /// The watermark logo files seen last, to notice ones arriving from iCloud Drive.
    private var logoFiles: Set<String> = []

    // MARK: Library

    func start() async {
        #if DEBUG
        if let path = UserDefaults.standard.string(forKey: "FilesFolder"), !path.isEmpty {
            // UI automation: `-FilesFolder <path>` opens a folder as the library.
            addFolder(URL(fileURLWithPath: path, isDirectory: true))
            return
        }
        #endif
        // Reopen the folder that was the library when the app last closed.
        if let id = UserDefaults.standard.string(forKey: Self.currentLocationKey),
           let location = locations.first(where: { $0.id == id }), open(location) {
            return
        }
        if authorization == .notDetermined { return }
        await loadLibrary()
    }

    func requestAccess() async {
        authorization = await library.requestAuthorization()
        await loadLibrary()
    }

    @ObservationIgnored private var observing: Task<Void, Never>?

    private func loadLibrary() async {
        guard authorization == .authorized || authorization == .limited else { return }
        #if DEBUG
        if remoteLibrary == nil { await importAutomationFolderIfRequested() }
        #endif
        albums = await library.albums()
        // Start on RAW if there are any, else everything.
        if album == .raw, await library.assets(in: .raw).count == 0 { selectAlbum(.recents) }
        await reloadAssets()
        await openPendingHandoff()
        guard observing == nil else { return }
        let stream = library.changes()
        observing = Task { [weak self] in
            for await _ in stream {
                await self?.reloadAssets()
            }
        }
    }

    /// Switches to another device's library (remote editing) or back.
    func use(_ newLibrary: any PhotoLibrary) {
        activeEditor?.saveIfNeeded()
        editing = nil
        observing?.cancel()
        observing = nil
        library = newLibrary
        selectAlbum(.raw)
        albums = []
        assets = .empty
        pendingThumbnails = [:]
        previews.removeAll()
        authorization = newLibrary.authorizationStatus()
        Task { await loadLibrary() }
    }

    func useLocalLibrary() {
        UserDefaults.standard.removeObject(forKey: Self.currentLocationKey)
        use(localLibrary)
    }

    // MARK: Folders in Files

    private static let currentLocationKey = "currentLocation"

    /// Adds a folder picked in the system folder picker and opens it.
    func addFolder(_ url: URL) {
        do {
            let location = try locationStore.add(url)
            locations = locationStore.all
            open(location)
        } catch {
            showToast("Couldn't add \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// Makes a folder the library. False when it can't be found (a drive that isn't
    /// plugged in).
    @discardableResult
    func open(_ location: Location) -> Bool {
        if let remote = remoteLibrary {
            showToast("Disconnect from \(remote.displayName) first")
            return false
        }
        guard let resolved = locationStore.resolve(location) else {
            showToast("“\(location.name)” isn't available · Connect the drive, or remove the folder and add it again")
            return false
        }
        locations = locationStore.all
        UserDefaults.standard.set(location.id, forKey: Self.currentLocationKey)
        use(FilesLibrary(directory: resolved.url, locationID: location.id, displayName: location.name, luts: lutStore))
        return true
    }

    /// Forgets a folder. Nothing in it is deleted.
    func remove(_ location: Location) {
        if currentLocationID == location.id { useLocalLibrary() }
        try? locationStore.remove(location)
        locations = locationStore.all
    }

    // MARK: Opening photos from Apple Photos

    /// Handles `lighteditor://edit?…` from the share extension: finds the shared photo
    /// in this device's library and opens it in the editor.
    func open(_ url: URL) {
        if url.isFileURL {
            openFile(url)
            return
        }
        guard let handoff = PhotoHandoff(url: url) else { return }
        pendingHandoff = handoff
        Task { await openPendingHandoff() }
    }

    /// A photo file handed to the app (Mac: Photos' Image › Edit With, or Finder's Open
    /// With): like the share extension, it's matched to its library photo, which is
    /// edited the usual way. The file itself is never changed.
    func openFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let photo = SharedPhoto(imageAt: url), photo.searchRange != nil else {
            showToast("This photo has no capture date, so LightEditor can't find it in your library")
            return
        }
        pendingHandoff = PhotoHandoff(photo: photo)
        Task { await openPendingHandoff() }
    }

    private func openPendingHandoff() async {
        guard let handoff = pendingHandoff else { return }
        let localStatus = localLibrary.authorizationStatus()
        guard localStatus == .authorized || localStatus == .limited else { return }
        pendingHandoff = nil
        // Photos shared this device's photo, so switch back from another device or a folder.
        if remoteLibrary != nil || filesLibrary != nil { useLocalLibrary() }
        guard let lookup = localLibrary as? any SharedPhotoLookup else { return }
        let matches = await lookup.assets(matching: handoff.photo)
        guard let asset = matches.first else {
            showToast(localStatus == .limited
                ? "LightEditor can't see this photo · Allow it in Settings › Privacy › Photos"
                : "Couldn't find this photo in your library")
            return
        }
        editing = asset
        if matches.count > 1 { showToast("Your library has \(matches.count) identical copies · Opened one") }
    }

    /// Sends edits saved while the other device was away.
    func flushRemoteOutbox() {
        guard let remote = remoteLibrary else { return }
        let entries = remote.outbox.pending
        guard !entries.isEmpty else { return }
        let label = entries.count == 1 ? "Saving edit to \(remote.displayName)" : "Saving \(entries.count) edits to \(remote.displayName)"
        jobs.run(label, photos: entries.count) { [weak self] reporter in
            for (index, entry) in entries.enumerated() {
                try await remote.send(entry) { fraction, detail in
                    reporter.progress((Double(index) + (fraction ?? 0)) / Double(entries.count), detail: detail, remaining: entries.count - index)
                }
            }
            await self?.reloadAssets()
        }
    }

    /// Imports camera files (RAW, RAW+JPEG pairs, JPEG/HEIC) into the library.
    func importFiles(_ urls: [URL]) {
        if let remote = remoteLibrary {
            showToast("Import on \(remote.displayName) itself")
            return
        }
        let library = self.library
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        jobs.run("Importing \(urls.count) files", photos: urls.count, started: Self.keepRunningInBackground) { reporter in
            defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
            let count = try await PhotoImporter.importFiles(urls, into: library) { reporter.progress($0) }
            await MainActor.run { [weak self] in self?.showToast("Imported \(count) photos") }
        }
    }

    #if DEBUG
    /// UI automation hook: `-ImportFolder <path>` imports a folder's files on launch,
    /// because `simctl addmedia` can't add RAW files to a simulator's library.
    func importAutomationFolderIfRequested() async {
        guard let path = UserDefaults.standard.string(forKey: "ImportFolder"), !path.isEmpty else { return }
        let folder = URL(fileURLWithPath: path)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        guard !files.isEmpty else { return }
        importFiles(files)
    }
    #endif

    func reloadAssets() async {
        assets = await library.assets(in: album)
    }

    /// Changes the album without reloading the grid, for callers that load it
    /// themselves straight after. Setting `album` directly reloads, as the album
    /// menu and the Mac sidebar need.
    private func selectAlbum(_ newAlbum: LibraryAlbum) {
        guard album != newAlbum else { return }
        switchingQuietly = true
        album = newAlbum
        switchingQuietly = false
    }

    /// Moves the editor to the previous or next photo in the album.
    func step(_ offset: Int) {
        guard let editing, let index = assets.index(of: editing.id) else { return }
        let next = index + offset
        guard next >= 0, next < assets.count else { return }
        self.editing = assets[next]
    }

    /// Fetches previews of the photos either side of the open one, the next in the
    /// direction of travel first, so moving to one shows it at once. Called once the
    /// open photo has decoded, so it never competes with that.
    func prefetchPreviews(around asset: PhotoAsset) {
        // Over the peer link a preview costs the other device's time and bandwidth.
        guard remoteLibrary == nil, let index = assets.index(of: asset.id) else { return }
        let direction = index < (prefetch?.index ?? index) ? -1 : 1
        prefetch?.task.cancel()
        let previews = self.previews, library = self.library
        let targets = PreviewCache.neighbors(of: index, count: assets.count, direction: direction)
            .map { assets[$0] }
            .filter { !previews.hasPreview(for: $0) }
        let task = Task.detached(priority: .utility) {
            for target in targets {
                guard !Task.isCancelled else { return }
                if let image = await library.quickPreview(for: target, maxPixelSize: PreviewCache.previewPixels) {
                    previews.insertPreview(image, for: target)
                }
            }
        }
        prefetch = (task, index)
    }

    // MARK: Clipboard

    func copy(_ recipe: Recipe, from filename: String, defaults: PhotoDefaults) {
        clipboard = RecipeClip(recipe: recipe, sourceName: filename, sourceDefaults: defaults)
        showToast(recipe.isIdentity ? "Copied: no edits · Pasting resets to the original" : "Edits copied · Paste on any photo")
    }

    private func persistClipboard() {
        UserDefaults.standard.set(clipboard.flatMap { try? JSONEncoder().encode($0) }, forKey: "clipboard")
    }

    func showToast(_ message: String) {
        toast = message
        Task {
            try? await Task.sleep(for: .seconds(2))
            if toast == message { toast = nil }
        }
    }

    // MARK: Bulk edits

    func bulkApply(_ change: BulkChange, to assets: [PhotoAsset], label: String) {
        if let remote = remoteLibrary {
            // The other device renders and saves; this one just shows progress.
            let luts = lutFiles(for: change)
            jobs.run(label, detail: "On \(remote.displayName)", photos: assets.count, started: Self.keepRunningInBackground) { [weak self] reporter in
                _ = try await remote.bulk(change, assets: assets, luts: luts) { fraction, detail in
                    reporter.progress(fraction, detail: detail)
                }
                await self?.reloadAssets()
            }
            return
        }
        let library = self.library
        let luts = lutStore
        let clock = self.clock
        let total = assets.count
        let run = BulkThumbnails()
        jobs.run(label, detail: "Preparing · \(total) photos", photos: total, started: Self.keepRunningInBackground) { [weak self] reporter in
            // However it ends, the stand-ins go: after a failure or a cancel they'd show
            // a look that was never saved, until the next launch.
            do {
                try await BulkEditor.apply(change, to: assets, library: library, luts: luts, clock: clock) { progress in
                    reporter.progress(progress.fraction, detail: progress.summary, remaining: progress.remaining)
                } thumbnail: { id, image in
                    let box = SendableImage(image)
                    Task { @MainActor in
                        guard run.isActive else { return }
                        self?.pendingThumbnails[id] = box.image
                    }
                }
            } catch {
                await self?.finish(run, assets)
                throw error
            }
            await self?.finish(run, assets)
        }
    }

    /// A bulk edit's stand-in thumbnails, until it ends.
    @MainActor final class BulkThumbnails {
        var isActive = true
    }

    /// Reloads the grid (photos saved before a failure show their new look) and drops
    /// the bulk edit's stand-ins, including any still on their way.
    private func finish(_ run: BulkThumbnails, _ assets: [PhotoAsset]) async {
        await reloadAssets()
        run.isActive = false
        for asset in assets { pendingThumbnails[asset.id] = nil }
    }

    // MARK: Exporting edited copies

    enum ExportDestination {
        /// Edited copies into Photos.
        case photos
        /// Each original with its edit, as photos that stay editable (folders only).
        case editableInPhotos
        /// Edited copies into a folder the user picked.
        case folder(URL)
        /// Edited copies in a temporary folder, to share.
        case share
    }

    /// Renders edited copies of `assets` (never the originals or their edits) and
    /// sends them to `destination`, as one job. Returns the files for `.share`.
    @discardableResult
    func export(_ assets: [PhotoAsset], options: ExportOptions, to destination: ExportDestination) -> Task<[URL], any Error> {
        let library = self.library, photos = photosLibrary, luts = lutStore, remote = remoteLibrary
        let count = assets.count, noun = count == 1 ? "photo" : "\(count) photos"
        let label: String = switch destination {
        case .photos: "Exporting \(noun) to \(remote?.displayName ?? photos.displayName)"
        case .editableInPhotos: "Adding \(noun) to \(photos.displayName)"
        case .folder(let url): "Exporting \(noun) to \(url.lastPathComponent)"
        case .share: "Exporting \(noun) to share"
        }
        let isShare = if case .share = destination { true } else { false }
        let assetIDs = assets.map(\.id)
        if isShare {
            batchShare = BatchShare(assetIDs: assetIDs, options: options)
        }
        let background = BackgroundActivity.begin("Exporting")
        return jobs.run(label, detail: "Preparing · \(count) \(count == 1 ? "photo" : "photos")", photos: count, started: Self.keepRunningInBackground) { [weak self] reporter in
            defer { background.end() }
            let report: @Sendable (Double, Int) -> Void = { [weak self] fraction, done in
                reporter.progress(fraction, remaining: count - done)
                if isShare {
                    Task { @MainActor in
                        guard var share = self?.batchShare, share.assetIDs == assetIDs, share.options == options else { return }
                        share.progress = fraction
                        self?.batchShare = share
                    }
                }
            }
            let reportDetail: @Sendable (String) -> Void = { [weak self] text in
                reporter.detail(text)
                if isShare {
                    Task { @MainActor in
                        guard var share = self?.batchShare, share.assetIDs == assetIDs, share.options == options else { return }
                        share.detail = text
                        self?.batchShare = share
                    }
                }
            }
            do {
                switch destination {
                case .editableInPhotos:
                    guard let folder = library as? FilesLibrary, let target = photos as? any EditablePhotoImport else { return [] }
                    try await BulkExporter.addEditable(assets, from: folder, to: target, luts: luts, detail: reportDetail, progress: report)
                    return []
                case .photos where remote != nil:
                    // The phone renders and adds each one to its own library.
                    for (index, asset) in assets.enumerated() {
                        try Task.checkCancellation()
                        reportDetail(index == 0 ? "Exporting 1 of \(count)" : "Exporting \(index + 1) of \(count) · \(index) done")
                        let session = try await remote!.beginEditing(asset) { _ in }
                        let recipe = if case .ours(let stored) = session.stored { stored } else { Recipe() }
                        try await remote!.exportToLibrary(session, recipe: recipe, options: options, luts: recipe.lutFiles(from: luts)) { fraction, _ in
                            report((Double(index) + (fraction ?? 0)) / Double(count), index)
                        }
                    }
                    return []
                default:
                    let directory: URL
                    if case .folder(let url) = destination {
                        directory = url
                    } else {
                        directory = FileManager.default.temporaryDirectory.appending(path: "Exports/\(UUID().uuidString)", directoryHint: .isDirectory)
                    }
                    let scoped = directory.startAccessingSecurityScopedResource()
                    defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
                    if case .photos = destination {
                        // Save each photo to Photos as soon as it finishes rendering so
                        // temp disk usage stays small and completed photos are never lost.
                        _ = try await BulkExporter.export(
                            assets, from: library, options: options, luts: luts, into: directory,
                            detail: reportDetail,
                            onFile: { file, index in
                                reportDetail("Saving \(index + 1) of \(count) to \(photos.displayName)")
                                try await photos.addPhoto(fileAt: file)
                                try? FileManager.default.removeItem(at: file)
                            },
                            progress: report
                        )
                        try? FileManager.default.removeItem(at: directory)
                        return []
                    }
                    let files = try await BulkExporter.export(
                        assets, from: library, options: options, luts: luts, into: directory,
                        detail: reportDetail, progress: report
                    )
                    if isShare {
                        await MainActor.run { [weak self] in
                            guard var share = self?.batchShare, share.assetIDs == assetIDs, share.options == options else { return }
                            share.urls = files
                            share.progress = 1
                            share.detail = "Ready to share"
                            share.isWorking = false
                            self?.batchShare = share
                        }
                    }
                    return files
                }
            } catch {
                if isShare {
                    let message = error is CancellationError ? nil : error.localizedDescription
                    await MainActor.run { [weak self] in
                        guard var share = self?.batchShare, share.assetIDs == assetIDs, share.options == options else { return }
                        share.isWorking = false
                        share.errorMessage = message
                        self?.batchShare = share
                    }
                }
                throw error
            }
        }
    }

    /// Lets a job the user started keep going after they leave the app or lock the
    /// screen, with its progress in a Live Activity (iOS and iPadOS).
    private static func keepRunningInBackground(_ job: Job) {
        #if os(iOS)
        ContinuedProcessing.cover(job)
        #endif
    }

    /// The .cube files a bulk change needs, for renders on another device.
    private func lutFiles(for change: BulkChange) -> [LUTFile] {
        switch change {
        case .paste(let clip, _, _, _): clip.recipe.lutFiles(from: lutStore)
        case .preset(let preset, _): Recipe().applying(preset, amount: 1, defaults: .generic, stamp: clock.now()).lutFiles(from: lutStore)
        case .values, .cameraLook, .reset: []
        }
    }

    // MARK: Presets and LUTs

    func savePreset(named name: String, from recipe: Recipe, groups: Set<PasteGroup>) {
        let preset = Preset(name: name, from: recipe, groups: groups)
        try? presetStore.save(preset)
        userPresets = presetStore.load()
        showToast("Saved preset “\(name)”")
    }

    func delete(_ preset: Preset) {
        try? presetStore.delete(preset)
        userPresets = presetStore.load()
    }

    /// Imports a .cube (as a LUT and a one-tap preset) or a Lightroom .xmp preset.
    /// Returns a message for the user.
    @discardableResult
    func importPresetFile(_ url: URL) -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            switch url.pathExtension.lowercased() {
            case "cube":
                let lut = try lutStore.importCube(from: url)
                luts = lutStore.all()
                let preset = Preset(name: lut.title, groups: [.filmLUT], params: [.lut: .lut(lut.ref, amount: 1)])
                try presetStore.save(preset)
                userPresets = presetStore.load()
                return "Imported LUT “\(lut.title)” (\(lut.dimension)³)."
            case "xmp":
                let result = try XMPImporter.importPreset(from: Data(contentsOf: url), fallbackName: url.deletingPathExtension().lastPathComponent)
                try presetStore.save(result.preset)
                userPresets = presetStore.load()
                if result.unmapped.isEmpty { return "Imported “\(result.preset.name)”." }
                return "Imported “\(result.preset.name)”. Not supported, so skipped: \(result.unmapped.joined(separator: ", "))."
            default:
                return "Choose a .cube LUT or a Lightroom .xmp preset."
            }
        } catch {
            return "Import failed: \(error.localizedDescription)"
        }
    }

    func importLUT(_ url: URL) -> LUTRef? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let lut = try? lutStore.importCube(from: url) else { return nil }
        luts = lutStore.all()
        return lut.ref
    }
}

/// CGImage is immutable and thread-safe; this marks it so for Swift 6.
struct SendableImage: @unchecked Sendable {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}
