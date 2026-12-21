import CoreImage
import Foundation
import Testing
@testable import EditorCore

@Suite struct CrashGuardTests {
    // MARK: Editor guard state machine

    @Test func cleanCloseDoesNotTriggerSafeOpen() {
        let store = MemoryCrashGuardStore()
        let launch1 = CrashGuard(store: store)
        launch1.beginEditing(assetID: "photo-1")
        #expect(store.read() != nil, "marker must be persisted synchronously")
        launch1.endEditing(assetID: "photo-1")
        #expect(store.read() == nil, "clean close clears marker")

        let launch2 = CrashGuard(store: store)
        #expect(!launch2.needsSafeOpen(for: "photo-1"))
    }

    @Test func foregroundCrashTriggersSafeOpenForThatPhotoOnly() {
        let store = MemoryCrashGuardStore()
        let launch1 = CrashGuard(store: store)
        launch1.beginEditing(assetID: "photo-1")
        // Process dies without endEditing / background / terminate.

        let launch2 = CrashGuard(store: store)
        #expect(launch2.needsSafeOpen(for: "photo-1"))
        #expect(!launch2.needsSafeOpen(for: "photo-2"))

        // Opening another photo and closing cleanly does not clear photo-1's safe-open state.
        launch2.beginEditing(assetID: "photo-2")
        launch2.endEditing(assetID: "photo-2")
        #expect(launch2.needsSafeOpen(for: "photo-1"))

        // Safe-open state survives another relaunch until resolved.
        let launch3 = CrashGuard(store: store)
        #expect(launch3.needsSafeOpen(for: "photo-1"))
        #expect(!launch3.needsSafeOpen(for: "photo-2"))
    }

    @Test func restoreThenReCrashTriggersSafeOpenAgain() {
        let store = MemoryCrashGuardStore()
        let launch1 = CrashGuard(store: store)
        launch1.beginEditing(assetID: "photo-1")

        let launch2 = CrashGuard(store: store)
        #expect(launch2.needsSafeOpen(for: "photo-1"))
        // User chooses Restore: resolve safe mode, then arm guard before re-applying.
        launch2.resolveSafeOpen(for: "photo-1")
        #expect(!launch2.needsSafeOpen(for: "photo-1"))
        launch2.beginEditing(assetID: "photo-1")
        // App crashes again during restore.

        let launch3 = CrashGuard(store: store)
        #expect(launch3.needsSafeOpen(for: "photo-1"))
    }

    @Test func backgroundKillDoesNotTriggerSafeOpen() {
        let store = MemoryCrashGuardStore()
        let launch1 = CrashGuard(store: store)
        launch1.beginEditing(assetID: "photo-1")
        #expect(store.read() != nil)

        launch1.appDidEnterBackground()
        #expect(store.read() == nil, "backgrounding clears active marker on disk")

        // OS terminates the backgrounded process (no endEditing, no willTerminate).
        let launch2 = CrashGuard(store: store)
        #expect(!launch2.needsSafeOpen(for: "photo-1"))
    }

    @Test func returningToForegroundRearmsMarker() {
        let store = MemoryCrashGuardStore()
        let launch1 = CrashGuard(store: store)
        launch1.beginEditing(assetID: "photo-1")
        launch1.appDidEnterBackground()
        #expect(store.read() == nil)

        launch1.appWillEnterForeground()
        #expect(store.read() != nil, "foreground return restores active marker")

        // Process crashes in foreground after resuming.
        let launch2 = CrashGuard(store: store)
        #expect(launch2.needsSafeOpen(for: "photo-1"))
    }

    @Test func gracefulTerminationDoesNotTriggerSafeOpen() {
        let store = MemoryCrashGuardStore()
        let launch1 = CrashGuard(store: store)
        launch1.beginEditing(assetID: "photo-1")
        launch1.beginPreviewRender(assetID: "photo-2", digest: "abc")
        launch1.appWillTerminate()
        #expect(store.read() == nil)

        let launch2 = CrashGuard(store: store)
        #expect(!launch2.needsSafeOpen(for: "photo-1"))
        #expect(!launch2.shouldSkipPreview(for: "photo-2", digest: "abc"))
    }

