import Foundation
import Synchronization

/// Synchronous backing store for `CrashGuard` markers.
///
/// Writes must complete synchronously before returning so a crash immediately
/// after setting a marker leaves it on disk for the next launch.
public protocol CrashGuardStore: Sendable {
    func read() -> Data?
    func write(_ data: Data)
    func remove()
}

/// File-backed `CrashGuardStore` in Application Support using atomic writes.
public struct FileCrashGuardStore: CrashGuardStore {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appending(path: "CrashGuard/state.json", directoryHint: .notDirectory)
    }

    public func read() -> Data? {
        try? Data(contentsOf: fileURL)
    }

    public func write(_ data: Data) {
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    public func remove() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// In-memory `CrashGuardStore` for unit tests.
public final class MemoryCrashGuardStore: CrashGuardStore {
    private let data = Mutex<Data?>(nil)

    public init(initial: Data? = nil) {
        if let initial { data.withLock { $0 = initial } }
    }

    public func read() -> Data? { data.withLock { $0 } }
    public func write(_ bytes: Data) { data.withLock { $0 = bytes } }
    public func remove() { data.withLock { $0 = nil } }
}

/// Guards against crash loops when re-applying a photo's edit or rendering its
/// Files-library preview crashes the app.
public protocol CrashGuarding: Sendable {
    /// True if a previous foreground launch died with `assetID` open in the editor
    /// and safe mode has not yet been resolved for it.
    func needsSafeOpen(for assetID: String) -> Bool
    /// Persists synchronously that `assetID` is open with edits in the foreground editor.
    func beginEditing(assetID: String)
    /// Clears the active foreground editor marker for `assetID` on a clean close.
    func endEditing(assetID: String)
    /// Persists synchronously that an async full-size render/save job is running for `assetID`
    /// (after closing the photo or entering the background). Kept on disk until `endSaving` so
    /// a crash during the heavy save render triggers safe open on the next launch.
    func beginSaving(assetID: String)
    /// Clears the active save marker once the save completes, fails, or is cancelled.
    func endSaving(assetID: String)
    /// Clears safe-open state for `assetID` once the user restores, discards, or starts a new edit.
    func resolveSafeOpen(for assetID: String)

    /// True if a previous launch died while rendering this asset's edited preview
    /// for `digest`, or while editing this asset in the foreground.
    func shouldSkipPreview(for assetID: String, digest: String) -> Bool
    /// Persists synchronously that a Files-library edited preview render is running.
    func beginPreviewRender(assetID: String, digest: String)
    /// Clears the active preview render marker once rendering completes or cancels.
    func endPreviewRender(assetID: String, digest: String)
    /// Clears any recorded preview crash for `assetID` (e.g. after saving a new edit or reverting).
    func clearPreviewCrash(for assetID: String)

    /// Clears active markers on disk when entering the background so OS kills of a
    /// backgrounded app do not trigger safe mode.
    func appDidEnterBackground()
    /// Restores active markers on disk when returning to the foreground.
    func appWillEnterForeground()
    /// Clears active markers on graceful termination (e.g. macOS ⌘Q).
    func appWillTerminate()
    /// Deletes all persisted and in-memory state (for UI test `-ResetState YES`).
    func reset()
}

/// Persistent crash-loop guard shared by the editor and `FilesLibrary`.
///
/// On launch (`init`), any active editor or preview markers left on disk by the
/// previous process mean that process died unexpectedly while applying those edits
/// in the foreground. They are promoted into `crashedEditors` / `crashedPreviews`
/// so the next open of that photo enters safe mode (original, no edits applied,
/// banner with Restore / Discard) and the Files grid skips rendering its edited
/// preview until the sidecar changes or is discarded.
public final class CrashGuard: CrashGuarding {
    public static let shared = CrashGuard(store: FileCrashGuardStore(fileURL: FileCrashGuardStore.defaultURL()))

    private struct PreviewKey: Hashable, Sendable {
        var assetID: String
        var digest: String
    }

    private struct PersistedState: Codable, Equatable {
        var version: Int = 1
        var activeEditor: String?
        var activeSaves: Set<String> = []
        var activePreviews: [String: String] = [:]
        var crashedEditors: Set<String> = []
        var crashedPreviews: [String: String] = [:]

        var isEmpty: Bool {
            activeEditor == nil && activeSaves.isEmpty && activePreviews.isEmpty && crashedEditors.isEmpty && crashedPreviews.isEmpty
        }

        init(
            version: Int = 1,
            activeEditor: String? = nil,
            activeSaves: Set<String> = [],
            activePreviews: [String: String] = [:],
            crashedEditors: Set<String> = [],
            crashedPreviews: [String: String] = [:]
        ) {
            self.version = version
            self.activeEditor = activeEditor
            self.activeSaves = activeSaves
            self.activePreviews = activePreviews
            self.crashedEditors = crashedEditors
            self.crashedPreviews = crashedPreviews
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
            activeEditor = try container.decodeIfPresent(String.self, forKey: .activeEditor)
            activeSaves = try container.decodeIfPresent(Set<String>.self, forKey: .activeSaves) ?? []
            activePreviews = try container.decodeIfPresent([String: String].self, forKey: .activePreviews) ?? [:]
            crashedEditors = try container.decodeIfPresent(Set<String>.self, forKey: .crashedEditors) ?? []
            crashedPreviews = try container.decodeIfPresent([String: String].self, forKey: .crashedPreviews) ?? [:]
        }
    }

    private struct RuntimeState {
        var inBackground = false
        /// Set by `appWillTerminate`. On the Mac, ⌘Q posts it before the window closes,
        /// and closing the editor then starts a save the exiting process never finishes;
        /// a marker armed after this point would make a clean quit look like a crash.
        var terminating = false
        var currentEditor: String?
        var saveCounts: [String: Int] = [:]
        var previewCounts: [PreviewKey: Int] = [:]
        var crashedEditors: Set<String> = []
        var crashedPreviews: [String: String] = [:]

        var persisted: PersistedState {
            let quiet = inBackground || terminating
            var activePreviews: [String: String] = [:]
            if !quiet {
                for (key, count) in previewCounts where count > 0 {
                    activePreviews[key.assetID] = key.digest
                }
            }
            let activeSaves: Set<String> = quiet
                ? []
                : Set(saveCounts.compactMap { $0.value > 0 ? $0.key : nil })
            return PersistedState(
                activeEditor: quiet ? nil : currentEditor,
                activeSaves: activeSaves,
                activePreviews: activePreviews,
                crashedEditors: crashedEditors,
                crashedPreviews: crashedPreviews
            )
        }
    }

    private let store: any CrashGuardStore
    private let state: Mutex<RuntimeState>

    public init(store: any CrashGuardStore) {
        self.store = store
        var initial = RuntimeState()
        var promoted = false
        if let data = store.read(), let loaded = try? JSONDecoder().decode(PersistedState.self, from: data) {
            initial.crashedEditors = loaded.crashedEditors
            initial.crashedPreviews = loaded.crashedPreviews
            if let crashed = loaded.activeEditor {
                initial.crashedEditors.insert(crashed)
                promoted = true
            }
            if !loaded.activeSaves.isEmpty {
                initial.crashedEditors.formUnion(loaded.activeSaves)
                promoted = true
            }
            if !loaded.activePreviews.isEmpty {
                for (assetID, digest) in loaded.activePreviews {
                    initial.crashedPreviews[assetID] = digest
                }
                promoted = true
            }
        }
        self.state = Mutex(initial)
        if promoted {
            let snapshot = initial.persisted
            Self.persist(snapshot, to: store)
        }
    }

    public func needsSafeOpen(for assetID: String) -> Bool {
        state.withLock { $0.crashedEditors.contains(assetID) }
    }

    public func beginEditing(assetID: String) {
        mutate { state in
            state.currentEditor = assetID
        }
    }

    public func endEditing(assetID: String) {
        mutate { state in
            if state.currentEditor == assetID {
                state.currentEditor = nil
            }
        }
    }

    public func beginSaving(assetID: String) {
        mutate { state in
            state.saveCounts[assetID, default: 0] += 1
        }
    }

    public func endSaving(assetID: String) {
        mutate { state in
            guard let count = state.saveCounts[assetID] else { return }
            if count <= 1 {
                state.saveCounts.removeValue(forKey: assetID)
            } else {
                state.saveCounts[assetID] = count - 1
            }
        }
    }

    public func resolveSafeOpen(for assetID: String) {
        mutate { state in
            state.crashedEditors.remove(assetID)
        }
    }

    public func shouldSkipPreview(for assetID: String, digest: String) -> Bool {
        state.withLock { state in
            if state.crashedEditors.contains(assetID) { return true }
            return state.crashedPreviews[assetID] == digest
        }
    }

    public func beginPreviewRender(assetID: String, digest: String) {
        mutate { state in
            let key = PreviewKey(assetID: assetID, digest: digest)
            state.previewCounts[key, default: 0] += 1
        }
    }

    public func endPreviewRender(assetID: String, digest: String) {
        mutate { state in
            let key = PreviewKey(assetID: assetID, digest: digest)
            guard let count = state.previewCounts[key] else { return }
            if count <= 1 {
                state.previewCounts.removeValue(forKey: key)
            } else {
                state.previewCounts[key] = count - 1
            }
        }
    }

    public func clearPreviewCrash(for assetID: String) {
        mutate { state in
            state.crashedPreviews.removeValue(forKey: assetID)
        }
    }

    public func appDidEnterBackground() {
        mutate { state in
            state.inBackground = true
        }
    }

    public func appWillEnterForeground() {
        mutate { state in
            state.inBackground = false
        }
    }

    public func appWillTerminate() {
        mutate { state in
            state.terminating = true
            state.currentEditor = nil
            state.saveCounts.removeAll()
            state.previewCounts.removeAll()
        }
    }

    public func reset() {
        state.withLock { state in
            state = RuntimeState()
            store.remove()
        }
    }

    private func mutate(_ update: (inout RuntimeState) -> Void) {
        state.withLock { state in
            let before = state.persisted
            update(&state)
            let after = state.persisted
            if after != before {
                Self.persist(after, to: store)
            }
        }
    }

    private static func persist(_ snapshot: PersistedState, to store: any CrashGuardStore) {
        if snapshot.isEmpty {
            store.remove()
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(snapshot) {
            store.write(data)
        }
    }
}
