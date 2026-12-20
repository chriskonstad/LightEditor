#if DEBUG
import CoreImage
import EditorCore
import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers

/// Debug-only spike (M5.0): `-FilesToPhotosSpike <folder>` edits RAWs in a copy of a
/// folder (a FilesLibrary), adds each to Photos as an editable photo
/// (`PhotoKitLibrary.addEditablePhoto`), and reads it back the way LightEditor and
/// Photos do: a single ARW, and a RAF with a JPEG made from its preview (a RAW+JPEG
/// pair). Then it saves an edited copy (`addPhoto`). Logs `SPIKE` lines. Run it in a
/// simulator, never against a real library.
enum FilesToPhotosSpike {
    static func runIfRequested() {
        guard let path = UserDefaults.standard.string(forKey: "FilesToPhotosSpike"), !path.isEmpty else { return }
        Task.detached(priority: .userInitiated) { await run(URL(fileURLWithPath: path, isDirectory: true)) }
    }

    /// To stderr, which isn't buffered, so `simctl launch --stderr` shows lines as they come.
    static func log(_ line: String) { FileHandle.standardError.write(Data("SPIKE \(line)\n".utf8)) }

    static func run(_ source: URL) async {
        do {
            let folder = FileManager.default.temporaryDirectory.appending(path: "files-spike-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source.appending(path: "DSC04921.ARW"), to: folder.appending(path: "DSC04921.ARW"))
            try FileManager.default.copyItem(at: source.appending(path: "DSCF2030.raf"), to: folder.appending(path: "DSCF2030.raf"))
            // The pair's JPEG, from the RAF's own preview.
            let preview = try require(EmbeddedPreview.load(folder.appending(path: "DSCF2030.raf"), maxPixelSize: 1600), "no RAF preview")
            let destination = try require(CGImageDestinationCreateWithURL(folder.appending(path: "DSCF2030.JPG") as CFURL, UTType.jpeg.identifier as CFString, 1, nil), "no JPEG writer")
            CGImageDestinationAddImage(destination, preview, nil)
            CGImageDestinationFinalize(destination)

            let files = FilesLibrary(directory: folder)
            let photos = PhotoKitLibrary()
            let clock = HybridLogicalClock(node: "spike")
            let assets = await files.assets(in: .recents)
            log("folder lists \(assets.count) photos: \((0..<assets.count).map { assets[$0].id })")
            for index in 0..<assets.count {
                let asset = assets[index]
                let session = try await files.beginEditing(asset) { _ in }
                let info = try await RawDecoder.shared.info(for: session.original)
                var recipe = Recipe(decoder: DecoderPin(version: info.decoderVersion))
                recipe.setScalar(.exposure, 0.7, at: clock.now())
                recipe.setScalar(.borderWidth, 5, at: clock.now())
                let data = try await Exporter.render(source: session.original, recipe: recipe.look, luts: nil, options: photos.savedImageOptions(for: recipe, format: .heic), priority: .now)
                let companion = files.companionURL(for: asset)
                log("\(asset.id): adding editable, companion=\(companion?.lastPathComponent ?? "none"), rendered \(data.count / 1000) KB")
                try await photos.addEditablePhoto(original: session.original.url, companion: companion, recipe: recipe, rendered: data, format: .heic)
                try await inspect(named: (asset.id as NSString).deletingPathExtension, expecting: recipe, photos: photos)
            }

            // An edited copy only.
            let session = try await files.beginEditing(assets[0]) { _ in }
            let copy = try await Exporter.renderToFile(source: session.original, recipe: Recipe(), luts: nil, options: ExportOptions(format: .jpeg, longEdge: 2048), baseName: "spike-copy")
            try await photos.addPhoto(fileAt: copy)
            let added = PHAsset.fetchAssets(with: .image, options: nil)
            var found = false
            added.enumerateObjects { asset, _, _ in
                if PHAssetResource.assetResources(for: asset).contains(where: { $0.originalFilename == "spike-copy.jpg" }) { found = true }
            }
            log("edited copy in Photos: \(found)")
            log("folder afterwards: \(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted())")
            log("done")
        } catch {
            log("FAILED \(error)")
        }
    }

    static func inspect(named base: String, expecting recipe: Recipe, photos: PhotoKitLibrary) async throws {
        var match: PHAsset?
        PHAsset.fetchAssets(with: .image, options: nil).enumerateObjects { asset, _, _ in
            if PHAssetResource.assetResources(for: asset).contains(where: { ($0.originalFilename as NSString).deletingPathExtension == base }) { match = asset }
        }
        let asset = try require(match, "\(base) isn't in Photos")
        let resources = PHAssetResource.assetResources(for: asset).map { "\($0.type.rawValue):\($0.originalFilename)" }
        log("\(base): in Photos as \(asset.localIdentifier), edited=\(asset.hasAdjustments), resources \(resources)")
        let session = try await photos.beginEditing(PhotoAsset(id: asset.localIdentifier)) { _ in }
        switch session.stored {
        case .ours(let stored):
            log("\(base): LightEditor reopens the edit: exposure \(stored.scalar(.exposure) ?? 0), border \(stored.scalar(.borderWidth) ?? 0), same=\(stored == recipe), original \(session.filename)")
        case .foreign(let reason): log("\(base): FOREIGN edit \(reason)")
        case .unreadable(let reason): log("\(base): UNREADABLE edit \(reason)")
        case .none: log("\(base): NO EDIT")
        }
    }

    struct Missing: Error { let what: String }
    static func require<T>(_ value: T?, _ what: String) throws -> T {
        guard let value else { throw Missing(what: what) }
        return value
    }
}
#endif