    /// The Mac's ⌘Q: the app is told it will terminate, then the window closes, the
    /// editor closes and starts a save, and the process exits before it finishes.
    @Test func workStartedAfterTerminationBeginsDoesNotTriggerSafeOpen() {
        let store = MemoryCrashGuardStore()
        let launch1 = CrashGuard(store: store)
        launch1.beginEditing(assetID: "photo-1")
        launch1.appWillTerminate()
        launch1.beginSaving(assetID: "photo-1")
        launch1.endEditing(assetID: "photo-1")
        launch1.beginEditing(assetID: "photo-2")
        launch1.beginPreviewRender(assetID: "photo-3", digest: "abc")
        #expect(store.read() == nil)

        let launch2 = CrashGuard(store: store)
        #expect(!launch2.needsSafeOpen(for: "photo-1"))
        #expect(!launch2.needsSafeOpen(for: "photo-2"))
        #expect(!launch2.shouldSkipPreview(for: "photo-3", digest: "abc"))
    }

    @Test func lateEndEditingForPreviousPhotoDoesNotClearCurrentPhoto() {
        let store = MemoryCrashGuardStore()
        let launch1 = CrashGuard(store: store)
        launch1.beginEditing(assetID: "photo-1")
        launch1.beginEditing(assetID: "photo-2")
        launch1.endEditing(assetID: "photo-1")

        let launch2 = CrashGuard(store: store)
        #expect(!launch2.needsSafeOpen(for: "photo-1"))
        #expect(launch2.needsSafeOpen(for: "photo-2"))
    }

    @Test func crashDuringAsyncSaveAfterCloseTriggersSafeOpen() {
        let store = MemoryCrashGuardStore()
        let launch1 = CrashGuard(store: store)
        launch1.beginEditing(assetID: "photo-1")
        // Close starts the async save job first, then clears the open-editor marker.
        launch1.beginSaving(assetID: "photo-1")
        launch1.endEditing(assetID: "photo-1")
        #expect(store.read() != nil, "save marker must stay armed after close")
        // Heavy full-size render crashes before endSaving runs.

        let launch2 = CrashGuard(store: store)
        #expect(launch2.needsSafeOpen(for: "photo-1"))
        #expect(launch2.shouldSkipPreview(for: "photo-1", digest: "any"))
    }

    @Test func backgroundSavePausedByOSDoesNotTriggerSafeOpenButResumedSaveCrashDoes() {
        // Case 1: app backgrounds (RenderAvailability pauses GPU renders), save starts paused,
        // and OS kills the backgrounded app -> not a crash, draft restores normally.
        let bgStore = MemoryCrashGuardStore()
        let launch1 = CrashGuard(store: bgStore)
        launch1.beginEditing(assetID: "photo-1")
        launch1.appDidEnterBackground()
        launch1.beginSaving(assetID: "photo-1")
        #expect(bgStore.read() == nil, "paused background save clears active marker while backgrounded")
        #expect(!CrashGuard(store: bgStore).needsSafeOpen(for: "photo-1"))

        // Case 2: user returns to foreground -> save resumes and marker re-arms -> crash triggers safe open.
        launch1.endEditing(assetID: "photo-1")
        launch1.appWillEnterForeground()
        #expect(bgStore.read() != nil, "returning to foreground re-arms in-flight save marker")
        #expect(CrashGuard(store: bgStore).needsSafeOpen(for: "photo-1"))

        // Case 3: resumed save finishes cleanly -> marker clears.
        let cleanStore = MemoryCrashGuardStore()
        let launch2 = CrashGuard(store: cleanStore)
        launch2.beginEditing(assetID: "photo-1")
        launch2.appDidEnterBackground()
        launch2.beginSaving(assetID: "photo-1")
        launch2.endEditing(assetID: "photo-1")
        launch2.appWillEnterForeground()
        launch2.endSaving(assetID: "photo-1")
        #expect(cleanStore.read() == nil)
        #expect(!CrashGuard(store: cleanStore).needsSafeOpen(for: "photo-1"))
    }

    @Test func concurrentSavesAreRefCounted() {
        let store = MemoryCrashGuardStore()
        let launch1 = CrashGuard(store: store)
        launch1.beginSaving(assetID: "photo-1")
        launch1.beginSaving(assetID: "photo-1")
        launch1.endSaving(assetID: "photo-1")
        #expect(CrashGuard(store: store).needsSafeOpen(for: "photo-1"))

        let store2 = MemoryCrashGuardStore()
        let clean = CrashGuard(store: store2)
        clean.beginSaving(assetID: "photo-1")
        clean.beginSaving(assetID: "photo-1")
        clean.endSaving(assetID: "photo-1")
        clean.endSaving(assetID: "photo-1")
        #expect(!CrashGuard(store: store2).needsSafeOpen(for: "photo-1"))
    }

    // MARK: Preview render guard

