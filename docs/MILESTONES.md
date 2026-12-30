# Milestones

Work top to bottom. Each task has acceptance criteria; check the box and add a one-line note when it's done. Each milestone ends in a gate, which is a go/no-go before starting the next.

Spikes live in `Spikes/` and write their findings to `docs/spikes/<slug>.md`. They answer questions; they don't ship code to `App/`.

## M0 — Scaffold and spikes

- [x] **M0.1 Scaffold.** Create the XcodeGen `project.yml` with one SwiftUI multiplatform app target (iOS, iPadOS, macOS 27), the `Packages/EditorCore` Swift package, and `scripts/build.sh` + `scripts/test.sh`.
  - Accept: it builds for iOS and macOS, and `swift test` passes with a placeholder test.
  - Done 2026-10-17: `project.yml`, `Packages/EditorCore`, `scripts/build.sh` and `scripts/test.sh`. Builds for macOS, the iOS simulator and iOS devices (unsigned).
- [ ] **M0.2 Spike: RAW 9 decode.** Load an A7R V ARW, an X-T5 RAF and a ProRAW DNG from Photos. Log `supportedDecoderVersions`, then time decodes at preview size (2560 px long edge) and full size, with peak memory, on all three devices.
  - Accept: `docs/spikes/raw9-decode.md` has a table of camera × device × size → time and memory, plus a recommended preview size.
  - Partial: Mac numbers and support confirmed in `docs/spikes/raw9-decode.md` (A7R V and X-T5 both support RAW 9; preview size 2560 px). Device numbers are still to measure. The simulator ignores `scaleFactor`.
  - Answered 2026-12-29 (`docs/spikes/proraw-headroom.md`): is ProRAW's plain decode the same per-channel roll-off of its extended-range decode as Sony's and Fujifilm's (`HighlightHeadroom`)? No. With RAW 8 and 9, ProRAW's plain decode includes a local tone map that no per-pixel curve reproduces, and iPhone Bayer DNGs' roll-offs differ per photo. Apple's RAWs keep the plain decode.
- [ ] **M0.3 Spike: live grading latency.** Decode once to a cached RGBA16F image. Drive exposure, a tone curve and a color cube through Core Image into an EDR `MTKView` from a slider. Measure frame time with signposts on the M1 iPad Pro.
  - Accept: p50 and p95 frame times are recorded, with a go/no-go against the one-frame budget. If it's a no-go, name the slow stage and a fix.
  - Partial: 3.0 ms per 2560 px frame on an M4 Pro Mac, so a go there (`docs/spikes/live-grading.md`). The M1 iPad Pro number is still needed.
- [ ] **M0.4 Spike: Photos round trip.** Write an edit through `PHContentEditingOutput` with a JSON recipe as adjustment data on the iPhone. Confirm it reopens on the iPad and Mac after iCloud sync, and that Revert in Photos works. Find the practical `PHAdjustmentData` size limit.
  - Accept: `docs/spikes/photos-roundtrip.md` with results and the size limit.
  - Partial: the single-device round trip works in the simulator, and recipes are under 4 KB (`docs/spikes/photos-roundtrip.md`). Cross-device iCloud sync and Revert in Photos still need real devices.
- [x] **M0.5 Spike: where white balance lives.** Measure whether changing `CIRAWFilter` temperature/tint triggers full re-decode cost, and compare it to WB in the grade stage on linear data.
  - Accept: a decision, recorded in the DESIGN.md Decisions log.
  - Done: the grade stage (`docs/spikes/white-balance.md`, Decisions log).

**Gate:** decode cost and slider latency are understood, and an edit round-trips between devices through Photos.

## M1 — Single-photo editor

- [x] **M1.1 Recipe model.** Implement `Recipe`, `ParamKey`, `ParamValue`, paste groups, a JSON codec, a schema version and the migration hook.
  - Accept: unit tests for round-trip encode/decode, defaults, and decoding a v1 fixture.
  - Done: `Recipe/`, with tests in `RecipeTests` (round trip, defaults, the v1 fixture, newer-schema rejection, migration hook).
