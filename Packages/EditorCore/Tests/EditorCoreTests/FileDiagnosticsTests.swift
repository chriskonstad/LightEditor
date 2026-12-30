import Foundation
import Testing
@testable import EditorCore

/// What the log says about a file that won't open, for problem reports.
@Suite struct FileDiagnosticsTests {
    static func file(_ bytes: [UInt8], name: String = "P1010001.ORF") throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "diagnostics-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: name)
        try Data(bytes).write(to: url)
        return url
    }

    @Test(arguments: [
        ([0x49, 0x49, 0x52, 0x4F, 0x08, 0x00, 0x00, 0x00], "Olympus ORF"),
        ([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00], "TIFF, as most RAWs are"),
        ([0xFF, 0xD8, 0xFF, 0xE1, 0x00, 0x10], "JPEG"),
        ([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63], "ISO media, brand heic"),
        ([0x00, 0x00, 0x00, 0x00, 0x00, 0x00], "all zeros"),
        (Array("<html><body>".utf8), "text"),
    ] as [([UInt8], String)])
    func namesTheFormatTheBytesAnnounce(bytes: [UInt8], format: String) {
        #expect(FileDiagnostics.signature(Data(bytes)) == format)
    }

    @Test func showsTheFirstBytesAndTheKindOfPlace() throws {
        let url = try Self.file([0x49, 0x49, 0x52, 0x4F, 0x08, 0x00, 0x00, 0x00])
        let details = FileDiagnostics.details(url)
        #expect(details.hasPrefix("starts 49 49 52 4f 08 00 00 00 (Olympus ORF)"), "\(details)")
        #expect(details.contains("the app's temporary folder"), "\(details)")
        #expect(!details.contains(url.deletingLastPathComponent().lastPathComponent), "folder names stay out of the log: \(details)")
    }

    @Test func saysWhyAFileCantBeRead() throws {
        let url = try Self.file([0x49, 0x49, 0x52, 0x4F])
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        #expect(FileDiagnostics.header(url).hasSuffix("NSPOSIXErrorDomain 13 (Permission denied)"), "\(FileDiagnostics.header(url))")
        let missing = url.deletingLastPathComponent().appending(path: "gone.ORF")
        #expect(FileDiagnostics.header(missing).hasSuffix("NSPOSIXErrorDomain 2 (No such file or directory)"), "\(FileDiagnostics.header(missing))")
        #expect(FileDiagnostics.storage(missing) == "no file information")
    }
}