    @Test func previewRenderCrashSkipsSameDigestUntilChangedOrCleared() {
        let store = MemoryCrashGuardStore()
        let launch1 = CrashGuard(store: store)
        launch1.beginPreviewRender(assetID: "folder/a.arw", digest: "digest-1")
        // Crash during Exporter.render.

        let launch2 = CrashGuard(store: store)
        #expect(launch2.shouldSkipPreview(for: "folder/a.arw", digest: "digest-1"))
        #expect(!launch2.shouldSkipPreview(for: "folder/a.arw", digest: "digest-2"), "updated sidecar gets a fresh try")
        #expect(!launch2.shouldSkipPreview(for: "folder/b.arw", digest: "digest-1"))

        launch2.clearPreviewCrash(for: "folder/a.arw")
        #expect(!launch2.shouldSkipPreview(for: "folder/a.arw", digest: "digest-1"))
    }

    @Test func concurrentPreviewRendersAreRefCounted() {
        let store = MemoryCrashGuardStore()
        let launch1 = CrashGuard(store: store)
        launch1.beginPreviewRender(assetID: "a.arw", digest: "d1")
        launch1.beginPreviewRender(assetID: "a.arw", digest: "d1")
        launch1.endPreviewRender(assetID: "a.arw", digest: "d1")
        // One render is still active when the process crashes.
        let launch2 = CrashGuard(store: store)
        #expect(launch2.shouldSkipPreview(for: "a.arw", digest: "d1"))

        // When both finish cleanly, no crash is recorded.
        let store2 = MemoryCrashGuardStore()
        let clean = CrashGuard(store: store2)
        clean.beginPreviewRender(assetID: "a.arw", digest: "d1")
        clean.beginPreviewRender(assetID: "a.arw", digest: "d1")
        clean.endPreviewRender(assetID: "a.arw", digest: "d1")
        clean.endPreviewRender(assetID: "a.arw", digest: "d1")
        #expect(!CrashGuard(store: store2).shouldSkipPreview(for: "a.arw", digest: "d1"))
    }

    @Test func crashedEditorAlsoSkipsPreviewUntilResolved() {
        let store = MemoryCrashGuardStore()
        CrashGuard(store: store).beginEditing(assetID: "folder/a.arw")

        let launch2 = CrashGuard(store: store)
        #expect(launch2.shouldSkipPreview(for: "folder/a.arw", digest: "any-digest"))
        launch2.resolveSafeOpen(for: "folder/a.arw")
        #expect(!launch2.shouldSkipPreview(for: "folder/a.arw", digest: "any-digest"))
    }

    @Test func fileStorePersistsAcrossInstancesAndResets() {
        let url = FileManager.default.temporaryDirectory.appending(path: "crash-guard-\(UUID().uuidString)/state.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = FileCrashGuardStore(fileURL: url)

        let launch1 = CrashGuard(store: store)
        launch1.beginEditing(assetID: "photo-file")
        #expect(FileManager.default.fileExists(atPath: url.path))

        let launch2 = CrashGuard(store: FileCrashGuardStore(fileURL: url))
        #expect(launch2.needsSafeOpen(for: "photo-file"))
        launch2.reset()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(!CrashGuard(store: FileCrashGuardStore(fileURL: url)).needsSafeOpen(for: "photo-file"))
    }

    // MARK: Draft baseline & migration

    @Test func draftRestoresWhenBaselineMatchesAndDropsWhenStoredEditChangesOrDeletes() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "drafts-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let drafts = RecipeDrafts(directory: dir)

        var stored1 = Recipe()
        stored1.setScalar(.exposure, 0.5, at: testClock.now())
        var stored2 = Recipe()
        stored2.setScalar(.exposure, -0.5, at: testClock.now())
        var draft = stored1
        draft.setScalar(.contrast, 35, at: testClock.now())

        let base1 = DraftBaseline.of(.ours(stored1))
        let base2 = DraftBaseline.of(.ours(stored2))

        // Saved edit + matching draft restores.
        drafts.save(draft, for: "a", baseline: base1)
        #expect(drafts.load(for: "a", matching: base1)?.params == draft.params)
        #expect(drafts.baseline(for: "a") == base1)

        // Sidecar deleted -> current stored is .none -> draft is dropped and removed from disk.
        #expect(drafts.load(for: "a", matching: .none) == nil)
        #expect(drafts.load(for: "a") == nil, "stale draft file must be deleted")

        // Sidecar edited on another device -> baseline differs -> draft dropped.
        drafts.save(draft, for: "a", baseline: base1)
        #expect(drafts.load(for: "a", matching: base2) == nil)
        #expect(drafts.load(for: "a") == nil)

        // Never-saved edit (baseline .none, stored still .none) still restores.
        var unsaved = Recipe()
        unsaved.setScalar(.vibrance, 25, at: testClock.now())
        drafts.save(unsaved, for: "b", baseline: .none)
        #expect(drafts.load(for: "b", matching: .none)?.params == unsaved.params)

        // If a sidecar appears from another device while a never-saved draft existed, drop the draft.
        #expect(drafts.load(for: "b", matching: base1) == nil)
        #expect(drafts.load(for: "b") == nil)

        // Foreign edit baseline matches while unchanged, drops if reverted.
        let foreignBase = DraftBaseline.of(.foreign("com.apple.photos"))
        drafts.save(unsaved, for: "c", baseline: foreignBase)
        #expect(drafts.load(for: "c", matching: foreignBase)?.params == unsaved.params)
        #expect(drafts.load(for: "c", matching: .none) == nil)
    }