- [x] **M1.2 Render pipeline.** Build `RawDecoder` (actor), `DecodeCache` (memory + disk LRU), `GradeGraph` (recipe → CIImage graph) and `PreviewRenderer` (EDR `MTKView`), with stale-render cancellation and signposts throughout.
  - Accept: a slider drag never queues more than one pending render, and the M0.3 latency target holds.
  - Done: `RawDecoder`, `DecodeCache`, `GradeGraph`, `PreviewRenderer` (at most one frame in flight), with signposts. Latency on M1 is unmeasured.
- [x] **M1.3 JobCenter and job tray.** An observable job model (progress, cancel, label) with the tray UI from UI-SPEC.
  - Accept: decode, re-decode and export all appear in the tray and can be cancelled.
  - Done: decode, re-decode, iCloud download, save, export, import and bulk jobs all show in the tray with cancel.
- [x] **M1.4 Library browser.** A PhotoKit grid filtered to RAW assets, with albums and Recents. Tapping a photo opens the editor. No culling features.
  - Accept: smooth scrolling on the iPad with a large library, and thumbnails from PhotoKit's caching image manager.
  - Done: RAW, All Photos, Favorites, Recently Edited and user albums, with lazy `AssetList` and `PHCachingImageManager` thumbnails. Not yet tried on a large library.
- [x] **M1.5 Custom kernels.** The HSL mixer (8 hues) and three-way color wheels as Metal Core Image kernels.
  - Accept: unit tests on synthetic images show the expected hue, saturation and luminance shifts with no banding.
  - Done: Oklab HSL mixer and color wheels, with tests for hue, saturation and luminance shifts, neutrals, and a banding check.
- [x] **M1.6 iPhone editor UI.** Tabs for Light, Color, Grade, Detail and Presets per UI-SPEC, plus compare (before/after), undo/redo and the embedded-preview-first open.
  - Accept: matches UI-SPEC, and every control writes to the recipe.
  - Done and driven in the iPhone 18 Pro simulator: tabs, compare, undo/redo, embedded-preview-first open.
- [x] **M1.7 iPad and Mac editor UI.** Inspector layout, filmstrip, view bar (Fit, 100%, clipping, split before/after), history list with snapshots, and Mac keyboard shortcuts.
  - Accept: matches UI-SPEC on both platforms.
  - Done: inspector, filmstrip, view bar (Fit/100%/clipping/split), history with snapshots, Mac sidebar and keyboard shortcuts. The iPad was checked in the simulator; on the Mac only the layout and rendering were checked, with a folder library.
- [x] **M1.8 Remaining tools.** Tone curve, vignette, and crop/straighten with aspect presets.
  - Accept: each is in the recipe, rendered, and covered by tests.
  - Done: tone curve editor, vignette, and crop/straighten with aspect presets, all tested.
- [x] **M1.9 Save to Photos.** Save as adjustment data, reopen from Photos, and detect foreign edits.
  - Accept: the M0.4 round trip works from the real app.
  - Done: saves on leaving the photo or the app; reopens from adjustment data; foreign edits are detected (`adjustmentFormatIdentifier`) with a notice.
- [x] **M1.10 Export.** HEIC/JPEG at chosen sizes through the share sheet, as a background job.
  - Accept: a full-res export matches the preview's color.
  - Done: HEIC/JPEG at full, 4096, 2048 or 1080 px; Share, or Save to Photos as a new photo. Uses the same graph as the preview.
- [ ] **M1.11 Performance tests.** XCTest performance tests for decode, grade and export, with recorded device baselines.
  - Accept: a regression beyond the threshold fails the test.
  - Partial: `PerformanceTests` cover decode, grade and export. Device baselines still need recording in Xcode. `PerformanceBudgetTests` add coarse Mac budgets as a regression guard in `scripts/test-all.sh`; they don't replace device baselines.

