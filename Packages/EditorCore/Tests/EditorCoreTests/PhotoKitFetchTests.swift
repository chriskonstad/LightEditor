import Foundation
import Photos
import Testing
import UniformTypeIdentifiers
@testable import EditorCore

/// What the app asks Photos for when it lists an album.
///
/// A photo that is in this library and also in a shared album is two separate
/// assets. `PHFetchOptions.includeAssetSourceTypes` left empty means "every
/// source", so such a photo came back twice and the grid listed it twice: on
/// 2026-11-30 a RAW album of 1049 shots listed 1152 photos, 103 of them twice,
/// while Photos' own RAW album showed 1,049. These tests hold the fetch to the
/// sources this library owns.
@Suite struct PhotoKitFetchTests {
    private static let albums: [LibraryAlbum] = [
        .raw, .recents, .favorites, .recentlyEdited, .user(id: "6D790/L0/001", title: "Japan Trip"),
    ]

    @Test(arguments: Self.albums)
    func leavesOutTheCopiesThatComeFromSharedAlbums(album: LibraryAlbum) {
        let sources = PhotoKitLibrary.fetchOptions(for: album).includeAssetSourceTypes
        #expect(
            sources != [],
            "“\(album.title)”: an empty set asks for every source, which lists a shared album's copy of a photo as a second photo"
        )
        #expect(
            !sources.contains(.typeCloudShared),
            "“\(album.title)”: a photo that is also in a shared album would be listed twice"
        )
    }

    @Test(arguments: Self.albums)
    func listsTheLibrarysOwnPhotosAndTheOnesSyncedFromAMac(album: LibraryAlbum) {
        let sources = PhotoKitLibrary.fetchOptions(for: album).includeAssetSourceTypes
        #expect(sources.contains(.typeUserLibrary), "“\(album.title)”: these are the photos to edit")
        #expect(sources.contains(.typeiTunesSynced), "“\(album.title)”: a synced photo is still one of this library's own")
    }

    @Test(arguments: Self.albums)
    func asksForPhotosOnly(album: LibraryAlbum) {
        let predicate = PhotoKitLibrary.fetchOptions(for: album).predicate
        #expect(predicate?.predicateFormat == "mediaType == \(PHAssetMediaType.image.rawValue)")
    }

    @Test func everyAlbumButRecentlyEditedIsNewestFirst() {
        for album in Self.albums where album != .recentlyEdited {
            let options = PhotoKitLibrary.fetchOptions(for: album)
            #expect(options.sortDescriptors?.count == 1)
            #expect(options.sortDescriptors?.first?.key == "creationDate", "“\(album.title)” lists by when the photo was taken")
            #expect(options.sortDescriptors?.first?.ascending == false)
            #expect(options.fetchLimit == 0, "“\(album.title)” lists the whole album")
        }
    }

    /// Recently Edited goes by the edit, not by the shot, over a bounded window.
    @Test func recentlyEditedGoesByTheEdit() {
        let options = PhotoKitLibrary.fetchOptions(for: .recentlyEdited)
        #expect(options.sortDescriptors?.first?.key == "modificationDate")
        #expect(options.sortDescriptors?.first?.ascending == false)
        #expect(options.fetchLimit == PhotoKitLibrary.recentlyEditedLimit)
        #expect(options.includeAssetSourceTypes == PhotoKitLibrary.ownSources, "the window is narrower, the sources are the same")
    }

    /// Every album asks the same way, so a new album can't quietly lose the rule.
    @Test func everyAlbumAsksTheSameWay() {
        let sets = Set(Self.albums.map { PhotoKitLibrary.fetchOptions(for: $0).includeAssetSourceTypes.rawValue })
        #expect(sets.count == 1, "one album listing other sources than the rest brings the duplicates back for that album")
    }
}

/// Issue #3's fallback route (`PHImageManager.requestImageDataAndOrientation`) hands
/// over the JPEG of a RAW+JPEG pair. A RAW original must never be edited from it.
@Suite struct PhotoKitFallbackTypeTests {
    @Test func aRAWOriginalOnlyFallsBackToARAW() {
        let arw = UTType("com.sony.arw-raw-image")
        #expect(PhotoKitLibrary.fallback(delivering: "com.sony.arw-raw-image", canStandInFor: arw))
        #expect(!PhotoKitLibrary.fallback(delivering: UTType.jpeg.identifier, canStandInFor: arw))
        #expect(!PhotoKitLibrary.fallback(delivering: UTType.heic.identifier, canStandInFor: arw))
        #expect(!PhotoKitLibrary.fallback(delivering: nil, canStandInFor: arw))
    }

    @Test func aNonRAWOriginalTakesAnyImage() {
        #expect(PhotoKitLibrary.fallback(delivering: UTType.tiff.identifier, canStandInFor: .tiff))
        #expect(PhotoKitLibrary.fallback(delivering: UTType.jpeg.identifier, canStandInFor: .heic))
        #expect(PhotoKitLibrary.fallback(delivering: UTType.tiff.identifier, canStandInFor: nil))
    }
}
