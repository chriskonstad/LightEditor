import Foundation

/// What a problem report needs about a photo file that won't open: what its first
/// bytes say it is, whether the app may read it, whether its bytes are on the device,
/// and what kind of place it's in. For the log only (Settings › Report a Problem
/// attaches it); messages on screen use `OriginalsCache.describe`.
///
/// It never logs the folder's path, only the kind of place: folder names are the
/// user's own.
public enum FileDiagnostics {
    /// "starts 49 49 52 4f … (Olympus ORF); on the device, 13 MB allocated; iCloud Drive".
    public static func details(_ url: URL) -> String {
        [header(url), storage(url), location(url)].joined(separator: "; ")
    }

    /// The first 16 bytes in hex and the format they announce, or why they can't be read.
    static func header(_ url: URL) -> String {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let bytes = try handle.read(upToCount: 16) ?? Data()
            guard !bytes.isEmpty else { return "no bytes to read" }
            let hex = bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
            return "starts \(hex) (\(signature(bytes)))"
        } catch {
            let error = error as NSError
            // The POSIX error underneath says it plainly: permission denied, no such file.
            let underlying = (error.userInfo[NSUnderlyingErrorKey] as? NSError).map { underlying in
                let reason = underlying.domain == NSPOSIXErrorDomain ? " (\(String(cString: strerror(Int32(underlying.code)))))" : ""
                return ", \(underlying.domain) \(underlying.code)\(reason)"
            } ?? ""
            return "can't be read: \(error.domain) \(error.code)\(underlying)"
        }
    }

    /// The format a file's first bytes announce.
    static func signature(_ data: Data) -> String {
        let bytes = [UInt8](data)
        func starts(_ prefix: [UInt8]) -> Bool { bytes.starts(with: prefix) }
        func starts(_ text: String) -> Bool { starts(Array(text.utf8)) }
        if bytes.allSatisfy({ $0 == 0 }) { return "all zeros" }
        if starts([0x49, 0x49, 0x52, 0x4F]) || starts([0x49, 0x49, 0x52, 0x53]) || starts([0x4D, 0x4D, 0x4F, 0x52]) { return "Olympus ORF" }
        if starts([0x49, 0x49, 0x55, 0x00]) { return "Panasonic RW2" }
        if starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) { return "TIFF, as most RAWs are" }
        if starts("FUJIFILMCCD-RAW") { return "Fujifilm RAF" }
        if bytes.count >= 12, Array(bytes[4..<8]) == Array("ftyp".utf8) {
            return "ISO media, brand \(String(decoding: bytes[8..<12], as: UTF8.self))"
        }
        if starts([0xFF, 0xD8, 0xFF]) { return "JPEG" }
        if starts([0x89, 0x50, 0x4E, 0x47]) { return "PNG" }
        if starts("bplist") { return "property list" }
        if starts("<") || starts("{") { return "text" }
        return "unrecognized"
    }

    /// Whether the bytes are on the device: allocated size, and iCloud's state.
    static func storage(_ url: URL) -> String {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .fileAllocatedSizeKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return "no file information" }
        var parts: [String] = []
        if let size = values.fileSize, let allocated = values.fileAllocatedSize {
            parts.append(size > 0 && allocated == 0 ? "no bytes on the device (a placeholder)" : "\(allocated.formatted(.byteCount(style: .file))) allocated")
        }
        if values.isUbiquitousItem == true {
            parts.append("iCloud \(values.ubiquitousItemDownloadingStatus.map { $0.rawValue.replacingOccurrences(of: "NSURLUbiquitousItemDownloadingStatus", with: "") } ?? "status unknown")")
        }
        return parts.isEmpty ? "no file information" : parts.joined(separator: ", ")
    }

    /// The kind of place the file is in, never its path.
    static func location(_ url: URL) -> String {
        let path = url.resolvingSymlinksInPath().path
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        let temporary = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path
        var place = if path.contains("/Library/Mobile Documents/") { "iCloud Drive" }
            else if path.contains("/File Provider Storage/") { "On My iPhone or iPad" }
            else if path.contains("/Library/CloudStorage/") { "a cloud storage app's folder" }
            else if path.hasPrefix("/Volumes/") || path.contains("/LiveFiles/") { "an external drive" }
            else if path.contains("/Caches/Originals/") { "the app's copies of Photos originals" }
            else if path.hasPrefix(temporary) { "the app's temporary folder" }
            else if path.hasPrefix(home + "/") { "the app's own storage" }
            else { "a folder outside the app" }
        let keys: Set<URLResourceKey> = [.volumeIsRemovableKey, .volumeIsLocalKey]
        if let values = try? url.resourceValues(forKeys: keys) {
            if values.volumeIsRemovable == true { place += ", removable volume" }
            if values.volumeIsLocal == false { place += ", network volume" }
        }
        return place
    }
}