    @Test func legacyV1DraftRemainsReadableAndMigratesInPlace() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "drafts-v1-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let drafts = RecipeDrafts(directory: dir)

        // Write a v1 draft directly (raw RecipeCodec JSON, no envelope).
        var legacy = Recipe()
        legacy.setScalar(.exposure, 1.2, at: testClock.now())
        drafts.save(legacy, for: "legacy-photo", baseline: .none)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        let draftFile = try #require(files.first)
        try RecipeCodec.encode(legacy).write(to: draftFile, options: .atomic)

        // Before migration, baseline is nil, but load(for:) and load(for:matching:) both read it.
        #expect(drafts.baseline(for: "legacy-photo") == nil)
        let currentBase = DraftBaseline.of(.ours(legacy))
        let loaded = drafts.load(for: "legacy-photo", matching: currentBase)
        #expect(loaded?.params == legacy.params)

        // Migrated on disk to v2 tagged with currentBase.
        #expect(drafts.baseline(for: "legacy-photo") == currentBase)
        // Subsequent deletion of sidecar now drops the migrated draft.
        #expect(drafts.load(for: "legacy-photo", matching: .none) == nil)
        #expect(!FileManager.default.fileExists(atPath: draftFile.path))
    }

    // MARK: FilesLibrary preview crash guard

    @Test func filesLibrarySkipsCrashedPreviewRenderAndShowsUneditedThumbnail() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "files-guard-\(UUID().uuidString)", directoryHint: .isDirectory)
        let storage = FileManager.default.temporaryDirectory.appending(path: "files-guard-store-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.removeItem(at: storage)
        }

        let jpeg = try #require(RenderContext.shared.jpegRepresentation(of: solid(0.2, 0.3, 0.2, size: 48), colorSpace: RenderContext.sRGB))
        try jpeg.write(to: dir.appending(path: "a.jpg"))
        var bright = Recipe(decoder: .none)
        bright.setScalar(.exposure, 2, at: testClock.now())
        let sidecarData = try AdjustmentFormat.encode(bright)
        try sidecarData.write(to: dir.appending(path: "a.jpg.lightedit"))

        // Simulate a previous launch that died while rendering a.jpg's edited preview.
        let guardStore = MemoryCrashGuardStore()
        let prevLaunch = CrashGuard(store: guardStore)
        let sidecarDigest = FilesLibrary.digest(sidecarData, bytes: 32)
        prevLaunch.beginPreviewRender(assetID: "loc/a.jpg", digest: sidecarDigest)

        let relaunchedGuard = CrashGuard(store: guardStore)
        let library = FilesLibrary(directory: dir, locationID: "loc", storage: storage, crashGuard: relaunchedGuard)
        let asset = await library.assets(in: .recents)[0]
        #expect(asset.id == "loc/a.jpg")

        let original = try #require(EmbeddedPreview.load(dir.appending(path: "a.jpg"), maxPixelSize: 48))
        let guardedThumb = try #require(await library.thumbnail(for: asset, pixelSize: CGSize(width: 48, height: 48)))
        #expect(abs(pixel(CIImage(cgImage: guardedThumb)).x - pixel(CIImage(cgImage: original)).x) < 0.05,
                "crashed preview must be skipped so the grid shows the unedited thumbnail")

        // When the sidecar changes to a different edit, preview rendering resumes.
        var brighter = Recipe(decoder: .none)
        brighter.setScalar(.exposure, 2.5, at: testClock.now())
        try AdjustmentFormat.encode(brighter).write(to: dir.appending(path: "a.jpg.lightedit"))
        let updatedThumb = try #require(await library.thumbnail(for: asset, pixelSize: CGSize(width: 48, height: 48)))
        #expect(pixel(CIImage(cgImage: updatedThumb)).x > pixel(CIImage(cgImage: original)).x + 0.1,
                "a changed sidecar renders its preview normally")
    }
}
