import CoreGraphics
import Foundation

/// Logs what the photo list really holds, so a problem report can settle where a
/// wrong list comes from: the library's answer, or the way the grid drew it.
///
/// Temporary, for the "every RAW is listed twice" report (2026-11-30). It marks
/// photo identifiers (shortened) and file names public, so the log in a problem
/// report actually shows them instead of `<private>`; take this file out, or make
/// those values private again, once the bug is found.
public enum LibraryDiagnostics {
    /// How many photos to list one by one.
    public static let sampleLimit = 40
    /// How many to scan for repeats: more than any RAW album, bounded for a
    /// 50 000-photo All Photos.
    public static let scanLimit = 2000

    /// The tail of a local identifier: enough to tell two photos apart, and to
    /// match a grid tile to the list it came from.
    public static func short(_ id: String) -> String {
        id.count <= 14 ? id : "…\(id.suffix(12))"
    }

    /// Walks a listed album and logs its shape: how many photos, how many distinct
    /// ones, which identifier (if any) is listed more than once and at which
    /// indices, and the first `sampleLimit` photos in order.
    ///
    /// Materializes assets, so call it off the main actor.
    public static func log(_ list: AssetList, album: LibraryAlbum, library: any PhotoLibrary) async {
        let scanned = min(list.count, scanLimit)
        var indices: [String: [Int]] = [:]
        for index in 0..<scanned { indices[list[index].id, default: []].append(index) }
        let repeats = indices.filter { $0.value.count > 1 }.sorted { $0.value[0] < $1.value[0] }

        Log.library.notice("LIST \(library.displayName, privacy: .public) album=\(album.title, privacy: .public) count=\(list.count, privacy: .public) scanned=\(scanned, privacy: .public) distinct=\(indices.count, privacy: .public) listedTwice=\(repeats.count, privacy: .public)")

        for (id, at) in repeats.prefix(20) {
            let name = await library.diagnosticName(for: list[at[0]]) ?? "?"
            let places = at.prefix(8).map(String.init).joined(separator: ",")
            Log.library.error("LIST twice id=\(short(id), privacy: .public) name=\(name, privacy: .public) at=\(places, privacy: .public)")
        }

        for index in 0..<min(list.count, sampleLimit) {
            let asset = list[index]
            let name = await library.diagnosticName(for: asset) ?? asset.id
            Log.library.notice("LIST [\(index, privacy: .public)] \(name, privacy: .public) id=\(short(asset.id), privacy: .public) created=\(stamp(asset.creationDate), privacy: .public) modified=\(stamp(asset.modificationDate), privacy: .public) px=\(asset.pixelWidth, privacy: .public)x\(asset.pixelHeight, privacy: .public) edited=\(asset.hasAdjustments, privacy: .public)")
        }
    }

    /// The album list behind the menu and the Mac sidebar: an album the library
    /// hands over twice would show up twice there too.
    public static func log(albums: [LibraryAlbum], library: any PhotoLibrary) {
        let distinct = Set(albums.map(\.id)).count
        let titles = albums.map(\.title).joined(separator: " | ")
        Log.library.notice("ALBUMS \(library.displayName, privacy: .public) count=\(albums.count, privacy: .public) distinct=\(distinct, privacy: .public) titles=\(titles, privacy: .public)")
    }

    /// A 4×4 grey sketch of a thumbnail, as hex. Two tiles drawing one photo give
    /// the same string; two frames of a burst give nearly the same one; unrelated
    /// photos look nothing alike. It tells "the grid drew this photo twice" apart
    /// from "these are two photos that look the same".
    public static func sketch(_ image: CGImage?) -> String {
        guard let image else { return "-" }
        var pixels = [UInt8](repeating: 0, count: 16)
        guard let space = CGColorSpace(name: CGColorSpace.linearGray),
              let context = CGContext(
                data: &pixels, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 4,
                space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue
              )
        else { return "?" }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 4, height: 4))
        return pixels.map { String(format: "%02x", $0) }.joined()
    }

    /// Seconds since 2001 with milliseconds: short, sortable, and comparable
    /// between a list entry and the thumbnail it produced.
    public static func stamp(_ date: Date?) -> String {
        guard let date else { return "-" }
        return String(format: "%.3f", date.timeIntervalSinceReferenceDate)
    }
}
