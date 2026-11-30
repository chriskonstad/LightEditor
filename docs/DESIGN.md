# LightEditor — Design

## Goals and non-goals

This is a subscription-free, Lightroom-style RAW editor for hobbyists editing on vacation: shoot RAW, make quick color-focused edits, and get photos to people fast. It is personal first and possibly open source later.

**Goals**

- RAW 9 decoding wherever it is supported. Denoise and detail come from Apple's engine, not ours.
- Responsive editing: sliders never block, and every slow job shows visible progress.
- Lightroom-style single-photo editing focused on color grading.
- Copy/paste edits and bulk editing across a selection, like Photomator.
- Presets, including .cube LUTs.
- Apple Photos is the library: the original RAW plus a non-destructive edit recipe, synced by iCloud Photos.
- Next (M5): RAWs that live in Files (iCloud Drive, On My iPhone, an SD card, a share) are edited in place, with the recipe in a sidecar next to each file, and can go to Photos as an edited copy or as an editable RAW.
- Next (M3): masking and AI. Local adjustments through gradient, brush, luminance and color masks, and AI subject, sky, people and object masks.
- Later (M4): seamless editing across iPhone, iPad and Mac, including on bad hotel Wi-Fi.

**Non-goals**

- Culling. A separate culling app handles triage.
- Pro features like tethering, a catalog or database of our own, or print modules. Folders in Files are browsed in place; their only state is the sidecars next to the photos.
- OS versions before 27.

## Principles

Use Apple APIs first, open source and open models second, and custom code only for the gaps. Run everything on-device and target the newest OS APIs. Performance overrides all of that: if an Apple API is too slow in a hot path, replace it and record why in the Decisions log.

| Component | Layer | Choice |
| --- | --- | --- |
| RAW decode, denoise, detail | Apple | `CIRAWFilter`, RAW 9 |
| Grading (WB, tone, HSL, LUT) | Apple + custom | Core Image built-ins fused into one GPU pass; custom Metal kernels only where no built-in fits (HSL mixer, color wheels) |
| Display, HDR | Apple | `MTKView` + Core Image extended range |
| Library, edit storage | Apple | PhotoKit, `PHAdjustmentData` |
| Local index | Open source | GRDB (SQLite) |
| Remote editing (M4) | Apple | Network.framework over peer-to-peer Wi-Fi, Bonjour, CryptoKit |
| Subject and person masks (M3) | Apple | Vision `GenerateForegroundInstanceMaskRequest`, `GeneratePersonInstanceMaskRequest` |
| Tap-to-mask (M3) | Apple | Vision `GenerateIterativeSegmentationRequest` (new in OS 27; point, box or scribble seeds) |
| Sky masks (M3) | Apple, then open model | Iterative segmentation seeded from the top of the frame; a dedicated sky model only if that falls short |
| Retouch, object removal (M3) | Open model | Inpainting model in Core ML (e.g. LaMa); first check whether Apple exposes anything public |
| .cube LUTs | Custom (small) | Parser feeding a Core Image color cube |
| Lightroom XMP import | Custom | Best-effort parameter mapping |

**Performance budgets** (proposed; the M0 spikes set the real numbers)

- Slider drag to updated preview within one display frame, at preview size.
- Opening a photo shows the embedded preview instantly, then swaps to the RAW 9 render once it's decoded.
- Nothing heavy on the main thread. Every job is cancellable and shows progress.
- The M1 iPad Pro is the floor. Every pipeline stage has signposts, and performance tests fail the build on regression.

## Platforms and targets

