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
        #expect(library.sidecarLocation(for: assets[0]) == .nextToPhoto)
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

    @Test func keepsEditsInTheAppWhenTheFolderIsReadOnly() async throws {
        let directory = try Self.folder()
        try Self.jpeg().write(to: directory.appending(path: "card.jpg"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }
        let library = try Self.library(directory)
        let asset = await library.assets(in: .recents)[0]
        let session = try await library.beginEditing(asset) { _ in }
        try await library.save(session, recipe: Self.edit(0.7), rendered: try Self.jpeg(), format: .jpeg)
        #expect(Self.contents(directory) == ["card.jpg"])
        #expect(library.sidecarLocation(for: asset) == .onDevice)
        #expect(await library.assets(in: .recents)[0].hasAdjustments)
        guard case .ours(let stored) = await library.storedEdit(for: asset) else { Issue.record("expected the edit kept in the app"); return }
        #expect(stored.scalar(.exposure) == 0.7)

        // Once the folder can be written, the next save puts the edit next to the photo.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        try await library.save(session, recipe: Self.edit(0.8), rendered: try Self.jpeg(), format: .jpeg)
        #expect(library.sidecarLocation(for: asset) == .nextToPhoto)
        #expect(Self.contents(directory) == ["card.jpg", "card.jpg.lightedit"])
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
        #expect(elapsed < .seconds(1), "listing 5000 files took \(elapsed)")
    }
}
