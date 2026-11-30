import Foundation
import Synchronization

/// A folder in Files the user added as a library.
public struct Location: Sendable, Hashable, Codable, Identifiable {
    public var id: String
    public var name: String
    /// A security-scoped bookmark, so the folder reopens after a relaunch.
    public var bookmark: Data

    public init(id: String = UUID().uuidString, name: String, bookmark: Data) {
        self.id = id
        self.name = name
        self.bookmark = bookmark
    }
}

/// The folders the user added, kept on this device.
///
/// Bookmarks only work on the device that made them, so this lives in Application
/// Support, never in iCloud Drive with the presets.
public final class LocationStore: Sendable {
    private let file: URL
    private let stored: Mutex<[Location]>

    public init(file: URL = LocationStore.defaultFile) {
        self.file = file
        let data = try? Data(contentsOf: file)
        stored = Mutex(data.flatMap { try? JSONDecoder().decode([Location].self, from: $0) } ?? [])
    }

    public static var defaultFile: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return support.appending(path: "Locations.json")
    }

    public var all: [Location] { stored.withLock { $0 } }

    /// Adds a folder the user picked, or returns the existing location for it.
    /// `url` must come from the system folder picker (or a drop), which grants access.
    @discardableResult
    public func add(_ url: URL) throws -> Location {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if let existing = all.first(where: { resolve($0)?.url.standardizedFileURL == url.standardizedFileURL }) { return existing }
        let location = Location(name: FileManager.default.displayName(atPath: url.path), bookmark: try Self.bookmark(for: url))
        try update { $0.append(location) }
        return location
    }

    public func remove(_ location: Location) throws {
        try update { $0.removeAll { $0.id == location.id } }
    }

    /// The folder's URL, refreshing a stale bookmark. Nil when the folder can't be
    /// found (a drive that isn't plugged in, or a folder deleted elsewhere).
    public func resolve(_ location: Location) -> (url: URL, location: Location)? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: location.bookmark, options: Self.resolveOptions, bookmarkDataIsStale: &stale) else { return nil }
        guard stale else { return (url, location) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var refreshed = location
        if let bookmark = try? Self.bookmark(for: url) {
            refreshed.bookmark = bookmark
            try? update { locations in
                if let index = locations.firstIndex(where: { $0.id == location.id }) { locations[index] = refreshed }
            }
        }
        return (url, refreshed)
    }

    private func update(_ change: (inout [Location]) -> Void) throws {
        let locations = stored.withLock { locations in
            change(&locations)
            return locations
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(locations).write(to: file, options: .atomic)
    }

    #if os(macOS)
    private static let createOptions: URL.BookmarkCreationOptions = [.withSecurityScope]
    private static let resolveOptions: URL.BookmarkResolutionOptions = [.withSecurityScope]
    #else
    // On iOS a bookmark of a picked folder carries its access implicitly.
    private static let createOptions: URL.BookmarkCreationOptions = []
    private static let resolveOptions: URL.BookmarkResolutionOptions = []
    #endif

    static func bookmark(for url: URL) throws -> Data {
        try url.bookmarkData(options: createOptions, includingResourceValuesForKeys: nil, relativeTo: nil)
    }
}
