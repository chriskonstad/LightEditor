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

    /// The reporter's TG-6 original decodes with RAW 7 on the Mac and in the iOS
    /// Simulator; what reached the app was most likely a JPEG under the ORF's name,
    /// which Core Image's RAW filter opens with decoder "None" and no Detail controls.
    @Test(arguments: [("P1010003.ORF", "JPEG"), ("DSC00004.ARW", "PNG")])
    func anotherImageUnderARAWNameOpensAsThatImage(name: String, format: String) async throws {
        let context = RenderContext.shared
        let image = solid(0.5, 0.4, 0.3, size: 96)
        let bytes = format == "JPEG"
            ? context.jpegRepresentation(of: image, colorSpace: RenderContext.sRGB)
            : context.pngRepresentation(of: image, format: .RGBA8, colorSpace: RenderContext.sRGB)
        let source = PhotoSource(url: try Self.file(name, bytes))
        #expect(source.isRAW)

        let decoder = RawDecoder(cache: DecodeCache(directory: nil))
        let info = try await decoder.info(for: source)
        #expect(!info.isRAW)
        #expect(info.formatUnderRAWName == format)
        #expect(info.badge == "Photo · \(format)")
        #expect(info.nativeSize == CGSize(width: 96, height: 96))

        // Detail works on it as on any JPEG: Core Image's noise reduction and sharpening.
        var stage = RawStageParams(decoderVersion: info.decoderVersion)
        stage.sharpness = 100
        let decoded = try await decoder.decode(source, rawStage: stage, longEdge: 96)
        #expect(decoded.size == CGSize(width: 96, height: 96))
        #expect(!decoded.info.isRAW)
    }

    /// A TIFF under a RAW's name still says what's wrong instead of opening: a RAW
    /// from a camera Core Image doesn't know can read as a TIFF, and opening it would
    /// edit its embedded thumbnail.
    @Test func aTIFFUnderARAWNameStillFails() async throws {
        let bytes = RenderContext.shared.tiffRepresentation(of: solid(0.5, 0.4, 0.3, size: 32), format: .RGBA8, colorSpace: RenderContext.sRGB)
        let source = PhotoSource(url: try Self.file("P1010005.ORF", bytes))
        let decoder = RawDecoder(cache: DecodeCache(directory: nil))
        await #expect(throws: DecodeError.self) {
            _ = try await decoder.info(for: source)
        }
    }

    @Test func aFileThatIsWhatItsNameSaysHasNoFormatUnderARAWName() async throws {
        let bytes = try #require(RenderContext.shared.jpegRepresentation(of: solid(0.5, 0.4, 0.3, size: 32), colorSpace: RenderContext.sRGB))
        let source = PhotoSource(url: try Self.file("IMG_0006.JPG", bytes))
        let info = try await RawDecoder(cache: DecodeCache(directory: nil)).info(for: source)
        #expect(info.formatUnderRAWName == nil)
        #expect(info.badge == "Photo")
    }
}