The app is one native SwiftUI multiplatform target (not Catalyst) with a minimum of iOS, iPadOS and macOS 27, because RAW 9 requires OS 27 ([Apple forums](https://developer.apple.com/forums/thread/843445)).

| Device | Supports OS 27 | Role |
| --- | --- | --- |
| iPhone 16 Pro (upgrading soon) | Yes | Editing on the go; primary importer when traveling |
| M1 iPad Pro | Yes ([iPadOS 27 list](https://tidbits.com/2026/07/20/the-real-system-requirements-for-os-27/)) | Main editing surface on trips; performance floor |
| M1 MacBook Pro | Yes | Home editing; Photos editing extension |

Cameras in scope are the Sony A7R V, the Fujifilm X-T5 and iPhone ProRAW.

## Render pipeline

Decode each RAW once with RAW 9, cache the result, and run all grading on the cache. RAW 9 is opt-in because it [costs performance](https://developer.apple.com/forums/thread/834485). It only changes demosaic and noise reduction, though, so it never needs to sit in the slider loop.

1. **Decode (slow, cached).** `CIRAWFilter` with `decoderVersion = .version9` when `supportedDecoderVersions` includes it, otherwise the best available. Outputs scene-linear, wide-gamut RGBA16F at preview and full sizes.
2. **Cache.** Keep the decoded intermediate in memory and on disk, keyed by photo ID + RAW-stage parameters (NR, detail, sharpening). Evict by LRU.
3. **Grade (fast, live).** Core Image built-ins on the cache, fused into one GPU pass, plus custom Metal kernels only where no built-in fits. Covers white balance, exposure, tone curve, HSL, color wheels, LUT and vignette. Target 60 fps on M1.
4. **Display.** `MTKView` in extended range, so HDR headroom is preserved.
5. **Export.** Full-res render in the background, HEIC or JPEG, through the same graph.

**Responsiveness rules** (the explicit fix for Nitro):

- Changing a RAW-stage slider shows the old decode instantly, re-decodes in the background, and swaps when ready.
- Every background job (decode, export, bulk apply) appears in a visible job tray with progress and cancel.
- Stale renders are cancelled, never queued. Only the latest slider value renders.
- Bulk edits render thumbnails first and full previews lazily.

White balance lives in the grade stage (decided in spike M0.5, `docs/spikes/white-balance.md`). `CITemperatureAndTint` maps the chosen white point onto the decoder's as-shot one, on the cached linear decode.

**Implementation notes**

- Custom kernels (tone, HSL mixer, color wheels, vignette, clipping) are Metal source strings compiled at runtime with `CIKernel.kernels(withMetalString:)`. They live in `EditorCore`, so `swift test` covers them, and each kernel is compiled from its own source (see the M0.3 spike for why).
- The HSL mixer and the color wheels work in Oklab/OkLCh. The tone operator (contrast, highlights, shadows, whites, blacks) is global, on luminance in a gamma-2.2 domain, and scales RGB by the luminance ratio. It is not a local (Lightroom-style) operator yet.
- Grade order: white balance → exposure and tone → presence (clarity, texture, dehaze) → tone curve (`CIColorCurves`, display-referred, in Display P3) → vibrance and saturation (built-ins) → HSL → color wheels → LUT (`CIColorCubeWithColorSpace` in sRGB, mixed by amount with `CIMix`) → perspective, straighten and crop → post-crop vignette → grain → finishing (watermark on the photo, then border and canvas; `FinishingRenderer`, skipped while the crop tool, masks or retouch show the original frame).
- The decode cache stores the preview decode (2560 px long edge) as an IOSurface-backed RGBA16F `CVPixelBuffer`, in memory and on disk. The disk key includes a format version, so decoder changes invalidate old entries.
- The preview grades only the pixels it shows. At Fit it grades the smallest of 256, 640 and 1280 px proxies of the decode (or the decode itself) that's still sharp on screen; while a slider drags or the photo pinches, it drops one size if full-quality frames take more than 16 ms, and the sharp frame follows 200 ms after the motion stops. Zoomed in past the decode, `TileCache` decodes 1024 px tiles of the original (half or full resolution) for the visible area only, nearest the middle first, and draws them over the enlarged decode, so the photo shows at once and sharpens as tiles arrive. For big sources (the 2560 px decode, or tiles), clarity's and dehaze's wide blurs come from a smaller copy, enlarged (`GradeInputs.presenceGuide`); texture's blur stays at full resolution. The histogram grades the 256 px proxy. Core Image encodes each frame on a background queue. A spinner by the title shows "Refining preview" or "Loading detail"; full-size saves and exports stay in the job tray.

## Edit model

An edit is a small, versioned recipe: a flat map of parameter name to value, plus a pinned decoder version. Rendering is a pure function of (original RAW, recipe), so every device produces the same image.

An edit has two parts:

- **The look** is the recipe proper: everything that changes how the photo itself looks. Presets carry it, and the image saved to Photos shows it (`Recipe.look`).
- **Output settings** (border, canvas and watermark) frame the photo for exports and shares. They're stored as a separate `output` block next to the look's `params`, never in presets, and never drawn into the image saved to Photos. They copy and paste as their own group ("Border and watermark") for batch edits.

In memory both live in one `Recipe` value, so they share one undo history, one draft and the same per-parameter merge. The preview and exports render the whole edit; the Photos copy renders `look`. Readers that predate the output block ignore it, so it needed no schema version.

### Recipe sketch

```swift
struct Recipe: Codable, Sendable, Equatable {
    var schemaVersion: Int = 1
    var photoID: PhotoID               // SHA-256 of the original RAW bytes
    var decoder: DecoderPin            // e.g. RAW 9; pinned so renders match across devices and OS updates
    var params: [ParamKey: ParamValue] // flat map; absent key = default
    var stamps: [ParamKey: HLCStamp]   // per-parameter last-modified; unused until M3 merge, but always written
    // Output settings (finish.*) are encoded as {"output": {"params": …, "stamps": …}}, beside params.
}

enum ParamValue: Codable, Sendable, Equatable {
    case scalar(Double)
    case point(x: Double, y: Double)   // color wheel offsets
    case curve([CurvePoint])
    case lut(LUTRef, amount: Double)   // LUTRef = content hash of the .cube file
    case crop(rect: NormalizedRect, angle: Double, aspect: AspectRatio?)
    case color(SRGBColor), aspect(AspectRatio), watermark(Watermark)  // output settings only
}
```

### Parameters by paste group (D0)

| Paste group | Parameters | Default in paste sheet | Stage |
| --- | --- | --- | --- |
| White balance | temperature, tint | On | Grade |
| Light | exposure, contrast, highlights, shadows, whites, blacks, clarity, texture, dehaze, tone curve | On | Grade |
| Color | vibrance, saturation, HSL mixer (8 hues × hue/sat/lum) | On | Grade |
| Grade | shadows/midtones/highlights/global wheels (hue, sat, lum), blending, balance | On | Grade |
| Film LUT | LUT ref, amount | On | Grade |
| Effects | vignette amount, midpoint, grain amount, grain size | On | Grade |
| Detail | noise reduction, color noise, sharpness, detail | On (re-decodes, slower) | RAW decode |
| Crop | rect, angle, aspect, vertical and horizontal perspective | Off (per photo) | Grade |
| Border and watermark (output settings, not the look) | border width, extra bottom, color, canvas aspect; watermark (text or logo, position, color), size, opacity, margin | Off | Finishing (after crop): preview, exports and shares, not the Photos copy |

### Behaviors

- **Copy/paste.** Copy puts the recipe on the clipboard. Paste opens a sheet listing the paste groups, with everything but Crop ticked; untick what you don't want.
- **Bulk edit.** Select many photos, then either paste a recipe or move sliders in one of two modes: "Set values" (absolute) or "Adjust by (+/−)" (relative deltas, e.g. +0.3 EV to all). Applies through the job tray.
- **Match previous.** Apply the last edited photo's recipe to the next one, Lightroom-style.
- **Undo/redo and history.** Every committed slider change is a history step. Snapshots save named states.
- **Presets.** A preset is a partial recipe saved by name, applied with an amount. Presets are looks: they never include, set or reset Crop, Retouch, or the output settings (border and watermark).
  - Native JSON: exact, our own format.
  - .cube 3D LUT: exact and standard; covers film-look LUTs.
  - Lightroom XMP (`crs:`): best-effort import only. Adobe's tone and color math is proprietary, so values won't map 1:1.
  - Match camera JPEG: a preset fitted to one photo's embedded camera JPEG (`CameraMatch`). It sets white balance (back to as shot), Light, Color, color grading, the film LUT and effects, like the camera-look presets.
  - Saved presets, imported LUTs and watermark logos live in the app's iCloud Drive container (`SyncedFolder`), always, so they're on every device with the same Apple ID. Without iCloud they stay in Application Support and move into iCloud Drive once it's available.
- **Masks (V1).** Stored as recipes, not bitmaps: brush strokes as vector paths, AI masks as "model + target + refinement params". They are regenerated on each device to keep adjustment data small.

## Photos integration

Photos stores the original RAW plus our rendered result and recipe (`PHAdjustmentData`), and iCloud Photos syncs all three.

- **Edit:** `PHContentEditingInput` → render → `PHContentEditingOutput`, with our recipe as adjustment data (our format identifier + version). The original is never modified, and "Revert" in Photos still works.
- **Reopen on any device:** if `canHandle(adjustmentData)` matches our format, load the recipe and re-render from the original.
- **Foreign edits:** we can't read edits made in Photos itself or in other apps. Detect them and offer to start from the original.
- **Open from Photos:** "LightEditor" in the Photos share sheet (iOS and iPadOS) opens that photo in the editor. A share extension reads the shared copy's filename, capture time and size, and opens `lighteditor://edit?…`. The app finds the asset through `SharedPhotoLookup` and edits the original as usual (docs/spikes/open-from-photos.md). A Photos editing extension would edit inside Photos' memory limits on a rendered image, so it's not planned for iOS; the Mac may get a share extension too.
- **One edit per asset.** Virtual copies, if ever wanted, would be duplicated assets.

**Identity.** Our photo ID is the SHA-256 of the original RAW bytes. It works offline, before any upload, on every device. `PHCloudIdentifier` is Apple's [recommended durable cross-device identifier](https://developer.apple.com/forums/thread/833047). Cloud-to-local lookups are costly, so cache them.

## Files and folders (M5)

RAWs don't have to be in Photos. A folder in Files works as a library of its own: the same grid, editor, copy/paste, bulk edit, presets and masks, on iPhone, iPad and Mac alike. Its photos are never copied or modified; the edit lives in a sidecar next to each one.

**Locations**

- "Add Folder…" (the album menu on iPhone and iPad, the sidebar's Libraries section on the Mac, and "Edit RAWs in a Folder…" on the first-run screen, so Photos access isn't required) opens the system folder picker (`fileImporter` with `.folder`), which covers iCloud Drive, On My iPhone/iPad, SD cards and USB drives, SMB shares and File Provider apps such as Dropbox. `LocationStore` keeps a security-scoped bookmark per folder (on the Mac, `.withSecurityScope`), so it reopens across launches. A stale bookmark is refreshed; an unresolvable one (a drive that isn't plugged in) shows the location as unavailable until it is.
- Picking a location calls `AppModel.use(FilesLibrary(location))`, the same switch remote editing uses, so nothing downstream knows the difference. Photos stays the default library; the folder that was open reopens on the next launch. Import is off while a folder is the library, since nothing is copied into folders. Switching to a folder while editing another device's library asks to disconnect first.
- Albums are All Photos (the folder and everything under it), RAW, Recently Edited, and one album per top-level subfolder (`LibraryAlbum.user`, id `folder/<name>`), holding everything under it.

**`FilesLibrary`** (`Library/FilesLibrary.swift`). The test-only `FolderLibrary` stays as the tests' stand-in for Photos, since those tests check the full-size image a Photos save keeps.

- **Identity:** `PhotoAsset.id` is `<location id>/<relative path>`, so drafts and caches never mix two folders. The recipe's `photoID` is still the SHA-256 of the RAW's bytes, so a sidecar still matches its RAW after the folder is moved or renamed.
- **Pairs:** a RAW and a JPEG or HEIC with the same base name (Fuji RAW+JPEG) are one photo, and we edit the RAW, as `PhotoImporter` pairs them for Photos. A sidecar named after the pair's JPEG is read too, and replaced by one named after the RAW on the next save.
- **Scanning** walks the folder and its subfolders, reading only names and creation dates (5,000 files list in well under a second on the M4 Pro), and keeps the result until the folder changes. Thumbnails of unedited photos are the RAW's embedded preview (`EmbeddedPreview`), or the file provider's own thumbnail (`QLThumbnailGenerator`) while a file is still in the cloud, so the grid never downloads RAWs.
- **Previews of edits:** Photos needs a full-size image with every save, a folder doesn't. So `PhotoLibrary.savedImageOptions` lets `FilesLibrary` ask for a 1024 px render instead of the photo's saved image size, which makes saves and bulk edits much cheaper. It lives in Application Support (`FilesLibrary/<location>/Previews/`), named after the photo and the sidecar's bytes, so a sidecar changed on another device never shows a stale preview: the preview is rendered again in the background (`RenderPriority.background`). Nothing we render is ever written into the user's folder.
- **Reading and writing** go through `NSFileCoordinator`. An iCloud or File Provider placeholder downloads first (`startDownloadingUbiquitousItem`, or a coordinated read) as a job with progress and cancel. An `NSFilePresenter` on the folder reloads the grid when files arrive or sidecars change on another device.
- **Read-only folders** (some SD cards and network shares) aren't supported for now (user decision, 2026-11-29): they can be browsed and exported from, but a save fails with "… can't be changed, so the edit can't be saved next to the photo", suggesting copying the photos somewhere writable.

**Sidecars**

- One file per photo, next to the RAW: `DSC01234.ARW.lightedit`. The full file name keeps a RAW and its JPEG from sharing one, and avoids clashing with Lightroom's `DSC01234.xmp` or darktable's `DSC01234.ARW.xmp`. It is visible, so it moves along when someone moves or copies the photo in Files.
- The contents are exactly what we store in Photos (`AdjustmentFormat.encode`: zlib-compressed `RecipeCodec` JSON), so there is one format, one decoder and one compatibility test (`StoredEditsTests`). The recipe's own `schemaVersion` versions it. A registered `UTType` (`app.lighteditor.sidecar`, conforming to `public.data`) gives it an icon and keeps other apps from opening it.
- Measured (2026-11-28): every parameter with one mask is 2.1 KB; three brush masks with 30 strokes, 36 KB. Brush points are stored as full-precision `Double`s and dominate. Rounding them to 5 decimals (0.1 px on a 61 MP frame) cuts that to 15 KB, and helps Photos' adjustment-data limit too (M5.7). Binary property lists compress worse than zlib JSON, so the encoding stays.
- Conflicts: when iCloud Drive keeps conflicting versions of a sidecar (`NSFileVersion.unresolvedConflictVersionsOfItem`), they're merged with the recipe's per-parameter timestamps, newest value wins, and the conflict is resolved without asking. This is the same merge copy/paste already uses, not recipe sync.
- Lightroom: a photo with no sidecar but a `DSC01234.xmp` (or `.ARW.xmp`) opens with `XMPImporter`'s mapping as its starting edit, and a toast lists what was skipped. We never write `.xmp` files.

**Getting photos out** (iOS, iPadOS and Mac alike, for one photo or a selection)

- **Export edited copy** (`BulkExporter`, one job for a selection): a HEIC or JPEG rendered with the output settings (border, watermark), never the RAW or the sidecar. It goes to Photos (`PHPhotoLibrary` add-only access, so a Files-only user never grants full library access), to a folder (`fileExporter`), or to the share sheet. A selection exports as one job in the job tray, one file at a time through `RenderGate`.
- **Add to Photos, editable** (`EditablePhotoImport`, implemented by `PhotoKitLibrary`, and by `FolderLibrary` for tests): a new Photos asset with the RAW as its original and our edit as adjustment data (the `look` rendered at the photo's saved image size), in one change request through `PHContentEditingOutput(placeholderForCreatedAsset:)`. Verified in the simulator (docs/spikes/files-library.md). It asks for full library access, since editing it later in LightEditor needs that anyway. From then on it is a normal Photos photo; the file and its sidecar stay where they were. A RAW+JPEG pair goes in as Photos expects it (JPEG `.photo`, RAW `.alternatePhoto`).
- Import into Photos (`PhotoImporter`, today's Import button) stays as it is: it copies files into Photos unedited.

**Opening a single file**

- **Mac:** Finder's Open With, or a drop on the Dock icon, opens a file that isn't in Photos as a one-photo `FilesLibrary`; a file that is in Photos (Photos' Image › Edit With hands over a copy) still opens the library photo, as now (`AppModel.openFile`). The sidecar is a related item (`NSIsRelatedItemType` on the `.lightedit` document type), so the sandbox lets us read and write it next to the file with only that file granted.
- **iOS and iPadOS:** "Open in LightEditor" from Files gets the file but no access to its folder, so iOS can't write a sidecar next to it. The editor asks for the folder ("To save edits next to this photo, choose its folder") and opens it as a location.

**Remote editing:** the phone's locations aren't shared in the first version: `RemoteHost` serves the library the phone has open. Listing locations over the link is M5.8.

## Remote editing (M4)

Remote editing replaces multi-device sync: there is no CloudKit, no recipe sync and no staged copies. One device shares its library, usually the iPhone, which has the photos and the faster chip. Another edits it, usually the iPad. The photos never leave the sharing device, and edits are saved straight into its Photos library, so there is nothing to reconcile.

**Connection**

- **Discovery:** Bonjour (`_lighteditor._tcp`). The sharing device advertises only while "Let nearby devices edit this library" is on.
- **Transport:** Network.framework TCP with `includePeerToPeer`, so the devices connect directly over peer-to-peer Wi-Fi (AWDL) with no router, internet or cellular.
- **Pairing:** each side makes a fresh Curve25519 key per connection, and both screens show the same six-digit code derived from the shared secret and both public keys. The person checks the codes match and taps Allow on both devices, as with Bluetooth numeric comparison; a device in the middle would produce different codes. Declining or cancelling on either side closes the connection.
- **Encryption:** after the handshake, every frame is ChaCha20-Poly1305 with a counter nonce per direction, so frames can't be replayed or reordered.
- **Messages:** request/response with progress events and pushes, as binary property lists (`Remote/RemoteMessages.swift`). Both devices must run the same protocol version.

**Who does what (hybrid)**

- **Sharing device (`RemoteHost`):** RAW decodes, AI masks (Vision), Remove fills from the full-resolution original, full-size saves to Photos, exports and bulk edits.
- **Editing device (`RemoteLibrary`):** stands in for Apple Photos. It receives each photo's decode once, as the decode cache's half-float bytes compressed with LZFSE (about 25–50 MB for a 2560 px preview), and grades it on its own GPU. Sliders never wait for the network.
- AI masks and fills come back as small PNGs and are cached like local ones. LUTs a recipe uses are sent along with saves, exports and bulk edits.
- The sharing device keeps its screen on while connected, but it doesn't have to stay in front (see below).

**Locking, switching apps, reconnecting**

iOS freezes a backgrounded app's networking within seconds, and there's no background mode for serving another device. So the link is expected to drop, and nothing depends on it staying up:

- **Trust:** each device has a long-term Curve25519 signing key in the Keychain (this device only). After the first approval both remember each other, and every handshake proves identity by signing both session keys. Trusted devices reconnect without asking; Devices › Allowed devices › Forget brings the code back.
- **Heartbeat:** both sides ping every 3 s, and 15 s with no bytes means lost. A frozen iPhone can leave its socket open while the app is suspended, so silence is the only reliable signal. Reads are chunked, so a long decode transfer counts as activity.
- **Why a link ended:** closed here, a goodbye from the peer (Disconnect or sharing turned off), or lost. Only "lost" reconnects.
- **iPad while the phone is away:** the open photo keeps editing on its cached decode, and photos opened before reopen from cached session info. Thumbnails come from cache. Requests wait for the next link and retry with the same idempotency key. Saves go through an outbox on disk (one entry per photo, newest wins) until the phone confirms, so they survive the iPad app being closed too. Pending saves also count as the stored edit when a photo reopens.
- **Reconnecting:** the iPad browses again and tries the phone with backoff (0.5 s up to 10 s, and immediately when either app returns to the front). On relaunch it restores the last session and reconnects on its own.
- **Phone:** `RemoteHost` lives for the whole session and runs each request key once, detached from the link that asked, so a retry joins the work in flight or gets its answer (small answers are kept 10 minutes). Work in flight gets about 30 s of background time to finish, then resumes when the app is opened again. The listener restarts when the app returns to the front.

**Simulators** don't register Bonjour services, so Debug simulator builds also listen on a fixed loopback port (52731) and offer "Simulator on this Mac" as a nearby device. This doesn't exist in device or Release builds.

**Spike questions**

- Real decode and transfer times over peer-to-peer Wi-Fi from an iPhone 16 Pro to the M1 iPad Pro.
- How fast does the iPad notice the phone locking on real hardware, and how fast does it reconnect after unlock?

## Risks and open questions

- [x] Are the A7R V and X-T5 supported by RAW 9? Yes: both list versions 7, 8 and 9 on macOS 27 and in the iOS 27 simulator (M0.2).
- [ ] RAW 9 decode time for a 61 MP A7R V file on the M1 iPad Pro. This sets the cache and preview-size strategy (M0.2).
- [ ] Can live grading on the cached intermediate hit one frame on M1 (M0.3)?
- [ ] What is the practical size limit for `PHAdjustmentData` (M0.4)?
- [x] Does white balance live in the RAW stage or the grade stage (M0.5)? The grade stage.
- [ ] RAW+JPEG pairs (Fuji): the app imports them as one asset (JPEG `.photo`, RAW `.alternatePhoto`) and always edits the RAW. OS 27 adds `PHAsset.originalResourceChoice`; check whether to honor it.
- [x] Job tray: always visible on iPad and Mac ("No jobs running" when idle), and only while jobs run on iPhone, where toolbar space is scarce.
- [ ] Photos asks permission on iOS each time an app modifies a photo. Bulk edits batch changes into one request; check how this feels on a device.
- [ ] Does `CIRAWFilter.scaleFactor` work on devices? It is ignored in the iOS 27 simulator (see the M0.2 spike).
- [ ] Precompile the Core Image kernels into a metallib (`-fcikernel` in the app target) instead of `CIKernel.kernels(withMetalString:)` at first use? It would shorten a cold launch and avoid a synchronous wait on the Metal compiler service, which hung UI tests when six simulators launched at once (docs/TESTING.md). The cost: `swift test` would no longer compile exactly what ships, unless the package's tests load the same metallib.
- [ ] Files spikes (M5.0): does `PHContentEditingOutput(placeholderForCreatedAsset:)` take a RAW asset plus our render in one change request? Do security-scoped bookmarks to an SD card or USB drive on iPadOS resolve after it's unplugged and plugged back in? Do File Provider apps (Dropbox, SMB) honor coordinated writes of a small sidecar? Does `NSIsRelatedItemType` let the sandboxed Mac app create a sidecar that doesn't exist yet?

## Lightroom XMP mapping (M2.5)

`XMPImporter` maps these `crs:` settings. Anything else with a non-default value is reported to the user as skipped.

| Lightroom (`crs:`) | Recipe key | Conversion |
| --- | --- | --- |
| Exposure2012 | light.exposure | EV, 1:1 |
| Contrast2012, Highlights2012, Shadows2012, Whites2012, Blacks2012 | light.* | −100…100, 1:1 (our tone math differs) |
| Temperature, Tint (only when WhiteBalance isn't "As Shot") | wb.temperature, wb.tint | Kelvin and tint, 1:1 |
| Vibrance, Saturation | color.vibrance, color.saturation | 1:1 |
| HueAdjustment*, SaturationAdjustment*, LuminanceAdjustment* (8 bands) | color.hsl.<band>.* | 1:1; bands match by name |
| ColorGrade{Shadow,Midtone,Highlight}{Hue,Sat} | grade.<range> | point = (cos hue, sin hue) × sat/100 |
| ColorGrade{Shadow,Midtone,Highlight}Lum | grade.<range>.lum | 1:1 |
| ColorGradeBlending, ColorGradeBalance | grade.blending, grade.balance | 1:1 |
| SplitToning{Shadow,Highlight}{Hue,Saturation}, SplitToningBalance | grade.* | as for ColorGrade |
| PostCropVignetteAmount, PostCropVignetteMidpoint | effects.vignette.* | 1:1 |
| LuminanceSmoothing, ColorNoiseReduction | detail.noiseReduction, detail.colorNoise | 0…100, 1:1 |
| Sharpness, SharpenDetail | detail.sharpness, detail.detail | Sharpness × 100/150; detail 1:1 |
| ToneCurvePV2012 | light.toneCurve | points ÷ 255 |
| Clarity2012, Texture, Dehaze | light.clarity, light.texture, light.dehaze | 1:1 (our local-contrast math differs) |
| GrainAmount, GrainSize | effects.grain.* | 1:1 |
| ColorGradeGlobalHue/Sat/Lum | grade.global | as for the other wheels |
| PerspectiveVertical, PerspectiveHorizontal | crop.perspective.* | 1:1 |
| LensProfileEnable | detail.lensCorrection | 0 or 1 |
| LensManualDistortionAmount, VignetteAmount, VignetteMidpoint | lens.distortion, lens.vignette, lens.vignetteMidpoint | 1:1 (our falloff differs) |

Not mapped: the camera profile and Look, per-channel curves, grain roughness and frequency, Defringe, and local adjustments.

## Decisions log

Add one line per decision: date, decision, reason.

- 2026-10: Editing flow first; sync deferred to M3.
- 2026-10: Apple APIs first, open source second, custom last; performance overrides.
- 2026-10: Don't force editing before iCloud upload.
- 2026-10-17: White balance runs in the grade stage on the cached decode (`CITemperatureAndTint` against the as-shot white point); the RAW filter stays out of the slider loop. See spikes/white-balance.md.
- 2026-10-17: Custom kernels are Metal source compiled at runtime, one source per kernel, so they live in `EditorCore` and `swift test` covers them. Batching kernels from one source corrupts render pipelines.
- 2026-10-17: Preview decodes are 2560 px RGBA16F `CVPixelBuffer`s, cached in memory and on disk. 100% view renders the full-size RAW lazily instead of caching a 480 MB buffer.
- 2026-10-17: The HSL mixer and color wheels work in Oklab, so neutrals stay neutral and hue bands blend without banding.
- 2026-10-17: Adjustment data is zlib-compressed recipe JSON, format `app.raweditor.recipe` v1 (kept after the rename to LightEditor, since it's stored in Photos). Scalars encode as bare numbers.
- 2026-10-17: The app has its own importer (RAW, RAW+JPEG pairs as one asset, JPEG/HEIC), because `simctl addmedia` can't add RAWs and SD-card imports on iPad need it anyway.
- 2026-10-17: Bulk edits render thumbnails first, then full renders committed in batches of 10, so iOS asks for permission once per batch.
- 2026-10-17: A `FolderLibrary` (folder of files plus JSON sidecars) implements the library protocol for tests, UI automation and Mac development, so none of them touch a real Photos library.
- 2026-10-17: Edits save when leaving a photo or when the app leaves the foreground, as a background job.
- 2026-10-17: Editing sliders and color wheels are custom controls with Nitro-style fine adjustment (pull away from the control), double-tap reset and press-and-hold "without this setting". On iOS they use UIKit recognizers, because SwiftUI drags inside a ScrollView either block or share scrolling. The drag math (`FineAdjust`) lives in EditorCore and is tested.
- 2026-10-17: Clarity, texture and dehaze are luminance local-contrast kernels against Gaussian blurs whose radii are fractions of the frame, so previews and exports match. Grain is a blurred `CIRandomGenerator` field scaled to the output frame.
- 2026-10-17: Perspective uses `CIPerspectiveTransform` with corners that only move outward, so the frame never shows empty corners and no extra scale-to-fill is needed.
- 2026-10-17: The Fujifilm film simulations ship as built-in presets with Fuji's names, approximated with our own controls (no Fuji LUTs). ImageIO's `{PictureStyle}` dictionary gives a RAF's FilmSimulation code (as label, value, default); the editor offers the matching preset.
- 2026-10-17: Auto tone sets the six Light sliders from a 256-bin luma histogram measured after white balance, going only 55% of the way on exposure and capping it at ±1.5 EV.
- 2026-10-17: Masking and AI move ahead of sync: M3 is now masking and AI, and sync becomes M4.
- 2026-10-17: Masks are `mask.<id>` recipe parameters holding a `MaskLayer`. They apply on the uncropped original before the LUT and geometry, so the Masks tab shows the full frame. AI masks are computed from the ungraded preview decode and cached per photo, so edits never invalidate them.
- 2026-10-17: Sky uses Vision's iterative segmentation seeded at sky-colored, smooth points along the top edge, checked to span the top. No model is bundled.
- 2026-10-17: Paste defaults to every group except Crop, including Detail and Masks (requested; Detail re-decodes, which is slower but expected).
- 2026-10-17: Retouch spots (`retouch.<id>`) apply to the original before grading. Remove uses LaMa (big-lama, Apache-2.0) in Core ML on a 512 px context crop, cached per photo by a hash of the spot chain. The model is built by `scripts/fetch-models.sh` and isn't checked in. Heal is frequency separation, with the source chosen by matching the ring around the spot pixel by pixel.
- 2026-10-17: Full-size renders (save, export, bulk) run one at a time through `RenderGate`, on a second low-priority `CIContext`. Two 61 MP renders at once can exceed an iPhone's memory limit, and a save on the shared context made the next photo's preview wait.
- 2026-10-17: LaMa's output is copied out of Core ML's pixel buffer by hand rather than read through Core Image, which caches by buffer and could return an earlier fill when Core ML reuses buffers. Fills run one at a time.
- 2026-10-17: Unsaved edits are written to a local draft after every change and restored when the photo reopens, since edits only reach Photos when a photo closes or the app goes to the background.
- 2026-10-17: Export offers sizes by megapixels (full, 24, 12, 6, 2) with file-size estimates from a 1024 px sample encode (0.8× its bytes per pixel, within about 15% on A7R V files), and saves straight to the library as a new photo.
- 2026-10-17: Split before/after is composited by the preview renderer at a fraction of the view's width, not baked into the image, so it follows zoom and pan without re-grading. "Saving" means the non-destructive edit on the original; "Exporting" means a separate file or photo, and job labels say which.
- 2026-10-17: Lens corrections (camera profile, on by default) and moiré reduction are RAW-stage parameters. AI masks and fills are cached per lens-correction setting, since it moves pixels.
- 2026-10-17: Auto straighten stores its method with the crop, not just the angle, so pastes and bulk edits re-detect per photo: camera level (Fujifilm tag 0x144D, landscape only), then Vision's horizon, then the pasted angle. Vision doesn't report horizons within about a degree of level, so detection runs at five known turns and takes the median.
- 2026-10-17: Remove fills come from the full-resolution original at up to 1024 px (LaMa "full"), with 512 px from the preview kept as "fast". The engine is part of each spot, so fills are recomputed when it changes.
- 2026-10-17: Sliders claim a drag only after 10 pt of movement within about 27° of horizontal, so vertical swipes that start on them scroll.
- 2026-10-24: The 1024 LaMa function runs on CPU+GPU only. The Neural Engine returns noise for it (iPhone 16 Pro and M4 Pro), and on the Mac `.all` doesn't load that function, which hid the bug until it ran on a phone. Fills that come back as noise are retried on the CPU, then reported as failed.
- 2026-10-25: Remote editing replaces multi-device sync (requested). The iPhone shares its library over peer-to-peer Wi-Fi and does the heavy work; the iPad grades the phone's decode locally (hybrid), so sliders never wait on the network. Pairing is numeric comparison of a six-digit code, approved on both devices. No CloudKit or recipe sync.
- 2026-10-25: Remote editing expects the link to drop (iOS suspends the phone's networking when it locks or switches apps): trusted devices reconnect silently via long-term identity keys, a 3 s heartbeat detects frozen peers, requests carry idempotency keys the phone runs once, and the iPad saves through a disk outbox. Local edits never wait on the link.
- 2026-10-26: iPads narrower than 1100 pt (portrait, Split View) use the stacked editor; the workspace's view bar and toolbar don't fit there. Retouch supports two-finger zoom and pan through a UIKit input layer, since SwiftUI can't cancel a one-finger drag when a second finger lands.
- 2026-10-26: "LaMa + diffusion" removal: LaMa fills first, then Stable Diffusion 1.5 inpainting re-imagines the area at strength 0.6. Diffusion alone invents new objects in the hole; started from LaMa it removes them and looks photographic (docs/spikes/diffusion-inpaint.md). Our own DPM-Solver++ sampler and precomputed prompt embeddings, so no SD runtime package, tokenizer or text encoder.
- 2026-10-28: Previews grade screen-sized proxies at Fit and cached tiles of the original when zoomed in, instead of the 2560 px decode and the lazy full-size RAW. On an M4 Pro: Fit 7 → 3 ms, the first 100% frame 800 ms (on the main thread) → about 10 ms of tile decode in the background, later zoomed frames 36 → 16 ms, histogram 24 → 4 ms. Rendering the whole image in the background while editing isn't needed: the screen never shows more pixels than it has, and full-size saves already run in the background.
- 2026-10-28: Zoomed-in previews take clarity's and dehaze's blurs from the 2560 px decode instead of blurring full-resolution pixels. On an iPhone 16 Pro those blurs made a zoomed frame 157 ms (2 ms without them); on an M4 Pro the frame drops from 17 to 3 ms. On the A7R V test photo the result differs by 1.4/255 on average and looks the same. Exports still blur at full resolution.
- 2026-10-28: Open source under MIT. Settings › Licenses bundles every license in full, and "LaMa + diffusion" asks once for agreement to the Stable Diffusion use restrictions (Open RAIL-M requires binding users to them); until then new removals default to LaMa.
- 2026-10-29: iPhone Duo. Built with the iOS 27.1 SDK so the app fills both screens. Layouts stay keyed to the window: regular width gets the roomy stacked editor upright, and landscape windows from 800 pt (the inner screen sideways is about 860 pt after the vertical status bar) get the workspace without a filmstrip.
- 2026-10-29: Bulk edits, bulk edits sent to another device, and imports run under a `BGContinuedProcessingTask` (iOS and iPadOS), so they keep going after the user leaves the app or locks the screen. iOS shows the job's label, detail and progress in its own Live Activity (Lock Screen and Dynamic Island), so there's no widget extension. Requests use the `.fail` strategy because the job already runs in the foreground, and `.gpu` with the Background GPU Access entitlement where the device supports it. If the task is refused (or in the Simulator, which has no BGTaskScheduler), the job runs as before. If iOS or the user ends the task, the job is cancelled; batches already saved stay saved.
- 2026-10-31: Sony Creative Looks. Built-in approximations of ST, PT, NT, VV, VV2, FL, IN, SH, BW and SE, like the Fujifilm film simulations. ImageIO only exposes the look's name, so `SonyMakerNote` reads the maker-note tags itself (0xb020 look, 0x2004/0x2005/0x2032–0x2036 adjustments, 0x2026 precise WB shift, per exiftool's tables). The editor offers "Shot as FL · Contrast +2 · … · Apply", the look plus the camera's adjustments. The WB shift is shown but not applied: we believe Sony folds it into the as-shot white balance the decoder already uses (spike question until checked against a real shifted ARW).
- 2026-10-31: Camera looks are checked against the camera's own JPEG (the preview embedded in the RAW) with `CameraLookMatchTests` (CIEDE2000 on a 404×270 Lab grid, per pixel and per 8×8 block). On the two A7R V fixtures, both shot in ST, the ST look lands at block ΔE2000 3.3 and 1.9, after trimming its saturation by 10 to match the camera's chroma. What's left is mostly lightness, which flips sign between photos (the camera's auto DRO). No fixture is shot in FL yet, so FL is still tuned by eye.
- 2026-11-01: FL fitted to a real FL shot (`Fixtures/DSC06383.ARW`): `CameraLookMatchTests.tuneLookToEmbeddedJPEG` runs coordinate descent on block ΔE2000 against the camera's embedded JPEG, with a small cost per change so it doesn't chase colors the photo barely has. Block ΔE2000 7.5 → 1.5 (pixel 2.1); mean L*a*b* within 0.3. Per-hue knobs only bought 1.54 → 1.50, so FL keeps its few hand-set HSL touches. The same file settles the WB spike: its applied WB levels (2913/1525) differ from the auto ones (2773/1609) by the amber shift, and our render's b* lands within 0.3 of the camera's, so the shift is already in the as-shot WB and isn't added again. Sample RAWs now live in `Fixtures/` in the repo.
- 2026-11-04: Full-size renders have priorities. `RenderGate` still runs one at a time, but "Save edit now" and sharing (`.now`) go first, then a photo's save on leaving the editor (`.soon`), then bulk edits, which take the gate once per photo, so a save waits for at most the render in progress. They now all render on `RenderContext.fullSize` at normal GPU priority (still a context of their own, apart from the preview's). Measured with `-SaveBenchmark YES` on an iPhone 16 Pro, a 61 MP save with clarity and dehaze took 5.2 s at low priority and 4.7 s at normal, 5.5 and 5.2 s while the editor graded frames, with preview frames unchanged (median 24 and 23 ms). So low priority cost speed and bought nothing; most of a save is the RAW decode itself.
- 2026-11-04: Full-size saves with clarity or dehaze take those wide blurs from the 2560 px decode, like the preview. Blurring at full size took a 61 MP dehaze save from 1.3 to 3.1 GB peak, and under that much memory pressure Core Image fails the render inside the RAW 9 decoder ("Failed to submit async execution"), which showed up as "The image couldn't be decoded". Now 1.4 GB; the result differs from the full-size blur by a mean of 0.2/255. A render that fails anyway is retried once after a second.
- 2026-11-04: Faster bulk edits, measured with `-BulkBenchmark YES` (a busy look with clarity and dehaze on three A7R V ARWs and an X-T5 RAF): iPhone 16 Pro 30.6 → 25.5 s, peak 1.23 → 1.17 GB; M4 Pro 23.8 → 17.1 s; output pixel-identical. A RAW 9 decode costs about the same at 512 px as at 2560 px (1–2 s on the Mac), so each photo is now decoded once before its full render: when the render needs the 2560 px decode (clarity, dehaze, AI masks, Remove fills), the thumbnail comes from it (shrunk with Lanczos) and the render finds it in the decode cache. Overlapping full renders, or a render with the next photo's decodes, was slower (36.9 vs 25.1 s for three photos on the Mac): they share the GPU, and would double peak memory. What does overlap is a batch's save to the library, which runs while the next photos render. HEIC encoding is only about 7% of a save on the Mac, so it isn't split out to overlap.
- 2026-11-04: Optimization pass, measured with `-SessionBenchmark YES` and `-BulkBenchmark YES` on an iPhone 16 Pro (four sample RAWs). Nearly all the time is the RAW 9 decode inside `CIRAWFilter`, mostly single-threaded CPU we can't split: about 1–1.6 s for any size up to half resolution (one half-resolution pass), and about 4 s for full size, which is about 80% of a save; our grading is 1–8 ms a frame and grading plus HEIC encoding about 0.8 s a save. A filter keeps what it decodes, so `RawDecoder` now keeps the last photo's filter for its RAW-stage settings (different settings get a fresh one: changing a filter's settings made it slower each time) and reuses it for `info`, the preview decode, tiles and saves. Results are bit-identical to a fresh filter (`RawFilterReuseTests`). Opening a photo is 24% faster, the first 100% tile 16%, Detail re-decodes 11%, and saving or sharing the same photo again takes 0.7–0.9 s instead of about 5 s; peak memory is unchanged. `nativeSize` shrinks once a small `scaleFactor` has been set, so the full size is read first. Decodes now render off the decoder actor, so one photo's decode no longer blocks the editor's calls for another, and the same decode asked for twice at once is done once. Memory warnings now also drop the kept filter and in-memory decodes. Tried and dropped, as they were no faster on the iPhone (25.4 vs 25.1 s for four photos, within noise) and used 150 MB more: bulk edits decoding each photo once at full size and shrinking the thumbnail and blur guide from it (1.3× faster on the Mac, which keeps the full-size decode around more reliably), and preparing photos while earlier ones render.
- 2026-11-10: Masks can be drawn and adjusted zoomed in. The mask overlay follows the zoomed, panned photo (`EditorModel.photoFrame`), the canvas pans and pinches around the handles, and the mask brush uses Retouch's `CanvasInput` (one finger paints, two zoom and pan) with the same screen-sized brush, so zooming in paints finer strokes. The two-finger zoom moved into `EditorModel` for both. Entering or leaving Masks keeps the zoom unless a crop or perspective makes the uncropped frame differ.
- 2026-11-10: Zoom and pan in every editing mode. On iPhone and iPad a `TwoFingerZoom` recognizer (a `UIGestureRecognizerRepresentable`, since SwiftUI's MagnifyGesture doesn't report where the fingers move) zooms and pans with the fingers over the tabs, mask handles and Crop, alongside their one-finger gestures; Retouch and the mask brush keep their own `CanvasInput`. The crop overlay follows the zoomed photo. Entering or leaving Retouch and Crop keeps the zoom unless the frame changes. On the Mac, two-finger scrolling pans a zoomed photo.
- 2026-11-10: The image saved to Photos with an edit has a size and quality (`PhotosCopy`): this device's default in Settings, or the photo's own (`photos.maxMegapixels`, `photos.quality`, a pipeline stage of their own, `.output`, and the "Saved image size" paste group, off by default and kept out of presets). The default stays full size at 0.9, as before. Measured on our fixture RAWs, a 60 MP HEIC at 0.9 is 5.6–17.4 MB; 0.8 halves it, 24 MP at 0.8 is 0.7–3.4 MB, and grain and JPEG don't help. Photos accepts an edit whose image is smaller than the original (`docs/spikes/photos-render-size.md`), and a smaller save is also faster, since the RAW decodes at a smaller scale. The cap applies to the cropped size, so `ExportOptions.maxMegapixels` is resolved in the exporter, where the crop is known. An unset photo uses the default of the device that renders the save: for remote editing, the iPhone's.
- 2026-11-11: The iOS app has the extended virtual addressing entitlement. Without it, compiling the Stable Diffusion UNet for the iPhone GPU runs out of address space and fails or aborts, with memory to spare (docs/spikes/diffusion-inpaint.md).
- 2026-11-11: Manual lens corrections (`LensCorrection`): Distortion, red/cyan and blue/yellow fringing and lens vignetting, grade-stage keys in the Detail paste group. Vignetting is a falloff in linear light before white balance; distortion and fringing are one radial warp per color channel, run with perspective on the original frame, so masks and retouch spots keep their coordinates. Core Image (27) smears edge pixels outside the frame in a scaled, offset preview when a warp's input is clamped or its crop equals its extent, so the kernel clamps its sample points instead and the warp is a pixel larger than its crop; `LensCorrectionTests` covers it.
- 2026-11-18: For Apple ProRAW with the RAW 9 DNG decoder at half size and below, decode at full size and downscale with Lanczos to preserve the full frame. The smaller scene-linear intermediate still goes through the existing decode cache.
- 2026-11-18: Presets and imported LUTs sync through iCloud Drive (requested in issue #4), built in with no setting: the app's ubiquity container holds `Presets/` (one JSON file per preset, named by ID) and `LUTs/` (named by content hash), outside `Documents` so they don't show in the Files app. Files are small and never edited in place, so conflicts are rare and there's no merge logic; reads skip files that aren't downloaded yet and an `NSMetadataQuery` reloads when they arrive. Apple's service, nothing hosted by us; this isn't recipe sync, which remote editing still replaces. Debug Mac builds are ad-hoc signed, which iCloud doesn't allow, so they keep presets locally.
- 2026-11-18: Originals copied out of Photos for editing go through `OriginalsCache` (issue #3, a TIFF that opened once then failed with "Couldn't read"). A cached original is reused only while ImageIO can read its properties, and is fetched again otherwise; downloads of one original are coalesced, each writes to its own temporary file, and leftover ones are deleted at launch. Before, reopening a photo while its first download still ran started a second download into the same `.partial` file, and the cached file was trusted forever once it existed. A truncated TIFF loses the image directory at its end, so it can't be read at all, while a truncated JPEG or RAW still opens.
- 2026-11-29 (follow-up to the entry above): Issue #3 came back on an iPhone 17 (iOS 27.2) after the 2026-11-18 fix, and doesn't reproduce in the simulator (cold launch, saved edit, a fresh download, edit → leave → reopen). With that fix in place, "Couldn't read" can only come from a download that finished without error but isn't an image (downloads weren't checked) or from a copy whose properties read but whose pixels don't decode; Core Image decodes a TIFF whole as soon as `CIImage(contentsOf:)` is called (about 700 MB for 60 MP at 16 bits), so memory is a suspect for the second. Now every download is checked before it's used and retried once, then fails with what was wrong; the editor discards a copy that won't decode and opens the photo again, once (`PhotoLibrary.discardLocalCopy`); and decode errors name the photo's own file and say what was wrong with it ("missing", "empty", or size, type and ImageIO status), also logged under the `originals` category, so the next report shows which case it is.
- 2026-11-29 (correcting the entry above): that download check rejected every ARW from Photos: "Photos handed over an unreadable copy of DSC06439.ARW (64 MB, public.tiff, ImageIO status 0/0)". It ran on the download's own temporary file, named `.<uuid>.partial`, and ImageIO types a file by its extension before its bytes: a TIFF-based RAW (ARW, CR2, NEF, DNG) under any other name reads as a plain `public.tiff` whose IFD holds no image it will decode, so the check saw no pixel dimensions and threw away a perfect 64 MB copy, twice. (Status 0 is `kCGImageStatusComplete`, so "status 0/0" said the file had been read whole; the diagnostic now spells statuses out and reports the pixel size.) A download is now staged as `.<uuid>-<original name>`, so ImageIO sees exactly the file it will see once it's in place, and a resource whose `filename` is nil (nullable in OS 27) is cached under its type's extension. Anything hidden in the originals directory is a leftover download, cleaned up at launch.
- 2026-11-22: "Open from Photos" is a share extension that hands off to the app, not a Photos editing extension. Photos gives extensions only a rendered copy with no asset identifier, and RAW 9 editing needs the app's memory. The extension opens `lighteditor://edit` with the copy's filename, EXIF capture time and size; the app matches them to a library photo (`SharedPhotoMatcher`: same moment in some time zone, then filename, then size). `NSExtensionContext.open` only works for widgets, so the extension calls the public `UIApplication.open` on the application object in its responder chain.
- 2026-11-22: Renders saved to Photos and exports carry the original's capture metadata (EXIF, TIFF camera fields, ExifAux), never its GPS. Without it, edited photos shared from Photos lost their date, camera and lens, and "Open from Photos" couldn't find them.
- 2026-11-26: A root `justfile` lists the common tasks (`just`); each recipe is a thin wrapper around `scripts/` or one command, so the scripts stay the source of truth and everything still works without `just`. It's a developer tool, not an app dependency.
- 2026-11-26: The preview clips the photo to its on-screen rect (`PreviewRenderer.frame`, a `CISourceInCompositing` with an opaque rect). A positive vignette lit up the whole background around the photo: once the graph is scaled and offset for display, Core Image (27) also runs color kernels outside their extent, on clear pixels, and drops crops to that extent as no-ops, so any kernel that turns clear into a color (vignette, negative dehaze, the clipping and mask overlays) painted outside the photo. The vignette, dehaze, grain and clipping kernels also now leave clear pixels clear. `CanvasBoundsTests` renders preview frames at Fit and zoomed in.
- 2026-11-26: The editor's canvas background is a per-device viewing preference (`CanvasBackground`, stored with `@AppStorage("canvasBackground")`), never in the recipe: Black, Dark (the ground, still the default), Dark gray, Mid gray (18% linear, `#767676`), Light gray and White. No "System" option, because the app's UI is always dark, so it would always mean Dark. SwiftUI and the Metal canvas take the color from the same 8-bit sRGB value, and the `MTKView` clear color is converted into the drawable's linear Display P3, so there is no seam.
- 2026-11-26: The red mask overlay hides itself on the first adjustment to a mask and returns when the selection is refined, as in Lightroom; before, it stayed on and hid the effect being judged. The rules live in `MaskOverlayVisibility` (EditorCore, unit-tested), which the editor feeds events; an explicit "Show overlay" choice wins until the next refine (on) or the next toggle (off), and holding a mask's row peeks at its overlay. View state only, so recipes are unchanged.
- 2026-11-26: Color wheels open into a large wheel with Hue, Saturation and Luminance sliders, replacing darktable-style fine control (pulling the finger outside the wheel). That gesture only worked off the wheel's edge, which a small iPhone panel barely has room for, and gave no exact values. Now the overview is for quick drags and a tap opens one wheel: bigger, so the same drag is finer, beside sliders bound to the same point (`WheelPolar`, polar ↔ point), with the fine adjustment every slider has. Wheel drags slow to a quarter under slow finger speeds (`FineAdjust.WheelTracker`, smoothstep from 40 to 400 pt/s), which needs no mode or room; Option still gives a tenth on the Mac. Movement is integrated step by step, so a puck at the rim moves back inward at once. Recipe format unchanged; a wheel set back to the middle is stored as unset, as a reset does. The hue a neutral wheel shows is view state, since it doesn't change the render.
- 2026-11-26: (Storage and presets superseded the same day; see "output settings" below.) Borders and watermarks (requested by users) are recipe parameters in a final finishing stage (`Finishing`, `FinishingRenderer`), not export options: the preview, the image saved to Photos and every export match, and they copy, paste ("Border and watermark", off by default, since a frame isn't part of the look) and save in presets (a saved preset takes the group only when the photo has a border or watermark, because applying a preset resets its groups). Sizes are percentages of the cropped photo's short edge, so a 1280 px preview and a 61 MP export look alike; the canvas option only pads, never crops. Text is drawn with Core Text at a fixed optical size (the system font otherwise widens small text, so preview and export would wrap differently), cached by text, size and color, so slider drags elsewhere don't redraw it. (Logo watermarks were added the same day; see the next entry.) Recipe schema 2 with a no-op migration from 1; recipes are written with the lowest schema that reads them (`Recipe.minimumSchemaVersion`), so only edits that use a border or watermark are refused, with "made by a newer version", by older app versions on other devices or at the other end of a remote session.
- 2026-11-26: Watermarks have no defaults (user request): a new watermark is empty and draws nothing until the user types text or picks a logo; the Settings default text and the "©" fallback are gone. Logo watermarks (`Watermark.logo`, a `WatermarkLogo` of hash, name and format) are files referred to by content hash, like film LUTs: `WatermarkLogoStore` keeps them in a `SyncedFolder` (iCloud Drive "Watermarks"), renders get them through the same provider as LUTs (`LUTProvider` now also hands out logo images), and remote renders send the file along as a `LUTFile` with `logoFormat` set (older phones skip it, as it doesn't parse as .cube). Two stored formats: PDF, drawn as vectors at the exact pixel size each render needs, and PNG for bitmaps (JPEG, HEIC, TIFF… with transparency kept), scaled down on import past 4096 px. SVG has no decoder in ImageIO or UIKit (checked on iOS 27 and macOS 27; only AppKit reads it), so `SVGToPDF` converts it once on import with `WKWebView.pdf`, which keeps paths as vectors and the background transparent; no device or remote host needs WebKit afterwards. A logo is fitted: its height is the watermark size (a share of the short edge, set to 10% when a logo is first picked, as 4% suits text), its width follows its aspect ratio, and a logo too wide for the margins shrinks to fit. It keeps its own colors. A text watermark's stored form has no `logo` key.
- 2026-11-26: Borders and watermarks are output settings, not part of the recipe's look (user decision). They're stored per photo as a separate `output` block beside the look's `params` (`Recipe`'s own `Codable`, so the Photos adjustment data, drafts, the remote outbox and remote messages all share the shape), shown in the editor's preview, applied to exports and shares, and never drawn into the image saved to Photos: the three Photos-copy renders (`EditorModel` save, `BulkEditor`, `RemoteHost`) render `recipe.look`, and the Saved image size sheet sizes the photo without a border. They copy and paste as their own group for batch edits, and presets never carry, set or reset them (`PasteGroup.belongsInPresets`). Recipe schema 2 is gone (it never shipped): readers that predate the output block skip it, so an older app or phone still opens the look and just exports without the border, and the look's stored form is byte-for-byte what 1.0.x wrote (`recipe_v1_all_kinds.json` is unchanged; `recipe_v1_output_block.json` guards the block). One `Recipe` value in memory keeps a single undo history, draft and per-parameter merge rather than a second document with its own.
- 2026-11-26: Testing in layers (docs/TESTING.md): golden files for the recipe encoding and for renders of a synthetic chart and the fixture RAWs (block averages with a tolerance, so GPU float noise passes and visible changes fail), seeded property tests for paste and the codec, coarse Mac performance budgets beside the device baselines, and XCUITest screen audits (clipped text, 44 pt targets, off-screen layout, Apple's accessibility audit) with screenshots for review. Audit findings that predate the audit live in a baseline file, so new ones fail without blocking on old ones. Declaring the UI test scheme in `project.yml` means the app's `LightEditor` scheme is declared there too.
- 2026-11-27: Sliders whose effect has a color get colored tracks (`SliderTracks`, user request): white balance, saturation, the tonal sliders and every HSL slider, Lightroom-style. HSL hue tracks run between the neighboring bands because the kernel shifts a band about as far as its neighbor's center (±0.5 rad in OkLCh), so the track shows where the color actually goes. Temperature has no neutral middle, since its default (as shot) can sit anywhere on the track.
- 2026-11-27: Editor tabs follow Lightroom (user request): Presets · Light · Color · Effects · Detail · Masks · Finish. Color grading joins the Color tab after the HSL mixer, as in Lightroom's Color panel, and the Grade tab becomes Effects (Film LUT, Vignette, Grain, in pipeline order), so vignette and grain no longer sit under color grading. Presence (Texture, Clarity, Dehaze) stays in Light, as in Lightroom Classic's Basic panel, because it's in the Light paste group and saved presets filter by group. The render order is fixed in `GradeGraph` regardless of tab order, so moving controls changes no output. Paste groups and recipe keys are unchanged.
- 2026-11-27: Depth range masks (user request): `MaskShape.depth(near:far:feather:)` stores only the range; each device measures depth with Depth Anything V2 Small (Apache-2.0, Apple's Core ML conversion, 50 MB, bundled from `scripts/fetch-models.sh`) on the ungraded preview, upsampled with `CIEdgePreserveUpsampleFilter` against the photo and cached as a 16-bit distance map under `MaskShape.depthMap`, shared by every range. Portrait photos are turned sideways for the model's fixed landscape input rather than squashed. Embedded iPhone depth and Photos' semantic mattes are deliberately not used (user decision), so every camera gets the same masks. Luminance, color and depth ranges all pick by tapping the photo. See docs/spikes/depth-masks.md.
- 2026-11-27: Watermarks can be dragged, resized and turned on the photo (user request). `Watermark` gains an optional `center` (normalized, replacing the grid position once dragged) and `rotation`, both left out of the encoding when unused so existing edits encode as before. `FinishingRenderer.watermarkPlacement` is shared by the render and the on-photo frame, so they always agree. Size goes up to 40% of the short edge.
- 2026-11-27: "Last used" buttons on the Finish tab (user request), one for the border and one for the watermark, from settings kept in user defaults on this device (`LastUsedFinishing`). Separate from presets (which never carry output settings) and from copy/paste (which needs a source photo).
- 2026-11-27: Four-corner perspective (user request): `crop.perspective.corners` holds a `PerspectiveQuad` (four normalized points, encoded as `{"quad": [[x, y] × 4]}`) in the Crop paste group. `GradeGraph.corners` maps it to a rectangle with `CIPerspectiveCorrection` after lens corrections and before the keystone sliders, straighten and crop; the output size follows the quad's sides. Corners are placed on the photo as shot, so the crop tool's Corners mode displays it without any perspective, straighten or crop.
- 2026-11-27: Automated checks beyond functional tests (user request): EditorCore runs under the Thread, Address and UB Sanitizers in `just check`; UI tests run the app with the Main Thread Checker and the Thread Performance Checker (`libRPAC`) loaded through `DYLD_INSERT_LIBRARIES` and fail on any report, after a canary launch proves both report; interruption tests (background, kill, memory warning, rotation) on iOS and the Mac; Mac UI tests with Apple's audit; and per-Mac performance baselines (1.5× plus 2 ms fails). The Debug-only Mac entitlements gain `/private/tmp/LightEditorUITests/` access and `allow-dyld-environment-variables` for these; Release is unchanged. The sanitizers' first runs found two real bugs (a global heartbeat timing race, and declines arriving as connection resets).
- 2026-11-27: Opening from Photos on the Mac (user request): the share extension builds for macOS too (Share › Edit in LightEditor, opening the app with `NSWorkspace`), and the Mac app declares the photo types it opens, which lists it under Photos' Image › Edit With and Finder's Open With; a handed-over file is matched to its library photo like a share (`AppModel.openFile`) and never modified. A Photo Editing Extension is still not built (a second editor inside Photos; see docs/spikes/open-from-photos.md).
- 2026-11-28: The pre-merge check runs in parallel under a hang detector (user request: much faster, and catch deadlocks well before a 90-minute timeout): `scripts/test-all.sh` starts every stage at once (the Mac UI tests once the unit and sanitizer stages are done), shards the iOS UI tests over pools of simulators, and stops any stage whose log and process tree go idle, sampling the stuck app first. About 15 minutes on an M4 Pro, down from about 25; 5 minutes would mean dropping tests, since parallel load makes each UI test 2–5× slower. See docs/TESTING.md.
- 2026-11-28: Stored edits stay readable forever, tested against the real past (user request): `scripts/freeze-stored-edits.sh <tag>` builds each release's own EditorCore and freezes the edit it writes into Photos, with its parameter list and defaults, in `Tests/EditorCoreTests/Fixtures/StoredEdits/` (append-only, hash-pinned). `StoredEditsTests` checks every later version opens each one through Photos' format check, keeps every value, still reads every key, keeps every default and renders it the same. Changing a default counts as breaking old edits, because a recipe stores only what changed. A deliberate break needs a migration or an `intendedChanges` entry with its reason. Each release adds its folder (docs/app-store/review-risks.md, "Every release").
- 2026-11-28: RAWs in Files (user request): any folder the user adds becomes a library (`FilesLibrary`, promoted from the test-only `FolderLibrary`), edited in place, with parity on iPhone, iPad and Mac. Each photo's edit is a visible sidecar, `<file name>.lightedit`, holding exactly the bytes we store as Photos adjustment data (zlib JSON). We measured binary property lists, and they compress worse, so there's one format and one compatibility test. Sidecars sit next to the photo so they move with it; previews (1024 px, through `PhotoLibrary.savedImageOptions`, so a folder save never renders full size) stay in Application Support. Photos can get an edited copy (HEIC or JPEG only, with add-only access) or the RAW with our edit as adjustment data, so it stays editable there. The non-goal "catalogs outside Photos" becomes "a catalog of our own": folders are browsed in place.
- 2026-11-29: Folders in Files built (M5.1–M5.4): locations by security-scoped bookmark (`LocationStore`, on this device only), the folder that was open reopens at launch, and a folder library needs no Photos access. Read-only folders aren't supported for now (user decision): their saves fail with a message instead of keeping edits in the app. "Save to Photos" always means Apple Photos and asks only to add; nothing is ever exported or imported into a folder library. Adding the RAW with its edit to Photos in one change (`PHContentEditingOutput(placeholderForCreatedAsset:)`) works for a RAW and a RAW+JPEG pair (docs/spikes/files-library.md).
- 2026-11-29: The tone curve runs in Display P3, not sRGB (user question on color spaces). `CIColorCurves` clamps each channel to 0…1 in its color space, so in sRGB it clipped P3 colors (saturated green lost 20% of its chroma, teal 22%). P3 holds everything the display and our P3 exports show; grays curve exactly as before (same transfer curve and white point), and a curve's white point still caps highlights above 1. Extending the sRGB curve past its ends was tried and dropped: it let highlights escape a faded white point. Old edits with a curve look slightly more saturated in strong colors; render goldens re-recorded. The working space stays Core Image's extended linear sRGB: extended range already carries wide-gamut values, and the HSL and color-wheel kernels work in Oklab.
- 2026-11-29: Match camera JPEG (user request): `CameraMatch` fits the tone and color sliders to the JPEG the camera embedded in the RAW, per photo, and applies the result as a preset ("Camera JPEG match"), so it's ordinary slider values with Amount and undo, and nothing new goes in the recipe. It's the offline `tuneLookToEmbeddedJPEG` moved into EditorCore: coordinate descent on mean ΔE2000 of 8×8 blocks at 320 px, starting from the camera's look (`SourceInfo.cameraLook`), with a small cost per control moved (more for per-hue HSL, which only fits this photo's colors). Blocks are averaged in linear light before converting to Lab, so a trial converts about 1,000 blocks instead of 68,000 pixels (0.27 ms on the CPU in release); a trial is about 0.8 ms in all on an M4 Pro, and a fit takes 900–1,900 of them. Blocks the camera clipped don't count, so the fit keeps the RAW's highlight headroom. The decode is cropped to the JPEG's aspect ratio, and crop, geometry and the border don't take part. On the fixtures: A7R V ST 3.0 → 1.5 and 2.3 → 1.1, FL 1.65 → 1.63 (its preset was fitted to that file), X-T5 Nostalgic Neg. 17.0 → 1.5 (the RAW is about 1 EV darker than the JPEG, likely the camera's DR mode). Not for remote photos yet: the iPad doesn't have the file.
- 2026-11-29: Tests run by vertical slice, on a shared simulator pool (user request: several agents testing at once locked the Mac up; 22 simulators were booted, many leaked by killed runs, load average ~500). `just test-changed` (`scripts/test-changed.py`) maps the branch's changed files to the slices that cover them (EditorCore unit, RAW, model, sanitizer tiers; an app build; UI tests aimed at the changed screens) and runs them one at a time, booting a simulator only for app screen changes; `just check` stays the full run before a merge to main or a release. Every simulator comes from a machine-wide pool (`scripts/lib/simpool.py`): 3 slots shared by every worktree, a run waits its turn, simulators are reused (no create/delete per run), and a detached guard plus a sweep at every start shut down a run's simulators however it ends. Per-run `/private/tmp` folders replaced shared ones that concurrent runs deleted under each other, and the Mac UI tests hold a machine-wide lock for the mouse. See docs/TESTING.md.
- 2026-11-29: Report a Problem (user request: shake to report, and a Settings button): a GitHub issue, an email or a share, which the person sends themselves, so the app still sends nothing. `FeedbackReport` (EditorCore/Feedback) builds the issue link, email and text; `LogCollector` reads this launch's last 15 minutes from `OSLogStore` (our subsystem, plus other subsystems' errors and faults), filtering with a store predicate, since reading every entry took 9 s on a Mac against 1.5 s filtered. It reads in the background as soon as the sheet opens, with its progress in the sheet rather than the job tray, since the sheet is the only thing waiting on it. The `Log` loggers mark only values that identify nobody as public. iOS shakes come from a `UIWindow.motionEnded` override. No screenshot for now (user request): the Mac can't capture the Metal canvas without a Screen Recording prompt.
- 2026-11-29: Thumbnails in the library grid and the filmstrip are keyed to the photo, not to the library (user report: photos in the list rendered twice). `AppModel.libraryVersion` was bumped on every reload, and every tile's `.task(id:)` carried it, so any Photos change notification — including the ones that changed nothing, which arrive in bursts while photos are imported or iCloud syncs — re-fetched and re-decoded every thumbnail on screen; in a simulator import, five notifications re-rendered all seven photos each time. `PhotoAsset` now carries `modificationDate` (PhotoKit's own, a sidecar's write date in `FilesLibrary`, the recipe file's in `FolderLibrary`) and `thumbnailKey` is id + that date + `hasAdjustments`, so only a photo whose own image or edit changed is fetched again, and the key travels over the remote link with the asset. Switching libraries or falling back from an empty RAW album also loaded the grid twice (`album`'s `didSet` reloaded, then the caller reloaded); `selectAlbum` now changes it quietly and the caller loads once.
