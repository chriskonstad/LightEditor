import CryptoKit
import Foundation

/// Identifies the stored edit in the library that a draft started from, so a
/// draft is dropped if the stored edit was deleted (e.g. a removed `.lightedit`
/// sidecar) or changed on another device.
public struct DraftBaseline: RawRepresentable, Codable, Sendable, Hashable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// The photo had no stored edit in the library when editing began.
    public static let none = DraftBaseline(rawValue: "none")

    /// Computes a deterministic baseline digest for the library's `StoredEdit`.
    public static func of(_ stored: StoredEdit) -> DraftBaseline {
        switch stored {
        case .none:
            return .none
        case .ours(let recipe):
            // As stored: the editor computes this from the recipe in memory when it
            // saves, and opening computes it from the edit read back. Encoding isn't
            // the same for both (points round, a font picked by name may read back as
            // its preset), and a mismatch would drop the next draft as stale.
            if let data = try? RecipeCodec.encode(recipe.asStored) {
                let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                return DraftBaseline(rawValue: "ours:\(hex)")
            }
            return DraftBaseline(rawValue: "ours:unencodable")
        case .foreign(let identifier):
            let hex = SHA256.hash(data: Data(identifier.utf8)).map { String(format: "%02x", $0) }.joined()
            return DraftBaseline(rawValue: "foreign:\(hex)")
        case .unreadable(let reason):
            let hex = SHA256.hash(data: Data(reason.utf8)).map { String(format: "%02x", $0) }.joined()
            return DraftBaseline(rawValue: "unreadable:\(hex)")
        }
    }
}

/// Unsaved edits, written to disk after every change so a crash or a killed app
/// doesn't lose them. Edits reach the library only when the photo is closed or
/// the app goes to the background; saving clears the draft.
///
/// Each draft records the `DraftBaseline` of the stored edit it started from. On
/// open, a draft whose baseline no longer matches the library's current stored
/// edit (for instance, a deleted `.lightedit` sidecar or an edit made on another
/// device) is dropped instead of resurrecting deleted edits. Legacy v1 draft
/// files written without a baseline remain readable and are migrated in place.
public struct RecipeDrafts: Sendable {
    public static let shared = RecipeDrafts(
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "Drafts", directoryHint: .isDirectory)
    )

    let directory: URL?

    public init(directory: URL?) {
        self.directory = directory
        if let directory { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    }

    private func url(for assetID: String) -> URL? {
        guard let directory else { return nil }
        let digest = SHA256.hash(data: Data(assetID.utf8))
        return directory.appending(path: digest.prefix(16).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    /// Saves `recipe` along with the `baseline` stored edit it started from.
    public func save(_ recipe: Recipe, for assetID: String, baseline: DraftBaseline = .none) {
        guard let url = url(for: assetID), let data = encodeEnvelope(recipe: recipe, baseline: baseline) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Loads a draft unconditionally (both v2 envelope and legacy v1 files).
    public func load(for assetID: String) -> Recipe? {
        guard let url = url(for: assetID), let data = try? Data(contentsOf: url) else { return nil }
        return decode(data)?.recipe
    }

    /// Loads a draft only if its starting baseline matches `currentBaseline`.
    ///
    /// - If the draft's recorded baseline differs from `currentBaseline` (e.g. the
    ///   `.lightedit` sidecar was deleted or changed elsewhere), the stale draft is
    ///   removed from disk and `nil` is returned.
    /// - Legacy v1 drafts without a baseline remain readable and are migrated on
    ///   disk to the v2 envelope tagged with `currentBaseline`.
    public func load(for assetID: String, matching currentBaseline: DraftBaseline) -> Recipe? {
        guard let url = url(for: assetID), let data = try? Data(contentsOf: url) else { return nil }
        guard let loaded = decode(data) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        guard let recorded = loaded.baseline else {
            // Migrate legacy draft file to v2 with the current baseline.
            save(loaded.recipe, for: assetID, baseline: currentBaseline)
            return loaded.recipe
        }
        guard recorded == currentBaseline else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return loaded.recipe
    }

    /// The baseline recorded on disk for `assetID`, or nil if none (missing or legacy v1).
    public func baseline(for assetID: String) -> DraftBaseline? {
        guard let url = url(for: assetID), let data = try? Data(contentsOf: url) else { return nil }
        return decode(data)?.baseline
    }

    /// Removes the draft if it holds `saved` (a newer draft stays). The draft is read
    /// back from disk, so it's compared with `saved` as stored.
    public func clear(for assetID: String, ifMatching saved: Recipe? = nil) {
        guard let url = url(for: assetID) else { return }
        if let saved, let draft = load(for: assetID), draft.params != saved.asStored.params { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Envelope codec

    private static let currentDraftVersion = 2

    private func encodeEnvelope(recipe: Recipe, baseline: DraftBaseline) -> Data? {
        guard let recipeData = try? RecipeCodec.encode(recipe),
              let recipeObject = try? JSONSerialization.jsonObject(with: recipeData) else { return nil }
        let envelope: [String: Any] = [
            "draftVersion": Self.currentDraftVersion,
            "baseline": baseline.rawValue,
            "recipe": recipeObject,
        ]
        return try? JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private func decode(_ data: Data) -> (recipe: Recipe, baseline: DraftBaseline?)? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if object["draftVersion"] != nil,
           let baselineString = object["baseline"] as? String,
           let recipeObject = object["recipe"],
           let recipeData = try? JSONSerialization.data(withJSONObject: recipeObject),
           let recipe = try? RecipeCodec.decode(recipeData) {
            return (recipe, DraftBaseline(rawValue: baselineString))
        }
        // Legacy v1 format: raw RecipeCodec JSON at top level.
        guard let recipe = try? RecipeCodec.decode(data) else { return nil }
        return (recipe, nil)
    }
}

extension Recipe {
    /// The recipe as it reads back once stored. Encoding rounds points and colors,
    /// and decoding turns some values into their usual form, so compare a recipe in
    /// memory with a stored one through this.
    public var asStored: Recipe {
        (try? RecipeCodec.decode(RecipeCodec.encode(self))) ?? self
    }
}
