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
/// read them, so a bad download is never handed to the decoder. That file carries
/// the original's own name, because ImageIO identifies a file by its extension
/// before its bytes: see `downloadURL(in:for:)`.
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

    /// A secondary way to obtain an original when the primary download fails or isn't readable.
    public struct FallbackSource: Sendable {
        /// Cache filename for the fallback copy, carrying the extension of its actual bytes.
        public var name: String
        public var write: @Sendable (URL) async throws -> Void

        public init(name: String, write: @escaping @Sendable (URL) async throws -> Void) {
            self.name = name
            self.write = write
        }
    }

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// The cached original called `name`. `fetch` writes it to the URL it's given
    /// (which doesn't exist yet), and runs only when the file is missing or can't
    /// be read as an image. If `fetch` fails or returns unreadable bytes twice,
    /// `fallbacks` are tried in order before throwing.
    public func file(
        named name: String,
        fetch: @escaping @Sendable (URL) async throws -> Void,
        fallbacks: [@Sendable () async throws -> FallbackSource?] = []
    ) async throws -> URL {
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
            var primaryError: (any Error)?
            for attempt in 1...2 {
                let partial = Self.downloadURL(in: directory, for: name)
                defer { try? FileManager.default.removeItem(at: partial) }
                do {
                    try await fetch(partial)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    primaryError = error
                    Self.log.error("Download \(attempt) of \(name, privacy: .public) threw: \(error.localizedDescription, privacy: .public)")
                    break
                }
                if Self.isReadableImage(partial) {
                    try FileManager.default.moveItem(at: partial, to: url)
                    return url
                }
                detail = Self.describe(partial)
                Self.log.error("Download \(attempt) of \(name, privacy: .public) is unreadable (\(detail, privacy: .public))")
            }
            if let recovered = try await Self.runFallbacks(fallbacks, in: directory, for: name) {
                return recovered
            }
            if let primaryError { throw primaryError }
            throw UnreadableDownload(name: Self.originalName(name), detail: detail)
        }
        running[name] = task
        defer { running[name] = nil }
        return try await task.value
    }

    /// Runs `fallbacks` in order until one produces a readable image file in the
    /// cache, removing any primary file called `name` first. Used when a primary
    /// copy passed `isReadableImage` but failed full decoding.
    public func storeFallback(
        for name: String,
        fallbacks: [@Sendable () async throws -> FallbackSource?]
    ) async throws -> URL? {
        if let task = running[name] {
            _ = try? await task.value
        }
        let directory = directory
        let primaryURL = directory.appending(path: name)
        let task = Task<URL, any Error> {
            try? FileManager.default.removeItem(at: primaryURL)
            if let recovered = try await Self.runFallbacks(fallbacks, in: directory, for: name) {
                return recovered
            }
            throw FallbackMiss()
        }
        running[name] = task
        defer { running[name] = nil }
        do {
            return try await task.value
        } catch is FallbackMiss {
            return nil
        }
    }

    private struct FallbackMiss: Error {}

    private nonisolated static func runFallbacks(
        _ fallbacks: [@Sendable () async throws -> FallbackSource?],
        in directory: URL,
        for name: String
    ) async throws -> URL? {
        for (index, makeFallback) in fallbacks.enumerated() {
            try Task.checkCancellation()
            let source: FallbackSource?
            do {
                source = try await makeFallback()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                Self.log.error("Fallback \(index + 1) for \(name, privacy: .public) threw: \(error.localizedDescription, privacy: .public)")
                continue
            }
            guard let source else { continue }
            let partial = Self.downloadURL(in: directory, for: source.name)
            defer { try? FileManager.default.removeItem(at: partial) }
            do {
                try await source.write(partial)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                Self.log.error("Fallback \(index + 1) write for \(source.name, privacy: .public) threw: \(error.localizedDescription, privacy: .public)")
                continue
            }
            if Self.isReadableImage(partial) {
                let destination = directory.appending(path: source.name)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: partial, to: destination)
                Self.log.notice("Recovered \(name, privacy: .public) via fallback \(source.name, privacy: .public)")
                return destination
            }
            Self.log.error("Fallback \(index + 1) for \(source.name, privacy: .public) is unreadable (\(Self.describe(partial), privacy: .public))")
        }
        return nil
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

    /// Where a download of the original called `name` is written before it's moved
    /// into place: hidden, unique per attempt, and ending in the original's own file
    /// extension.
    ///
    /// The extension is the point. ImageIO types a file by its name first and its
    /// bytes second, and a TIFF-based RAW (ARW, CR2, NEF, DNG) is a TIFF on disk, so
    /// under a name like ".<uuid>.partial" it reads as a plain `public.tiff`, whose
    /// IFD holds no image ImageIO will decode: no pixel dimensions, and
    /// `isReadableImage` throws away a perfect 64 MB download, twice. Named
    /// ".<uuid>-DSC06439.ARW" it reads as `com.sony.arw-raw-image`, exactly as it
    /// will once it's in place. (`PhotoSource.isRAW` reads the extension too.)
    nonisolated static func downloadURL(in directory: URL, for name: String) -> URL {
        directory.appending(path: ".\(UUID().uuidString)-\(name)")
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
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let pixels = width > 0 ? "\(width)×\(height)" : "no pixel size"
        let status = "\(Self.name(CGImageSourceGetStatus(source)))/\(Self.name(CGImageSourceGetStatusAtIndex(source, 0)))"
        let count = CGImageSourceGetCount(source)
        return "\(megabytes), \(type), \(count) image\(count == 1 ? "" : "s"), \(pixels), ImageIO \(status)"
    }

    /// A `CGImageSourceStatus` in words. Its numbers mislead: 0 is
    /// `kCGImageStatusComplete`, so "ImageIO status 0/0" in a bug report meant the
    /// file had been read whole and sent one hunt for issue #3 the wrong way.
    private nonisolated static func name(_ status: CGImageSourceStatus) -> String {
        switch status {
        case .statusUnexpectedEOF: "unexpected EOF"
        case .statusInvalidData: "invalid data"
        case .statusUnknownType: "unknown type"
        case .statusReadingHeader: "reading header"
        case .statusIncomplete: "incomplete"
        case .statusComplete: "complete"
        @unknown default: "status \(status.rawValue)"
        }
    }

    /// Whether `url` is a complete image file: present, not empty, and with
    /// readable image properties. A truncated TIFF fails this (its directory of
    /// images is usually at the end), as does a file this app can't read at all.
    ///
    /// It reads `url` as ImageIO will, extension and all, so it must only ever be
    /// given a file under the name it will be used by: see `downloadURL(in:for:)`.
    nonisolated static func isReadableImage(_ url: URL) -> Bool {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size > 0,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        else { return false }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return false }
        for index in 0..<count {
            if let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
               (properties[kCGImagePropertyPixelWidth] as? Int ?? 0) > 0,
               (properties[kCGImagePropertyPixelHeight] as? Int ?? 0) > 0 {
                return true
            }
        }
        return false
    }

    /// Deletes the least recently used originals until the rest fit in `limit`
    /// bytes, and any downloads a previous launch left unfinished.
    public nonisolated func trim(limit: Int) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentAccessDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        var entries: [(URL, Int, Date)] = []
        for url in files {
            // Download files are hidden, cached originals never are, so a leading dot
            // marks a download a previous launch didn't finish (including the
            // ".<uuid>.partial" files older versions wrote).
            if url.lastPathComponent.hasPrefix(".") {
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
