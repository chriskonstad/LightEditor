import CoreImage
import Foundation
import Testing
@testable import EditorCore

/// `PhotoAsset.thumbnailKey` is what the library grid and the filmstrip key their
/// thumbnails to. It has to change when a photo's edit changes, and stay the same
/// for every photo a library change didn't touch — otherwise one edit, or a library
/// notification that changed nothing, re-renders every thumbnail on screen.
@Suite struct ThumbnailKeyTests {
    private static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "thumbkey-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func jpeg(_ shade: Double = 0.5) throws -> Data {
        try #require(RenderContext.shared.jpegRepresentation(of: solid(shade, 0.3, 0.2, size: 48), colorSpace: RenderContext.sRGB))
    }

    private static func edit(_ exposure: Double) -> Recipe {
        var recipe = Recipe(decoder: .none)
        recipe.setScalar(.exposure, exposure, at: testClock.now())
        return recipe
    }

    private static func keys(_ library: any PhotoLibrary) async -> [String: String] {
        let assets = await library.assets(in: .recents)
        return Dictionary(uniqueKeysWithValues: (0..<assets.count).map { (assets[$0].id, assets[$0].thumbnailKey) })
    }

    @Test func folderLibraryKeepsTheKeyWhenNothingChanged() async throws {
        let (library, _) = try makeFolderLibrary(count: 4)
        #expect(await Self.keys(library) == (await Self.keys(library)), "listing again must not invalidate any thumbnail")
    }

    @Test func folderLibraryChangesOnlyTheEditedPhotosKey() async throws {
        let (library, _) = try makeFolderLibrary(count: 4)
        let before = await Self.keys(library)
        let assets = await library.assets(in: .recents)
        let edited = assets[1]

        let session = try await library.beginEditing(edited) { _ in }
        let recipe = Self.edit(0.5)
        let rendered = try await Exporter.render(
            source: session.original, recipe: recipe, luts: nil,
            options: library.savedImageOptions(for: recipe, format: .jpeg)
        )
        try await library.save(session, recipe: recipe, rendered: rendered, format: .jpeg)

        let after = await Self.keys(library)
        #expect(after[edited.id] != before[edited.id], "the edited photo's thumbnail has to be fetched again")
        for id in before.keys where id != edited.id {
            #expect(after[id] == before[id], "\(id) wasn't edited, so its thumbnail must not be fetched again")
        }
    }

    @Test func filesLibraryFollowsTheSidecar() async throws {
        let directory = try Self.folder()
        try Self.jpeg(0.4).write(to: directory.appending(path: "IMG_0001.JPG"))
        try Self.jpeg(0.6).write(to: directory.appending(path: "IMG_0002.JPG"))
        let library = FilesLibrary(directory: directory, storage: try Self.folder())

        let before = await Self.keys(library)
        let assets = await library.assets(in: .recents)
        let edited = try #require((0..<assets.count).map { assets[$0] }.first { $0.id == "IMG_0001.JPG" })
        let session = try await library.beginEditing(edited) { _ in }
        let recipe = Self.edit(0.75)
        let rendered = try await Exporter.render(
            source: session.original, recipe: recipe, luts: nil,
            options: library.savedImageOptions(for: recipe, format: .jpeg)
        )
        try await library.save(session, recipe: recipe, rendered: rendered, format: .jpeg)

        let after = await Self.keys(library)
        #expect(after[edited.id] != before[edited.id], "the edit changed what the thumbnail shows")
        #expect(after["IMG_0002.JPG"] == before["IMG_0002.JPG"], "the other photo is untouched")

        // A fresh library over the same folder (a relaunch, or another device) reads
        // the sidecar's own date, so it agrees about what has to be fetched again.
        let reopened = FilesLibrary(directory: directory, storage: try Self.folder())
        let reread = await Self.keys(reopened)
        #expect(reread[edited.id] != before[edited.id])
        #expect(reread["IMG_0002.JPG"] == before["IMG_0002.JPG"])

        try await library.revert(edited)
        let reverted = await Self.keys(library)
        #expect(reverted[edited.id] != after[edited.id], "reverting shows the original again")
        #expect(reverted["IMG_0002.JPG"] == before["IMG_0002.JPG"])
    }

    /// The key travels with the asset, so remote editing invalidates the same way.
    @Test func survivesCoding() throws {
        let asset = PhotoAsset(
            id: "A/L0/001", creationDate: Date(timeIntervalSinceReferenceDate: 100),
            modificationDate: Date(timeIntervalSinceReferenceDate: 200), hasAdjustments: true
        )
        let decoded = try JSONDecoder().decode(PhotoAsset.self, from: try JSONEncoder().encode(asset))
        #expect(decoded == asset)
        #expect(decoded.thumbnailKey == asset.thumbnailKey)
    }

    /// An older device's asset has no modification date; it must still decode.
    @Test func decodesAssetsWithoutAModificationDate() throws {
        let json = Data(#"{"id":"A/L0/001","pixelWidth":0,"pixelHeight":0,"hasAdjustments":false,"isFavorite":false}"#.utf8)
        let decoded = try JSONDecoder().decode(PhotoAsset.self, from: json)
        #expect(decoded.modificationDate == nil)
        #expect(decoded.thumbnailKey == "A/L0/001|0.0|0")
    }
}
