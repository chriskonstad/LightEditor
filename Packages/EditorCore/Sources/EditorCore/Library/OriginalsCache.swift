import Foundation
import ImageIO
import os

/// Originals copied out of the photo library for editing. Photos keeps the real
/// copy, so this is a cache: files are reused while they can be read, fetched
/// again when they can't, and trimmed to a size limit.
///
/// Each original is fetched at most once at a time: a second request for one
/// that's still downloading (say, the photo reopened while its first download
/// runs on) waits for that download instead of starting another into the same
/// file. Downloads write to a file of their own and are moved into place when
/// complete, so a cached original is never half-written, and only once ImageIO can
/// read them, so a bad download is never handed to the decoder.
public actor OriginalsCache {
    public nonisolated let directory: URL
    private var running: [String: Task<URL, any Error>] = [:]
    static let log = Logger(subsystem: Signposts.subsystem, category: "originals")

    /// A download that finished without error but isn't a readable image, twice.
    public struct UnreadableDownload: Error, LocalizedError {
        public var name: String
        public var detail: String
        public var errorDescription: String? { "Photos handed over an unreadable copy of \(name) (\(detail)). Try opening it again." }
    }

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// The cached original called `name`. `fetch` writes it to the URL it's given
    /// (which doesn't exist yet), and runs only when the file is missing or can't
    /// be read as an image.
    public func file(named name: String, fetch: @escaping @Sendable (URL) async throws -> Void) async throws -> URL {
        if let task = running[name] { return try await task.value }
        let url = directory.appending(path: name)
        if Self.isReadableImage(url) { return url }
        if FileManager.default.fileExists(atPath: url.path) {
            Self.log.error("Cached \(name, privacy: .public) is unreadable (\(Self.describe(url), privacy: .public)); fetching it again")
        }
        let directory = directory
        let task = Task {
            try? FileManager.default.removeItem(at: url)
            // A download can finish without an error and still not be an image, so
            // each is checked, and one bad download gets a second try.
            var detail = ""
            for attempt in 1...2 {
                let partial = directory.appending(path: ".\(UUID().uuidString).partial")
                defer { try? FileManager.default.removeItem(at: partial) }
                try await fetch(partial)
                if Self.isReadableImage(partial) {
                    try FileManager.default.moveItem(at: partial, to: url)
                    return url
                }
                detail = Self.describe(partial)
                Self.log.error("Download \(attempt) of \(name, privacy: .public) is unreadable (\(detail, privacy: .public))")
            }
            throw UnreadableDownload(name: Self.originalName(name), detail: detail)
        }
        running[name] = task
        defer { running[name] = nil }
        return try await task.value
    }

    /// Deletes the cached original called `name`, so the next request fetches it
    /// again: for a copy that passes `isReadableImage` but still can't be decoded.
    public func discard(named name: String) {
        guard running[name] == nil else { return }
        try? FileManager.default.removeItem(at: directory.appending(path: name))
    }

    /// Deletes every cached original whose name starts with `prefix`.
    public func discard(prefix: String) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix(prefix) { discard(named: name) }
    }

    /// "CBEB…_L0_001-IMG_4506.TIF" → "IMG_4506.TIF", for messages.
    nonisolated static func originalName(_ name: String) -> String {
        name.range(of: "_L0_001-").map { String(name[$0.upperBound...]) } ?? name
    }

    /// What's wrong with a file that isn't a readable image, for logs and messages:
    /// "missing", "empty", or its size and what ImageIO made of it.
    public nonisolated static func describe(_ url: URL) -> String {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return "missing" }
        guard size > 0 else { return "empty" }
        let megabytes = size >= 1 << 20 ? "\(size >> 20) MB" : "\(size) bytes"
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return "\(megabytes), can't be opened" }
        let type = (CGImageSourceGetType(source) as String?) ?? "unknown type"
        return "\(megabytes), \(type), ImageIO status \(CGImageSourceGetStatus(source).rawValue)/\(CGImageSourceGetStatusAtIndex(source, 0).rawValue)"
    }

    /// Whether `url` is a complete image file: present, not empty, and with
    /// readable image properties. A truncated TIFF fails this (its directory of
    /// images is usually at the end), as does a file this app can't read at all.
    nonisolated static func isReadableImage(_ url: URL) -> Bool {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return false }
        return (properties[kCGImagePropertyPixelWidth] as? Int ?? 0) > 0
    }

    /// Deletes the least recently used originals until the rest fit in `limit`
    /// bytes, and any downloads a previous launch left unfinished.
    public nonisolated func trim(limit: Int) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentAccessDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        var entries: [(URL, Int, Date)] = []
        for url in files {
            if url.pathExtension == "partial" {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            entries.append((url, values.fileSize ?? 0, values.contentAccessDate ?? .distantPast))
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        entries.sort { $0.2 < $1.2 }
        for (url, size, _) in entries where total > limit {
            try? FileManager.default.removeItem(at: url)
            total -= size
        }
    }
}
