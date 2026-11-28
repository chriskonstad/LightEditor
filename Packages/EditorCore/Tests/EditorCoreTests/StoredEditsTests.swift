import CryptoKit
import Foundation
import Testing
@testable import EditorCore

/// Edits people already have must keep opening, with nothing lost, in every later version.
///
/// `Fixtures/StoredEdits/<version>/` holds what each released version wrote into Photos for
/// one edit that uses everything that version could store: the recipe JSON, the compressed
/// adjustment data and its format identifier. `scripts/freeze-stored-edits.sh <tag>` makes
/// them from the tagged release's own code, so they're the real old formats, not today's
/// encoder imitating them. They're append-only: `SHA256SUMS` pins every file, and changing
/// one fails `archiveIsUntouched`. (`RecipeCompatibilityTests` pins today's encoding; this
/// suite pins the past.)
@Suite struct StoredEditsTests {
    static var folder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/StoredEdits")
    }

    static var versions: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { !$0.hasPrefix(".") && $0 != "SHA256SUMS" }
            .sorted { $0.compare($1, options: .numeric) == .orderedAscending }
    }

    /// Paths (version, then a JSON path like `params.light.exposure`) that a migration has
    /// changed on purpose, each with the reason. Everything else in an old edit must come
    /// through decoding unchanged.
    static let intendedChanges: [String: String] = [:]

    @Test func archiveIsUntouched() throws {
        let sums = try String(contentsOf: Self.folder.appending(path: "SHA256SUMS"), encoding: .utf8)
        var listed = Set<String>()
        for line in sums.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            listed.insert(parts[1])
            let data = try Data(contentsOf: Self.folder.appending(path: parts[1]))
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(hash == parts[0], """
                \(parts[1]) changed. Frozen edits are what people's photos already hold: never edit or \
                re-record them. If a migration changes how they decode, list the path in intendedChanges.
                """)
        }
        for version in Self.versions {
            for file in try FileManager.default.contentsOfDirectory(atPath: Self.folder.appending(path: version).path)
            where !file.hasPrefix(".") {
                #expect(listed.contains("\(version)/\(file)"), "\(version)/\(file) isn't in SHA256SUMS; freeze with scripts/freeze-stored-edits.sh")
            }
        }
        #expect(Self.versions.count >= 3, "the 1.0, 1.0.4 and 1.0.6 edits are missing")
    }

    /// Photos hands us the adjustment data only if we say we can read its format, so the
    /// identifier and version every release wrote must stay readable.
    @Test(arguments: versions) func photosStillHandsUsTheEdit(version: String) throws {
        let format = try String(contentsOf: Self.folder.appending(path: "\(version)/format.txt"), encoding: .utf8)
            .split(separator: " ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        #expect(AdjustmentFormat.canHandle(identifier: format[0], version: format[1]),
                "\(version)'s edits (\(format.joined(separator: " "))) would be ignored: Photos would show them as another app's")
        let fromPhotos = try AdjustmentFormat.decode(Data(contentsOf: Self.folder.appending(path: "\(version)/everything.adjustmentdata")))
        let fromJSON = try RecipeCodec.decode(Data(contentsOf: Self.folder.appending(path: "\(version)/everything.json")))
        #expect(fromPhotos == fromJSON)
        #expect(fromJSON.schemaVersion == Recipe.currentSchemaVersion)
    }

    /// Every value in the old edit comes through decoding and re-encoding: nothing dropped,
    /// renamed or changed. New fields may appear (with their defaults); old ones may not go.
    @Test(arguments: versions) func nothingIsLost(version: String) throws {
        let data = try Data(contentsOf: Self.folder.appending(path: "\(version)/everything.json"))
        let old = try JSONSerialization.jsonObject(with: data)
        let now = try JSONSerialization.jsonObject(with: RecipeCodec.encode(RecipeCodec.decode(data)))
        var lost: [String] = []
        Self.compare(old, now, path: "", version: version, lost: &lost)
        #expect(lost.isEmpty, """
            Decoding \(version)'s edit loses or changes: \(lost.prefix(12).joined(separator: "; ")). \
            Old photos would open without it. Decode the old form (a migration, or decodeIfPresent with \
            the old default), or, if the change is deliberate, list the path in intendedChanges with why.
            """)
        // The decoded edit is stable: saving it again and reopening changes nothing.
        let decoded = try RecipeCodec.decode(data)
        #expect(try RecipeCodec.decode(RecipeCodec.encode(decoded)) == decoded)
    }

    /// Every parameter an old edit can hold is still one the app reads: a renamed or removed
    /// key would decode fine and then be ignored, so the slider would silently reset.
    @Test(arguments: versions) func everyStoredKeyIsStillRead(version: String) throws {
        let catalog = try Self.catalog(version)
        let parameters = catalog["parameters"] as? [String] ?? []
        #expect(!parameters.isEmpty)
        for key in parameters {
            #expect(ParamCatalog.spec(for: ParamKey(key)) != nil || Self.intendedChanges["\(version) parameter.\(key)"] != nil,
                    "\(version)'s parameter \(key) is no longer in ParamCatalog: edits that set it lose it. Migrate it to its new key.")
        }
        for key in catalog["maskAdjustments"] as? [String] ?? [] {
            #expect(MaskLayer.adjustmentKeys.contains(ParamKey(key)) || Self.intendedChanges["\(version) maskAdjustment.\(key)"] != nil,
                    "\(version)'s mask adjustment \(key) is gone: old masks lose it")
        }
        let edit = try RecipeCodec.decode(Data(contentsOf: Self.folder.appending(path: "\(version)/everything.json")))
        for key in edit.params.keys where !key.isMask && !key.isRetouch {
            #expect(ParamCatalog.spec(for: key) != nil, "\(version)'s edit holds \(key), which nothing reads now")
        }
    }

    /// An edit stores only what was changed; everything else is the default of the day. So a
    /// changed default changes every old edit that never touched that slider. Defaults that
    /// depend on the photo (`nil`, like as-shot white balance) must stay photo-dependent.
    @Test(arguments: versions) func defaultsAreUnchanged(version: String) throws {
        let defaults = try Self.catalog(version)["scalarDefaults"] as? [String: Any] ?? [:]
        #expect(!defaults.isEmpty)
        for (key, then) in defaults where Self.intendedChanges["\(version) default.\(key)"] == nil {
            guard let spec = ParamCatalog.spec(for: ParamKey(key)) else { continue }  // everyStoredKeyIsStillRead reports it
            let now = spec.fixedDefault
            if let then = then as? NSNumber {
                #expect(now == then.doubleValue, """
                    \(key)'s default was \(then) in \(version), now \(now.map(String.init(describing:)) ?? "photo-dependent"): \
                    every \(version) edit that left it alone would change. Keep the old default for old edits \
                    (a migration that writes it into them), or list "\(version) default.\(key)" in intendedChanges with why.
                    """)
            } else {
                #expect(now == nil, "\(key) depended on the photo in \(version); now it's fixed at \(now ?? 0)")
            }
        }
    }

    static func catalog(_ version: String) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appending(path: "\(version)/catalog.json"))
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    /// An old edit still renders the same, in light (a default or a stage changing under
    /// an existing edit shows here). Render-golden tolerances; re-record with
    /// `EDITORCORE_RECORD=1` only when the look of old edits is meant to change.
    @Test(arguments: versions) func rendersTheSame(version: String) throws {
        let recipe = try RecipeCodec.decode(Data(contentsOf: Self.folder.appending(path: "\(version)/everything.json")))
        let image = GradeGraph.apply(recipe, to: RenderGoldenTests.chart, inputs: GradeInputs(defaults: .generic))
        try GoldenImage.check(image, name: "stored-\(version)", folder: "Goldens",
                              maxTolerance: RenderGoldenTests.maxTolerance, meanTolerance: RenderGoldenTests.meanTolerance)
    }

    /// `old` must be contained in `now`: every key of an object, every element of an array,
    /// and equal scalars.
    static func compare(_ old: Any, _ now: Any, path: String, version: String, lost: inout [String]) {
        // The schema version is meant to go up; migrations are checked by what they keep.
        if path == "schemaVersion" || intendedChanges["\(version) \(path)"] != nil { return }
        switch (old, now) {
        case (let old as [String: Any], let now as [String: Any]):
            for (key, value) in old {
                let child = path.isEmpty ? key : "\(path).\(key)"
                guard let match = now[key] else {
                    if intendedChanges["\(version) \(child)"] == nil { lost.append("\(child) is gone") }
                    continue
                }
                compare(value, match, path: child, version: version, lost: &lost)
            }
        case (let old as [Any], let now as [Any]):
            guard old.count == now.count else { lost.append("\(path) had \(old.count) items, now \(now.count)"); return }
            for (index, pair) in zip(old, now).enumerated() {
                compare(pair.0, pair.1, path: "\(path)[\(index)]", version: version, lost: &lost)
            }
        case (let old as NSNumber, let now as NSNumber):
            if abs(old.doubleValue - now.doubleValue) > 1e-9 { lost.append("\(path) was \(old), now \(now)") }
        case (let old as String, let now as String):
            if old != now { lost.append("\(path) was \"\(old)\", now \"\(now)\"") }
        case (is NSNull, is NSNull):
            break
        default:
            lost.append("\(path) changed type")
        }
    }
}