**Gate:** it replaces Photomator for single-photo editing at home.

## M2 — Copy/paste, bulk edit, presets

- [x] **M2.1 Copy/paste.** Copy edits, then paste through a group sheet. Everything but Crop is ticked by default (changed from "Detail and Crop off" at the user's request).
  - Accept: tests for paste-group filtering.
  - Done: in the editor and on library selections, with `PasteTests`.
- [x] **M2.2 Bulk edit.** Multi-select in the library, paste to N photos, and the "Set values" vs "Adjust by (+/−)" modes. Runs through JobCenter, rendering thumbnails first.
  - Accept: pasting to 50 photos never blocks the UI.
  - Done: paste, Set/Adjust sliders, presets and reset across a selection via `BulkEditor` (thumbnails first, batched commits, cancellable), tested on 12 photos. The 50-photo run on a device is untested.
- [x] **M2.3 Match previous.**
  - Accept: one action applies the previous photo's recipe.
  - Done: in the editor's More menu and the Mac Photo menu.
- [x] **M2.4 Presets.** Save, apply and adjust the amount of native JSON presets. Add a .cube import, parser and tests. Preset tiles render live from the current photo.
  - Accept: the parser handles common .cube sizes, and preset thumbnails render asynchronously.
  - Done: built-in and saved JSON presets with Amount, .cube import into the Film LUT picker or as a preset, and live tiles. Parser tested at sizes 2 to 65 and with DOMAIN rescaling.
- [x] **M2.5 XMP import.** Best-effort mapping from `crs:` parameters, with the mapping table documented in DESIGN.md.
  - Accept: tests on sample XMP files, and unmapped parameters are reported to the user.
  - Done: mapping table in DESIGN.md, `XMPImporterTests`, and unmapped settings are reported in the import alert.
- [ ] **M2.6 Photos editing extension.** On the Mac first; on iOS if it's worthwhile.
  - Accept: you can edit from inside Photos, with the same recipe format.
  - iOS and iPadOS (2026-11-22): instead of an editing extension, the share sheet's "LightEditor" opens the photo in the app's editor (docs/spikes/open-from-photos.md). The Mac is still open.
  - Spike question: does a Shortcuts share-sheet shortcut pass a Photos selection to an App Intent's `PHAsset` parameter (new in OS 27)? That would identify the asset exactly.
  - Spike question: on a device, how long does Photos' "Preparing…" take when sharing a 61 MP RAW that's only in iCloud?

**Gate:** day-to-day editing, including batches, is faster than with the current tools.

- [x] **M2.7 Editing refinements** (requested 2026-10-17).
  - Done:
    - Nitro-style fine sliders and darktable-style fine color wheels;
    - double-tap reset; press and hold to see the photo without a setting;
    - draggable before/after split;
    - 65:24 (XPan) and custom crop ratios; vertical and horizontal perspective;
    - HSL by-property view;
    - Clarity, Texture, Dehaze, Grain and a Global grading wheel; Auto tone;
    - Fujifilm film-simulation presets, plus a "Shot as …" banner from RAF metadata.
  - Tests: `NewControlTests` (presence, grain, perspective, global wheel, auto tone, film-simulation codes, fine-adjust math). Drag gestures were checked in the simulators.
- [ ] **M2.8 Match camera JPEG** (requested 2026-11-29). One button fits the tone and color sliders to the camera's own JPEG embedded in the RAW, so an edit starts from what the camera showed: its look or film simulation, the photographer's recipe, and per-shot choices like auto DRO or a DR mode.
  - Accept: a fixture's match beats its built-in look against the camera JPEG; the fit is a cancellable job that never blocks sliders; the result is a preset with Amount and undo.
  - Done: `CameraMatch` (coordinate descent on block ΔE2000, starting from the camera's look), `CameraMatchTests`, and "Match camera JPEG" on the Presets tab. On the four fixture RAWs it lands at block ΔE2000 1.1–1.6 in 1.2–2.3 s on an M4 Pro (the X-T5 Nostalgic Neg. shot goes from 17.0 to 1.5).
  - Still open: timing on the iPhone 16 Pro; remote photos (the phone has the file, so it would send the camera JPEG or run the fit); a per-photo "Match camera JPEG" bulk action; reading Fujifilm's recipe settings (grain, Color Chrome, clarity) from the RAF maker notes for what the small JPEG can't show.

- [x] **Bloom and halation** (requested 2026-12-28). Effects gets Bloom (Amount, Size, Threshold), the glow of a diffusion filter or soft lens, and Halation (Amount, Size), film's red-orange halo around bright light. See `docs/spikes/halation-bloom.md`.
  - Done: `Glow` (expanded highlights, energy-conserving bloom, fitted halation fall-off, a pyramid of separately rendered levels), with `GlowTests`, a `bloom-halation` render golden, the `glowFrame` performance budget and `GlowCheckTests` pictures. Tour: `FeatureTourTests.testBloomAndHalation`.
  - Still open: timing on the M1 iPad Pro and iPhone 16 Pro; whether a Hue control for halation is wanted.

## M3 — Masking and AI

Masks are stored as recipes, never bitmaps: shapes, brush strokes as vector paths, and AI masks as "model + seeds". Each device regenerates them, so adjustment data stays small. Apple APIs come first, so OS 27 Vision covers the AI masks (see DESIGN.md).

- [x] **M3.1 Mask model.** `MaskLayer` with components (add, subtract, intersect, invert) and local adjustments, stored as `mask.<id>` recipe parameters, plus a Masks paste group.
  - Accept: codec, paste and preset tests; old recipes still decode.
  - Done: `Recipe/Mask.swift`, with `MaskModelTests`.
- [x] **M3.2 Mask rendering.** Linear and radial gradients, brush strokes, luminance range and color range, combined and blended with local adjustments in the grade graph.
  - Accept: tests show each shape affects only its area, and previews match exports.
  - Done: `MaskRenderer`, with `MaskRenderTests`.
- [x] **M3.3 AI masks.** Subject (foreground instances), people, background, sky, and tap-to-select object (iterative segmentation), computed with Vision on the cached decode and cached per photo.
  - Accept: tests on real photos on the Mac; masks regenerate after a recipe round trip; the job tray shows model downloads and slow masks.
  - Done: `AIMaskStore`, `VisionMaskTests` and `docs/spikes/ai-masks.md`. Vision models don't run in the iOS simulator (no Neural Engine), so device timings are still to measure.
- [x] **M3.4 Masks UI.** A Masks tab with the mask list, add menu, components, local sliders and a mask overlay. On-canvas handles for gradients, brush painting with size, feather and erase, and tap-to-select.
  - Accept: driven in the iPhone and iPad simulators.
  - Done: radial, linear, brush and the mask sliders were driven in the simulators, and masks survive a save to Photos and reopen. AI masks there show Vision's simulator error.
- [x] **M3.5 Adaptive presets.** Presets that carry AI masks, e.g. "Sky: deepen blue", which regenerate on each photo.
  - Done: five built-ins (Sky: deep blue, Sky: sunset glow, Subject: pop, Background: soften, People: warm skin) in their own Presets section. Saved presets can include the Masks group.
- [x] **M3.6 Retouch.** Spot heal and AI object removal. Check Apple's public APIs first, then an open inpainting model in Core ML (ask before adding a model).
  - Done:
    - OS 27 has no public inpainting API, so the app uses LaMa (big-lama, Apache-2.0), converted with `scripts/fetch-models.sh`. It takes about 0.12 s per 512 px fill on the M4 Pro's Neural Engine.
    - Remove, Heal and Clone spots are recipes, applied before grading.
    - Heal and Clone pick a source automatically by ring matching, and the source can be dragged.
    - Driven on the iPad simulator. Remove gives clean results.
  - Known: Heal on narrow, busy areas can still pick a poor source; drag it. Remove is the default for that reason.
- [x] **M3.7 Higher-quality removal.** LaMa runs at up to 1024 px on a crop of the full-resolution original (a two-function Core ML package: "full" 1024, "fast" 512, shared weights), so removals up to about 400 px across fill at native resolution. Each spot records its engine.
- [x] **M3.9 LaMa + diffusion.** Remove can run LaMa, then Stable Diffusion 1.5 inpainting at strength 0.6, with "Try another" for a new variation. See `docs/spikes/diffusion-inpaint.md`.
  - Done: models converted by `scripts/fetch-models.sh` (about 850 MB), our own DPM-Solver++ sampler with tests, a real-model test.
  - Next: device timing and memory on iPhone 16 Pro and M1 iPad Pro, and whether the Neural Engine is safe for these models.
- [x] **M3.8 Auto straighten.** The camera's level (Fujifilm maker note) for upright landscape frames, else Vision's horizon detection, else the pasted angle. Pasting re-detects per photo.
  - Spike question: does Sony record a roll angle anywhere ExifTool can't see? The A7R V files tested only carry coarse orientation.
  - Spike question: the X-T5 recorded 1.0° where Vision found 0.5°. Is Fuji's roll rounded to whole degrees? Check more RAFs.
  - Spike question: does the RAW 9 decoder's noise reduction use a learned model? It isn't documented as AI denoise; compare against an ML denoiser before building one.

- [x] **Border and watermark** (user request). A Finish tab: border width, extra bottom, color and canvas padding, and a watermark (typed text, or a PNG/JPEG/HEIC/PDF/SVG logo; nothing by default) with position, color, size, opacity and margin, as per-photo output settings rendered after crop: in the preview, exports and shares, not the image saved to Photos, not in presets, copied and pasted as their own group (see the DESIGN decisions of 2026-11-26).
  - Done: `Finishing`, `FinishingRenderer`, recipe schema 2, with `FinishingTests` (codec, migration, paste groups, presets, layout, rendering). Preview and a JPEG export checked in the iPhone simulator.

## M4 — Remote editing (replaces sync)

See "Remote editing" in DESIGN.md. Edit the iPhone's photos from the iPad over peer-to-peer Wi-Fi, with the heavy work on the phone.

- [x] **M4.1 Link.** Bonjour discovery, TCP with peer-to-peer Wi-Fi, a six-digit code shown on both devices, approval on both, then encrypted request/response.
  - Done: `Remote/PeerLink.swift` and friends. Tests cover the code, a device in the middle, replays, a loopback round trip, decline and remote errors.
- [x] **M4.2 Remote library.** The iPad's library, decoder, AI masks, Remove fills, saves, exports and bulk edits go through the phone.
  - Done: `RemoteHost` and `RemoteLibrary`, with an end-to-end loopback test (bit-exact decode, save lands in the phone's library).
- [x] **M4.3 UI.** Devices sheet (share toggle, nearby devices), the approval sheet with the code, and a banner while connected.
  - Done: driven on an iPhone and an iPad simulator. Connect, approve on both, browse, open a RAF (decoded on the phone), Auto, save back through the phone, disconnect.
- [x] **M4.4 Reconnection.** The phone can lock or switch apps: trusted devices reconnect silently, a heartbeat detects a frozen phone, the iPad keeps editing offline and saves through a disk outbox, and the phone runs each request once.
  - Done: tests for a drop mid-save (saved once, edit kept, photo reopens offline), the outbox across restarts, and a frozen peer. In the simulators: killed the phone app mid-session, reset a photo on the iPad offline (save queued), relaunched the phone, and the iPad reconnected and saved with no prompts; relaunching both apps restores the session.
- [ ] **M4.5 Real devices.** iPhone 16 Pro sharing, M1 iPad Pro editing, no Wi-Fi network.
  - Accept: connects without a router; opening a 61 MP ARW takes under about 5 s; sliders are as fast as local; saves land in the phone's Photos; locking the phone or switching apps mid-edit loses nothing, and the iPad reconnects within a few seconds of unlocking.

- [x] **Spike: Sony WB shift.** Done 2026-11-01 with `Fixtures/DSC06383.ARW` (FL, A+1.5): the shift is already in the as-shot white balance, so `SonyLooks.cameraPreset` doesn't add it (see the DESIGN decision).

## M5 — RAWs in Files

See "Files and folders" in DESIGN.md. Edit RAWs in any folder in Files, in place, with a sidecar next to each, on iPhone, iPad and Mac alike, and send them to Photos as edited copies or editable RAWs.

- [ ] **M5.0 Spikes.** Write up the answers in `docs/spikes/files-library.md`.
  - [x] Does `PHContentEditingOutput(placeholderForCreatedAsset:)` work for a new RAW asset (and a RAW+JPEG pair) in one change request, and does LightEditor reopen the edit from Photos? Yes, in the iOS 27 simulator, for both.
  - Does a bookmark to an SD card or USB drive on iPadOS still resolve after unplugging and plugging back in? Is a camera's card writable? (Read-only folders aren't supported for now; their saves fail with a message.)
  - Do coordinated sidecar writes work on Dropbox and SMB, and do `NSFilePresenter` updates arrive?
  - Mac: does `NSIsRelatedItemType` let the sandboxed app create a sidecar that doesn't exist yet, next to a file opened from Finder?
- [x] **M5.1 Files library.** `FilesLibrary`: visible `<file name>.lightedit` sidecars (the Photos adjustment-data bytes), ids that include the location, RAW+JPEG pairs as one photo, subfolders as albums, coordinated reads and writes (a cloud placeholder downloads on open), and iCloud conflict versions merged by per-parameter timestamps (`Recipe.merging`).
  - Done: `Library/FilesLibrary.swift`, with `FilesLibraryTests` (12 tests: byte-identical sidecars and nothing else in the folder, small previews, previews of edits made elsewhere, pairs, subfolders, ids, a read-only folder refusing the save, revert, import without replacing, conflict merge, 5,000 files listed in under a second). `PhotoLibrary.savedImageOptions` lets a folder save a 1024 px preview instead of a full-size render. `FolderLibrary` stays as the tests' Photos stand-in.
  - Not yet: download progress for placeholders (shown as indeterminate for now), and the cloud badge on grid tiles (M5.2). Conflict resolution runs only on a real iCloud conflict, so it's tested through `merge` alone.
- [x] **M5.2 Locations.** `LocationStore` (security-scoped bookmarks, refreshed when stale), Add Folder, Remove, unavailable locations, and the Folders section in the library picker or sidebar on all three platforms.
  - Accept: driven on the iPhone and iPad simulators (a folder in On My iPhone) and the Mac. Edit, copy/paste, bulk edit and presets work on a folder photo; relaunching keeps the location and its edits.
  - Done: `LocationStore` (with tests), `AppModel` locations, `LibraryChoices` in the album menu and the Mac sidebar, "Edit RAWs in a Folder…" on the first-run screen. `JourneyTests.testEditInAFolderAndSendToPhotos` drives a folder on the iPhone SE and iPad mini simulators (`-FilesFolder`, Debug). Not yet: the system folder picker driven by hand, the cloud badge, and relaunch with a bookmark on a device.
- [x] **M5.3 Export edited copies.** Export to Photos (add-only access), to a folder, or to the share sheet, for one photo or a selection, as one job. This works from Photos libraries too.
  - Accept: a 20-photo selection exports with progress and cancel; no RAW or sidecar leaves the app; the Photos permission prompt asks only to add.
  - Done: `BulkExporter.export` (with tests), the selection bar's Export sheet (Save to Photos, Save to a Folder…, Export to Share…), and Save to Files… in the editor's export sheet. `PhotoKitLibrary.addPhoto` asks only for add access. Not yet: a 20-photo run on a device, and how the add-only prompt reads there.
- [x] **M5.4 Add to Photos, editable.** The RAW (or the RAW+JPEG pair) as a new asset, with our edit as adjustment data, in one change, for one photo or a selection.
  - Accept: the new asset shows the edit in Photos, reopens with the full recipe in LightEditor (masks included), and Revert in Photos returns to the RAW.
  - Done: `EditablePhotoImport`, `BulkExporter.addEditable` (with a test), in the editor's and the selection's export sheets. The spike confirmed the asset is edited and reopens with the same recipe. Not yet checked: Revert in the Photos app itself.
- [ ] **M5.5 Opening single files.** Mac: Finder Open With opens a file that isn't in Photos in place, with its sidecar as a related item; files Photos hands over still open the library photo. iOS: "Open in LightEditor" from Files asks for the photo's folder and opens it as a location, since iOS grants only the file.
- [ ] **M5.6 Lightroom sidecars.** A photo with no `.lightedit` but a Lightroom `.xmp` opens with `XMPImporter`'s mapping as its starting edit, and a toast lists what was skipped.
- [ ] **M5.7 Smaller masks.** Round brush points (and other mask coordinates) to 5 decimals when encoding, so recipes stored in Photos and in sidecars get smaller. Old recipes decode unchanged.
  - Accept: `StoredEditsTests` pass; the 3-mask fixture's encoded size drops from about 36 KB to about 15 KB; previews and exports match within the render goldens' tolerance.
- [ ] **M5.8 Remote folders.** While sharing, the phone lists its locations alongside Photos, and the iPad can open and edit them through `RemoteHost`.

- [x] **Editing feedback, 2026-12-28** (user request). Copy that always works and says why it can't, a paste sheet built from one edit taxonomy (group → tool → parameter, so new effects join it), Crop opening on Original everywhere, Crop and Retouch in the iPad and Mac inspector, a filmstrip that can be hidden, straighten by line with a loupe, crash recovery that can leave out the last steps, and photos that show at once when opened from the filmstrip (see the DESIGN decisions of 2026-12-28).
  - Done: `EditTool` with `EditToolTests`, `LevelLine` with `LevelLineTests`, `DraftHistory` with `DraftHistoryTests`, `PreviewCache` with `PreviewCacheTests`; `InterruptionTests.testRestoringAfterACrashCanLeaveOutTheLastStep`; demo tours in `FeatureTourTests`.
  - Not yet: how much sooner a photo shows on the M1 iPad, which only a device can say.

## M6 — Immich library (issue #11, contributor)

- [ ] **M6.1 Immich library.** A self-hosted Immich server (3.2.0 or later) the user adds in Settings becomes a library next to Photos and folders, on iPhone, iPad and Mac. The design, endpoints and review checklist are in `docs/spikes/immich-library.md`.
  - Accept: browse albums and favorites in the same grid as the other libraries; open originals through `OriginalsCache` and the job tray; save and revert edits in the photo's Immich metadata (the same bytes as Photos and sidecars, covered by `StoredEditsTests`); export an edited copy stacked with the original. Clear messages for an old server, a missing key permission or an offline server. Tests against recorded 3.2 and 4.0 responses, and every item in the spike's review checklist.
  - Ship with the privacy policy updated: the app connects only to your own devices and to a server you add.

## M7 — Optional cloud inpainting (idea; try first)

- [ ] **M7.0 Spike: cloud inpainting.** Run `Spikes/CloudInpaint/trial.py` with a Gemini key, then add Recraft, fal and Ideogram, against LaMa + diffusion on the fixtures. Get answers on Google's, fal's and Ideogram's terms, and on how big a stored patch can be in each library. The list is under "Still to try" in `docs/spikes/cloud-inpaint.md`. A result is stored in the edit (decided, `docs/INTEGRATIONS.md`).
