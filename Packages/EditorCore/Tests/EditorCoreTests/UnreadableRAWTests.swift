import Foundation
import Testing
@testable import EditorCore

/// A RAW Core Image can't read (issue #10: an Olympus ORF opened as "RAW · RAW None",
/// and noise reduction and sharpening did nothing).
@Suite struct UnreadableRAWTests {
    static func file(_ name: String, _ bytes: Data?) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "unreadable-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: name)
        if let bytes { try bytes.write(to: url) }
        return url
    }

    @Test(arguments: [("P1010001.ORF", Data("not a raw".utf8), "9 bytes"), ("P1010002.ORF", nil, "missing")])
    func saysWhatsWrongInsteadOfOpening(name: String, bytes: Data?, detail: String) async throws {
        let source = PhotoSource(url: try Self.file(name, bytes))
        #expect(source.isRAW)
        let decoder = RawDecoder(cache: DecodeCache(directory: nil))
        await #expect {
            _ = try await decoder.info(for: source)
        } throws: { error in
            guard case .unreadable(_, let reason) = error as? DecodeError else { return false }
            return reason.hasPrefix(detail)
        }
        await #expect(throws: DecodeError.self) {
            _ = try await decoder.decode(source, rawStage: RawStageParams(decoderVersion: "9"), longEdge: 256)
        }
    }
}
