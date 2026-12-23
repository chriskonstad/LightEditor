import CoreImage
import Foundation
import ImageIO
import Testing
@testable import EditorCore

/// Folders in Files as libraries: sidecars next to the photos, nothing else written
/// into the folder, RAW+JPEG pairs, subfolders, and folders that can't be written.
@Suite struct FilesLibraryTests {
    private static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "files-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func jpeg(_ shade: Double = 0.5, size: CGFloat = 48) throws -> Data {
        try #require(RenderContext.shared.jpegRepresentation(of: solid(shade, 0.3, 0.2, size: size), colorSpace: RenderContext.sRGB))
    }

    private static func library(_ directory: URL, locationID: String = "") throws -> FilesLibrary {
        FilesLibrary(directory: directory, locationID: locationID, storage: try folder())
    }

    private static func edit(_ exposure: Double = 1) -> Recipe {
        var recipe = Recipe(decoder: .none)
        recipe.setScalar(.exposure, exposure, at: testClock.now())
        return recipe
    }

    private static func contents(_ directory: URL) -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    @Test func savesTheEditAsASidecarWithThePhotosBytes() async throws {
        let directory = try Self.folder()
        try Self.jpeg().write(to: directory.appending(path: "IMG_0001.JPG"))
        let library = try Self.library(directory)
        let assets = await library.assets(in: .recents)
        #expect(assets.count == 1)
        let session = try await library.beginEditing(assets[0]) { _ in }
        guard case .none = session.stored else { Issue.record("expected no edit"); return }

        let recipe = Self.edit()
        let rendered = try await Exporter.render(source: session.original, recipe: recipe, luts: nil, options: library.savedImageOptions(for: recipe, format: .jpeg))
        try await library.save(session, recipe: recipe, rendered: rendered, format: .jpeg)

        #expect(Self.contents(directory) == ["IMG_0001.JPG", "IMG_0001.JPG.lightedit"], "only the sidecar is written into the folder")
        let sidecar = try Data(contentsOf: directory.appending(path: "IMG_0001.JPG.lightedit"))
        #expect(sidecar == (try AdjustmentFormat.encode(recipe)), "the same bytes Photos stores")
        guard case .ours(let stored) = await library.storedEdit(for: assets[0]) else { Issue.record("expected our edit"); return }
        #expect(stored == recipe)
        #expect(await library.assets(in: .recentlyEdited).count == 1)

        // Another library on the same folder (another device, a relaunch) sees it.
        let again = try Self.library(directory)
        #expect(await again.assets(in: .recents)[0].hasAdjustments)
        guard case .ours(let reread) = await again.storedEdit(for: assets[0]) else { Issue.record("expected our edit"); return }
        #expect(reread == recipe)
    }

    @Test func savesOnlyASmallPreview() async throws {
        let directory = try Self.folder()
        try Self.jpeg(size: 2400).write(to: directory.appending(path: "big.jpg"))
        let library = try Self.library(directory)
        #expect(library.savedImageOptions(for: Self.edit(), format: .heic).longEdge == FilesLibrary.previewLongEdge)
        let asset = await library.assets(in: .recents)[0]
        let session = try await library.beginEditing(asset) { _ in }
        // Even when handed a full-size render, the stored preview is small.
        let full = try await Exporter.render(source: session.original, recipe: Self.edit(), luts: nil, options: ExportOptions(format: .jpeg))
        try await library.save(session, recipe: Self.edit(), rendered: full, format: .jpeg)
        let thumbnail = try #require(await library.thumbnail(for: asset, pixelSize: CGSize(width: 4000, height: 4000)))
        #expect(max(thumbnail.width, thumbnail.height) <= FilesLibrary.previewLongEdge)
    }

    @Test func rendersPreviewsOfEditsMadeElsewhere() async throws {
        let directory = try Self.folder()
        try Self.jpeg(0.2).write(to: directory.appending(path: "a.jpg"))
        // A sidecar written by another device: no preview of it here yet.
        try AdjustmentFormat.encode(Self.edit(2)).write(to: directory.appending(path: "a.jpg.lightedit"))
        let library = try Self.library(directory)
        let asset = await library.assets(in: .recents)[0]
        #expect(asset.hasAdjustments)
        let edited = try #require(await library.thumbnail(for: asset, pixelSize: CGSize(width: 48, height: 48)))
        let original = try #require(EmbeddedPreview.load(directory.appending(path: "a.jpg"), maxPixelSize: 48))
        #expect(pixel(CIImage(cgImage: edited)).x > pixel(CIImage(cgImage: original)).x + 0.1, "the thumbnail shows the +2 EV edit")
    }

    /// The crash marker for a preview render covers the render itself, not the wait
    /// behind other renders: with a screenful queued, one crash used to mark them all.
    @Test func previewCrashMarkerCoversOnlyTheRender() async throws {
        let directory = try Self.folder()
        try Self.jpeg(0.2).write(to: directory.appending(path: "a.jpg"))
        try AdjustmentFormat.encode(Self.edit(2)).write(to: directory.appending(path: "a.jpg.lightedit"))
        let guardian = RecordingCrashGuard()
        let gate = RenderGate()
        let library = FilesLibrary(directory: directory, storage: try Self.folder(), crashGuard: guardian, renderGate: gate)
        let asset = await library.assets(in: .recents)[0]

        // Another render holds the gate.
        let (started, didStart) = AsyncStream<Void>.makeStream()
        let (release, letGo) = AsyncStream<Void>.makeStream()
        let busy = Task { try await gate.run { didStart.yield(); for await _ in release { break } } }
        for await _ in started { break }

        let thumbnail = Task { await library.thumbnail(for: asset, pixelSize: CGSize(width: 48, height: 48)) }
        // The preview checked the crash guard, found nothing on disk, and is waiting.
        while !guardian.events.contains("check") { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!guardian.events.contains("begin"), "marked as rendering while it only waited")

        letGo.finish()
        try await busy.value
        #expect(await thumbnail.value != nil)
        #expect(guardian.events == ["check", "begin", "end"])
    }

    @Test func pairsRAWAndJPEGAsOnePhoto() async throws {
        let directory = try Self.folder()
        for name in ["DSCF0001.RAF", "DSCF0001.JPG", "DSCF0002.JPG", "DSC00003.ARW"] {
            try Self.jpeg().write(to: directory.appending(path: name))
        }
        let library = try Self.library(directory)
        let all = await library.assets(in: .recents)
        #expect(Set((0..<all.count).map { all[$0].id }) == ["DSCF0001.RAF", "DSCF0002.JPG", "DSC00003.ARW"], "the pair shows once, as its RAW")
        #expect(await library.assets(in: .raw).count == 2)
    }

    @Test func readsASidecarNamedAfterThePairsJPEGAndMovesIt() async throws {
        let directory = try Self.folder()
        for name in ["DSCF0001.RAF", "DSCF0001.JPG"] { try Self.jpeg().write(to: directory.appending(path: name)) }
        try AdjustmentFormat.encode(Self.edit(0.5)).write(to: directory.appending(path: "DSCF0001.JPG.lightedit"))
        let library = try Self.library(directory)
        let asset = await library.assets(in: .recents)[0]
        #expect(asset.hasAdjustments)
        guard case .ours(let stored) = await library.storedEdit(for: asset) else { Issue.record("expected our edit"); return }
        #expect(stored.scalar(.exposure) == 0.5)
        let session = try await library.beginEditing(asset) { _ in }
        try await library.save(session, recipe: Self.edit(1), rendered: try Self.jpeg(), format: .jpeg)
        #expect(Self.contents(directory) == ["DSCF0001.JPG", "DSCF0001.RAF", "DSCF0001.RAF.lightedit"], "one sidecar per photo, named after the RAW")
    }

    @Test func subfoldersAreAlbums() async throws {
        let directory = try Self.folder()
        for path in ["top.jpg", "Day 1/a.jpg", "Day 1/b.jpg", "Day 2/Deeper/c.jpg"] {
            let url = directory.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.jpeg().write(to: url)
        }
        let library = try Self.library(directory)
        let albums = await library.albums()
        #expect(albums.map(\.title) == ["All Photos", "RAW", "Recently Edited", "Day 1", "Day 2"])
        #expect(await library.assets(in: .recents).count == 4, "All Photos includes subfolders")
        #expect(await library.assets(in: albums[3]).count == 2)
        let day2 = await library.assets(in: albums[4])
        #expect(day2.count == 1)
        #expect(day2[0].id == "Day 2/Deeper/c.jpg")
    }

    @Test func idsNameTheLocation() async throws {
        let first = try Self.folder(), second = try Self.folder()
        for directory in [first, second] { try Self.jpeg().write(to: directory.appending(path: "IMG_0001.JPG")) }
        let a = try Self.library(first, locationID: "loc-a"), b = try Self.library(second, locationID: "loc-b")
        let assetA = await a.assets(in: .recents)[0], assetB = await b.assets(in: .recents)[0]
        #expect(assetA.id == "loc-a/IMG_0001.JPG")
        #expect(assetA.id != assetB.id, "the same file name in two folders never shares drafts or caches")
        #expect(a.url(for: assetA).standardizedFileURL == first.appending(path: "IMG_0001.JPG").standardizedFileURL)
    }

    @Test func aFolderThatCantBeWrittenRefusesTheSave() async throws {
        let directory = try Self.folder()
        try Self.jpeg().write(to: directory.appending(path: "card.jpg"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }
        let library = try Self.library(directory)
        let asset = await library.assets(in: .recents)[0]
        let session = try await library.beginEditing(asset) { _ in }
        let error = await #expect(throws: LibraryError.self) {
            try await library.save(session, recipe: Self.edit(0.7), rendered: try Self.jpeg(), format: .jpeg)
        }
        #expect(error?.localizedDescription.contains("can't be changed") == true, "\(String(describing: error))")
        #expect(Self.contents(directory) == ["card.jpg"])
        guard case .none = await library.storedEdit(for: asset) else { Issue.record("expected no edit"); return }
    }

    @Test func revertRemovesTheSidecar() async throws {
        let directory = try Self.folder()
        try Self.jpeg().write(to: directory.appending(path: "a.jpg"))
        let library = try Self.library(directory)
        let asset = await library.assets(in: .recents)[0]
        let session = try await library.beginEditing(asset) { _ in }
        try await library.save(session, recipe: Self.edit(), rendered: try Self.jpeg(), format: .jpeg)
        try await library.revert(asset)
        #expect(Self.contents(directory) == ["a.jpg"])
        guard case .none = await library.storedEdit(for: asset) else { Issue.record("expected no edit"); return }
        #expect(await library.assets(in: .recentlyEdited).count == 0)
    }

    /// Only a folder that can't be written is blamed on the folder. A full disk used
    /// to tell people to move their photos somewhere else.
    @Test func saveErrorsSayWhatWentWrong() {
        for permission in [CocoaError(.fileWriteNoPermission) as any Error, CocoaError(.fileWriteVolumeReadOnly),
                           POSIXError(.EROFS), NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                                                       userInfo: [NSUnderlyingErrorKey: POSIXError(.EACCES)])] {
            let message = FilesLibrary.saveError(permission, folder: "SD card").localizedDescription
            #expect(message.contains("SD card can't be changed"), "\(permission): \(message)")
        }
        let full = CocoaError(.fileWriteOutOfSpace)
        let message = FilesLibrary.saveError(full, folder: "SD card").localizedDescription
        #expect(!message.contains("can't be changed"), "\(message)")
        #expect(message.contains(full.localizedDescription), "\(message)")
    }

    /// iCloud Drive reports each file it finishes downloading. A burst of reports is
    /// one rescan and one notification, and readers during it don't each scan.
    @Test func aBurstOfFolderChangesIsOneRescan() async throws {
        let directory = try Self.folder()
        try Self.jpeg().write(to: directory.appending(path: "a.jpg"))
        let library = try Self.library(directory)
        #expect(await library.assets(in: .recents).count == 1)
        // The folder's own presenter may still report the write above; let it pass.
        try await Task.sleep(for: FilesLibrary.changeDelay * 3)
        _ = await library.assets(in: .recents)
        let notifications = Counter()
        let changes = library.changes()  // Subscribed before the burst, not when the task starts.
        let listening = Task { for await _ in changes { notifications.increment() } }
        defer { listening.cancel() }
        let scans = library.scanCount

        for _ in 0..<50 { library.folderChanged() }
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<20 { group.addTask { _ = await library.assets(in: .recents) } }
        }
        // On a machine busy with other tests the gathering can run late; wait for it,
        // then make sure no second notification follows.
        #expect(try await Self.eventually { notifications.value > 0 }, "no notification for the burst")
        try await Task.sleep(for: FilesLibrary.changeDelay * 3)
        #expect(notifications.value == 1, "one notification per burst, got \(notifications.value)")
        _ = await library.assets(in: .recents)
        #expect(library.scanCount - scans == 1, "rescanned \(library.scanCount - scans) times")

        // And what changed shows once the burst is gathered.
        try Self.jpeg().write(to: directory.appending(path: "b.jpg"))
        library.folderChanged()
        #expect(try await Self.eventually { await library.assets(in: .recents).count == 2 }, "the new photo never showed")
    }

    /// Whether `condition` holds within `timeout`, checking every 50 ms.
    private static func eventually(_ timeout: Duration = .seconds(15), _ condition: () async -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return await condition()
    }

    /// A RAW+JPEG pair copied in keeps matching names. Numbered one file at a time,
    /// the new RAW kept its name while the JPEG got a number, and the RAW paired with
    /// the folder's other photo of that name.
    @Test func importingAPairKeepsItsNamesTogether() async throws {
        let directory = try Self.folder(), source = try Self.folder()
        try Self.jpeg(0.1).write(to: directory.appending(path: "IMG_0001.JPG"))
        for name in ["IMG_0001.JPG", "IMG_0001.ARW"] { try Self.jpeg(0.9).write(to: source.appending(path: name)) }
        let library = try Self.library(directory)
        try await library.addPhoto(fileAt: source.appending(path: "IMG_0001.JPG"), rawAlternate: source.appending(path: "IMG_0001.ARW"))
        #expect(Self.contents(directory) == ["IMG_0001 2.ARW", "IMG_0001 2.JPG", "IMG_0001.JPG"])
        let pair = library.scan().photos.first { $0.relativePath == "IMG_0001 2.ARW" }
        #expect(pair?.companion == "IMG_0001 2.JPG")

        // A lone RAW of a name only another photo uses is still a single copy.
        let raw = try Self.folder()
        try Self.jpeg().write(to: raw.appending(path: "DSC1.ARW"))
        try await library.addPhoto(fileAt: raw.appending(path: "DSC1.ARW"), rawAlternate: nil)
        #expect(Self.contents(directory).contains("DSC1.ARW"))
    }

    @Test func importingNeverReplacesAFile() async throws {
        let directory = try Self.folder(), source = try Self.folder()
        try Self.jpeg(0.1).write(to: directory.appending(path: "a.jpg"))
        try Self.jpeg(0.9).write(to: source.appending(path: "a.jpg"))
        let library = try Self.library(directory)
        try await library.addPhoto(fileAt: source.appending(path: "a.jpg"))
        #expect(Self.contents(directory) == ["a 2.jpg", "a.jpg"])
        #expect(await library.assets(in: .recents).count == 2)
    }

    @Test func mergesConflictingVersionsParameterByParameter() throws {
        let clock = HybridLogicalClock(node: "a")
        var here = Recipe(decoder: .none), there = Recipe(decoder: .none)
        here.setScalar(.exposure, 1, at: clock.now())
        there.setScalar(.exposure, 2, at: clock.now())      // newer exposure
        there.setScalar(.contrast, 20, at: clock.now())
        here.setScalar(.vibrance, 30, at: clock.now())
        here.set(.contrast, nil, at: clock.now())          // a later reset beats the value
        let merged = try #require(FilesLibrary.merge([AdjustmentFormat.encode(here), AdjustmentFormat.encode(there), Data("junk".utf8)]))
        #expect(merged.scalar(.exposure) == 2)
        #expect(merged.scalar(.vibrance) == 30)
        #expect(merged.scalar(.contrast) == nil)
    }

    /// A version written by a newer app (another device, updated first) blocks the
    /// merge: merging only what this version reads and writing it back would replace
    /// the newer edit. The conflict stays for the newer app to resolve.
    @Test func leavesConflictsWithANewerVersionAlone() throws {
        var old = Recipe(decoder: .none)
        old.setScalar(.exposure, 1, at: testClock.now())
        var object = try #require(JSONSerialization.jsonObject(with: RecipeCodec.encode(old)) as? [String: Any])
        object["schemaVersion"] = Recipe.currentSchemaVersion + 1
        let newer = try (JSONSerialization.data(withJSONObject: object) as NSData).compressed(using: .zlib) as Data
        #expect(throws: RecipeCodecError.newerSchema(Recipe.currentSchemaVersion + 1)) { try AdjustmentFormat.decode(newer) }

        let encoded = try AdjustmentFormat.encode(old)
        #expect(FilesLibrary.merge([newer, encoded]) == nil, "the newer current version would be overwritten")
        #expect(FilesLibrary.merge([encoded, newer]) == nil, "the newer conflict version would be thrown away")
        #expect(FilesLibrary.merge([encoded, Data("junk".utf8)]) == old, "junk is still skipped")
    }

    @Test func reportsCorruptSidecarAsUnreadableWithoutDeletingIt() async throws {
        let directory = try Self.folder()
        let photo = directory.appending(path: "IMG_4506.JPG")
        try Self.jpeg().write(to: photo)
        let sidecar = FilesLibrary.sidecarURL(for: photo)
        let junk = Data("corrupt-sidecar".utf8)
        try junk.write(to: sidecar)

        let library = try Self.library(directory)
        let asset = await library.assets(in: .recents)[0]
        guard case .unreadable(let reason) = await library.storedEdit(for: asset) else {
            Issue.record("expected .unreadable sidecar")
            return
        }
        #expect(!reason.isEmpty)
        #expect(try Data(contentsOf: sidecar) == junk)
    }

    @Test func listsAFolderOfThousandsQuickly() async throws {
        let directory = try Self.folder()
        let data = try Self.jpeg(size: 8)
        for index in 0..<5000 {
            try data.write(to: directory.appending(path: String(format: "DSC%05d.%@", index, index % 2 == 0 ? "ARW" : "JPG")))
        }
        let library = try Self.library(directory)
        let start = ContinuousClock.now
        let assets = await library.assets(in: .recents)
        let elapsed = start.duration(to: .now)
        #expect(assets.count == 5000)
        // A sanitizer (scripts/test-sanitizers.sh) runs code several times slower, beside
        // the rest of `just check`; the looser limit still catches listing that grows
        // faster than the folder does.
        let limit: Duration = ProcessInfo.processInfo.environment["EDITORCORE_SANITIZER"] == nil ? .seconds(1) : .seconds(10)
        #expect(elapsed < limit, "listing 5000 files took \(elapsed)")
    }
}

