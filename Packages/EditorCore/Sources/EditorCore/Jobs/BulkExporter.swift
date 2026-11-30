import Foundation

/// Exports edited copies of many photos: each one rendered with its whole edit (the
/// look plus border and watermark) to a HEIC or JPEG, never the original or its edit.
public enum BulkExporter {
    /// Renders each photo into `directory`, one at a time, named after its original
    /// (with a number when two share a name). Photos with no edit export as shot.
    /// Returns the files in the order of `assets`.
    public static func export(
        _ assets: [PhotoAsset],
        from library: any PhotoLibrary,
        options: ExportOptions,
        luts: (any LUTProvider)?,
        decoder: RawDecoder = .shared,
        into directory: URL,
        progress: @escaping @Sendable (_ fraction: Double, _ completed: Int) -> Void
    ) async throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var files: [URL] = []
        for (index, asset) in assets.enumerated() {
            try Task.checkCancellation()
            let session = try await library.beginEditing(asset) { _ in }
            let recipe: Recipe
            if case .ours(let stored) = session.stored {
                recipe = stored
            } else {
                recipe = Recipe(decoder: DecoderPin(version: try await decoder.info(for: session.original).decoderVersion))
            }
            let total = Double(assets.count)
            let data = try await Exporter.render(source: session.original, recipe: recipe, luts: luts, options: options, decoder: decoder, progress: { fraction in
                progress((Double(index) + fraction) / total, index)
            })
            let baseName = (session.filename as NSString).deletingPathExtension
            let url = FilesLibrary.unusedName(for: "\(baseName).\(options.format.fileExtension)", in: directory)
            try data.write(to: url, options: .atomic)
            files.append(url)
            progress(Double(index + 1) / total, index + 1)
        }
        return files
    }

    /// Adds photos from a folder to Photos as editable photos: each original (and its
    /// RAW+JPEG companion) with its edit attached, rendered at the photo's saved image
    /// size. Photos without an edit are added as they are. The folder isn't changed.
    public static func addEditable(
        _ assets: [PhotoAsset],
        from folder: FilesLibrary,
        to photos: any EditablePhotoImport,
        luts: (any LUTProvider)?,
        decoder: RawDecoder = .shared,
        progress: @escaping @Sendable (_ fraction: Double, _ completed: Int) -> Void
    ) async throws {
        for (index, asset) in assets.enumerated() {
            try Task.checkCancellation()
            let session = try await folder.beginEditing(asset) { _ in }
            let companion = folder.companionURL(for: asset)
            let total = Double(assets.count)
            if case .ours(let recipe) = session.stored {
                // The image Photos shows is the look, without border or watermark.
                let data = try await Exporter.render(
                    source: session.original, recipe: recipe.look, luts: luts,
                    options: photos.savedImageOptions(for: recipe, format: .heic), decoder: decoder,
                    progress: { progress((Double(index) + $0 * 0.9) / total, index) }
                )
                try await photos.addEditablePhoto(original: session.original.url, companion: companion, recipe: recipe, rendered: data, format: .heic)
            } else if let companion {
                try await photos.addPhoto(fileAt: companion, rawAlternate: session.original.url)
            } else {
                try await photos.addPhoto(fileAt: session.original.url)
            }
            progress(Double(index + 1) / total, index + 1)
        }
    }
}