@Suite struct LocationStoreTests {
    @Test func remembersFoldersAcrossLaunches() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "locations-\(UUID().uuidString).json")
        let folder = FileManager.default.temporaryDirectory.appending(path: "Trip \(UUID().uuidString.prefix(4))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = LocationStore(file: file)
        let location = try store.add(folder)
        #expect(location.name == folder.lastPathComponent)
        #expect(try store.add(folder).id == location.id, "adding the same folder again keeps one location")

        let relaunched = LocationStore(file: file)
        #expect(relaunched.all == [location])
        let resolved = try #require(relaunched.resolve(location))
        #expect(resolved.url.standardizedFileURL.resolvingSymlinksInPath() == folder.standardizedFileURL.resolvingSymlinksInPath())

        try relaunched.remove(location)
        #expect(LocationStore(file: file).all.isEmpty)
        #expect(FileManager.default.fileExists(atPath: folder.path), "removing a location never deletes the folder")
    }
}

@Suite struct BulkExporterTests {
    @Test func exportsEditedCopiesOnly() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "export-src-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory.appending(path: "Day 2"), withIntermediateDirectories: true)
        let jpeg = try #require(RenderContext.shared.jpegRepresentation(of: solid(0.2, 0.3, 0.2, size: 64), colorSpace: RenderContext.sRGB))
        try jpeg.write(to: directory.appending(path: "a.jpg"))
        try jpeg.write(to: directory.appending(path: "Day 2/a.jpg"))
        var edit = Recipe(decoder: .none)
        edit.setScalar(.exposure, 2, at: testClock.now())
        edit.setScalar(.borderWidth, 10, at: testClock.now())
        try AdjustmentFormat.encode(edit).write(to: directory.appending(path: "a.jpg.lightedit"))
        let library = FilesLibrary(directory: directory, storage: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let assets = await library.assets(in: .recents)
        let sorted = (0..<assets.count).map { assets[$0] }.sorted { $0.id < $1.id }

        let output = FileManager.default.temporaryDirectory.appending(path: "export-out-\(UUID().uuidString)", directoryHint: .isDirectory)
        let files = try await BulkExporter.export(sorted, from: library, options: ExportOptions(format: .jpeg), luts: nil, into: output) { _, _ in }
        #expect(files.map(\.lastPathComponent) == ["a.jpg", "a 2.jpg"], "two photos named alike both export")
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path).sorted() == ["a 2.jpg", "a.jpg"], "only the rendered copies, never a sidecar")
        let edited = try #require(EmbeddedPreview.load(files[1], maxPixelSize: 256)), plain = try #require(EmbeddedPreview.load(files[0], maxPixelSize: 256))
        #expect(edited.width > plain.width, "the edited copy has its border")
        #expect(pixel(CIImage(cgImage: edited), x: CGFloat(edited.width / 2), y: CGFloat(edited.height / 2)).x > pixel(CIImage(cgImage: plain)).x + 0.1, "and its +2 EV")
    }

    @Test func addsEditablePhotosWithTheirEdits() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "editable-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let jpeg = try #require(RenderContext.shared.jpegRepresentation(of: solid(0.2, 0.3, 0.2, size: 64), colorSpace: RenderContext.sRGB))
        for name in ["edited.jpg", "plain.jpg"] { try jpeg.write(to: directory.appending(path: name)) }
        var edit = Recipe(decoder: .none)
        edit.setScalar(.exposure, 1, at: testClock.now())
        edit.setScalar(.borderWidth, 10, at: testClock.now())
        try AdjustmentFormat.encode(edit).write(to: directory.appending(path: "edited.jpg.lightedit"))
        let folder = FilesLibrary(directory: directory, storage: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let (photos, _) = try makeFolderLibrary(count: 0)
        let assets = await folder.assets(in: .recents)
        try await BulkExporter.addEditable((0..<assets.count).map { assets[$0] }, from: folder, to: photos, luts: nil) { _, _ in }

        let added = await photos.assets(in: .recents)
        #expect(added.count == 2)
        let editedAsset = try #require((0..<added.count).map { added[$0] }.first { $0.id == "edited.jpg" })
        guard case .ours(let stored) = await photos.storedEdit(for: editedAsset) else { Issue.record("expected the edit in Photos"); return }
        #expect(stored == edit, "the whole edit goes along, output settings too")
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == ["edited.jpg", "edited.jpg.lightedit", "plain.jpg"], "the folder is unchanged")
    }
}

/// A crash guard that records the preview calls, in order.
final class RecordingCrashGuard: CrashGuarding, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    var events: [String] { lock.withLock { recorded } }
    private func record(_ event: String) { lock.withLock { recorded.append(event) } }

    func needsSafeOpen(for assetID: String) -> Bool { false }
    func beginEditing(assetID: String) {}
    func endEditing(assetID: String) {}
    func beginSaving(assetID: String) {}
    func endSaving(assetID: String) {}
    func resolveSafeOpen(for assetID: String) {}
    func shouldSkipPreview(for assetID: String, digest: String) -> Bool { record("check"); return false }
    func beginPreviewRender(assetID: String, digest: String) { record("begin") }
    func endPreviewRender(assetID: String, digest: String) { record("end") }
    func clearPreviewCrash(for assetID: String) {}
    func appDidEnterBackground() {}
    func appWillEnterForeground() {}
    func appWillTerminate() {}
    func reset() {}
}
