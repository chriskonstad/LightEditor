# App Store listing (draft for review)

The first release is **iPhone and iPad only**; the Mac version follows later. Character limits are Apple's; counts are for the text as drafted. Repository: https://github.com/chriskonstad/LightEditor (MIT).

## Identity

| Field | Value | Notes |
| --- | --- | --- |
| App name | **LightEditor** if available, else **LightEditor RAW** | App Store names are unique; "LightEditor" was taken when the record was created, so try it again first. |
| Home-screen name | LightEditor | `CFBundleDisplayName`. Apple allows a shorter display name when it's clearly the same app. |
| Bundle ID | `com.chriskonstad.lighteditor` | One record for iPhone, iPad and Mac (universal purchase). |
| SKU | `lighteditor` | Internal only; already set when the record was created. |
| Primary category | Photo & Video | |
| Secondary category | Graphics & Design | Optional. |
| Price | Free | No in-app purchases, no ads. |
| Platforms | iPhone (including iPhone Duo), iPad (Mac later) | Minimum iOS and iPadOS 27. Duo layout needs a build made with the iOS 27.1 SDK. |
| Copyright | `2026 Chris Konstad` | Shown on the store page. |

## Subtitle (30)

> Open-source RAW photo editor

28/30. No price words, "free" included: App Review rejected the first Mac submission for "Free RAW editor, open source" (guideline 2.3.7, 2026-11-11). The description is the place to say it's free.

## Promotional text (170)

> Free, open source and always subscription-free, now built for iPhone Duo. Edit RAW photos with precise color tools and on-device AI. No account, no tracking.

157/170. Promotional text can change any time without a new build.

## Keywords (100 bytes)

```
camera,dng,arw,raf,proraw,lut,preset,color,grading,film,mask,retouch,hsl,duo,remove,subscription
```

96/100. Words in the name and subtitle (light, editor, raw, open, source, photo) already count, and price words like "free" aren't allowed, so they're left out. No competitor or camera-brand trademarks ("Lightroom", "Fujifilm", "Sony"): App Review rejects those in keywords (guideline 2.3.7).

## Description (4000)

```
LightEditor is a free, open-source RAW photo editor for iPhone, iPhone Duo and iPad, made for quick, color-focused edits on the road. It will always be free of subscriptions: no subscription, no in-app purchases, no account, no ads, no tracking. Your photos never leave your devices.

YOUR PHOTOS LIBRARY IS THE LIBRARY
LightEditor edits the photos already in Apple Photos. Originals stay untouched: every edit is saved non-destructively, syncs through iCloud Photos, and can be reverted at any time, in LightEditor or in Photos.

PRECISE, FAST TOOLS
• RAW decoding with Apple's latest RAW engine, for supported cameras and iPhone ProRAW. JPEG and HEIC work too.
• Light: exposure, contrast, highlights, shadows, whites and blacks, with Auto, Clarity, Texture and Dehaze.
• Color: white balance, vibrance, saturation, and an 8-band HSL mixer.
• Grade: color wheels for shadows, midtones and highlights, film looks, vignette and grain.
• Detail: noise reduction and sharpening applied to the RAW itself.
• Tone curve, crop, straighten, perspective and auto-straighten.
• Sliders stay smooth while you drag, even on large RAW files.

LOCAL ADJUSTMENTS AND AI, ON YOUR DEVICE
• Masks: linear and radial gradients, brush, luminance and color ranges.
• One-tap AI masks for the subject, people and the sky, or tap any object to select it.
• Remove distractions with heal, clone and AI removal. The most realistic mode fills the area with an on-device diffusion model.
All AI runs on your device. Nothing is uploaded.

EDIT MANY PHOTOS AT ONCE
• Copy and paste edits, choosing exactly which settings to paste.
• Bulk edit a selection: set values, or adjust each photo by an amount.
• Presets with an Amount slider, film-inspired looks, .cube LUTs, and import of XMP presets.

EDIT YOUR IPHONE'S PHOTOS ON YOUR IPAD
Traveling with an iPhone and an iPad? Your iPhone can share its library straight to your iPad over a direct, encrypted Wi-Fi link. No internet or router needed, and no cloud in between.

BUILT FOR IPHONE DUO
Unfold iPhone Duo and LightEditor turns into an iPad-class editor. Turn it sideways for the photo and the full set of tools side by side, or hold it upright for a big photo over a roomy panel. Fold it and you're back to the one-handed phone editor.

DESIGNED FOR TOUCH
Pull away from a slider for fine control, double-tap to reset, press and hold to compare, and drag the before/after split. Every slow task shows its progress in a job tray and can be cancelled.

PRIVATE BY DESIGN
LightEditor collects no data at all: no analytics, no crash reporting, no accounts, no servers.

FREE AND OPEN SOURCE, FOREVER
LightEditor is free, and it will always be subscription-free. The full source code is on GitHub under the MIT license, so anyone can read it, check what it does, report issues or contribute:
https://github.com/chriskonstad/LightEditor

Requires iOS or iPadOS 27.
```

About 2,300/4,000. Check before publishing:

- "XMP presets" is fine; don't add "Lightroom" in the description's first lines either. Naming another product only to say you import its format is usually accepted, but it's safer to leave out.
- The Fujifilm-style presets are described as "film-inspired looks", without the trademarked names.

## What's New (first release)

```
First release. Thanks for trying LightEditor!
```

## What's New (1.0.1)

No camera-brand names here either, as for the keywords.

```
• Camera looks: start an ARW or RAF edit from the look the camera shot it with, including the camera's own look adjustments. Ten new built-in looks for ARW cameras, one fitted to the camera's own JPEG.
• Apply each photo's own camera look to many photos at once, or copy and paste it.
• Fixed: saving an edit with Dehaze or Clarity could fail on iPhone with "The image couldn't be decoded". These saves now use less than half the memory.
• "Save edit now" goes ahead of any bulk edit that's running.
• Faster saves, and bulk edits about 17% faster on iPhone.
```

## URLs

| Field | Required | Draft |
| --- | --- | --- |
| Privacy Policy URL | Yes | https://github.com/chriskonstad/LightEditor/blob/main/docs/app-store/privacy-policy.md |
| Support URL | Yes | https://github.com/chriskonstad/LightEditor/issues |
| Marketing URL | No | https://github.com/chriskonstad/LightEditor |

## App Privacy ("nutrition label")

Answer **"No, we do not collect data from this app."** Result: **Data Not Collected**.

Why that's accurate, under Apple's definition (collection means transmitting data off the device so that you or a third party can access it beyond servicing the request in real time):

- No analytics, crash reporting, advertising or third-party SDKs. The app has no third-party code at all.
- No servers and no network calls to the internet. The only networking is the optional device-to-device link between the user's own devices, which is direct, end-to-end encrypted, and never reaches the developer.
- Photos are read and written through PhotoKit, on device. iCloud Photos sync is Apple's, under Apple's privacy policy, not the app's.
- Tracking: **No**. `PrivacyInfo.xcprivacy` declares no tracking, no tracking domains and no collected data types.

## Age rating

Answer **None / No** to everything. Expected rating: **4+**.

| Question | Answer | Notes |
| --- | --- | --- |
| Violence, sexual content, nudity, profanity, horror, drugs, alcohol, tobacco, gambling, contests, mature themes | None | |
| Medical or treatment information | No | |
| Unrestricted web access | No | No web views or browser. |
| User-generated content shared with others | No | Photos are only exported by the user through the system share sheet. |
| Messaging or chat | No | |
| Advertising | No | |
| Loot boxes / in-app purchases | No | |
| Parental controls / age assurance | No | |

The diffusion model could in theory produce unexpected imagery, but only inside a small masked area, from a fixed "empty background" prompt, never from user text. That doesn't count as user-generated or AI-generated content in the questionnaire's sense. Mention it in the review notes anyway (below).

## Export compliance

`ITSAppUsesNonExemptEncryption` is `NO` in the build, so App Store Connect won't ask per build. The app's only encryption is CryptoKit (Apple's OS) for the device-to-device link: Curve25519 key agreement and ChaCha20-Poly1305. Apple's guidance treats encryption that is only "within the Apple operating system" as not needing documentation. If App Store Connect asks, the answers are: uses encryption, yes; proprietary or non-standard algorithms, no; standard algorithms instead of or in addition to Apple's OS, no. **Decision / check:** confirm this reading yourself; this isn't legal advice. France sometimes needs a separate declaration for apps that encrypt user data; Apple's export-compliance help page covers it.

## License agreement (EULA)

Apple's standard EULA, plus the Stable Diffusion use restrictions, which the model's license (CreativeML Open RAIL-M, paragraph 5) requires every user to be bound by. The app also asks once, before the first "LaMa + diffusion" removal, and shows every license under Settings › Licenses. Custom EULA text for App Store Connect (App Information › License Agreement), if you want it there too:

```
This app is licensed under Apple's Standard Licensed Application End User License Agreement (https://www.apple.com/legal/internet-services/itunes/dev/stdeula/), with one addition:

The "LaMa + diffusion" removal feature uses the Stable Diffusion 1.5 inpainting model, licensed under the CreativeML Open RAIL-M license (https://huggingface.co/spaces/CompVis/stable-diffusion-license). By using that feature you agree to that license's use-based restrictions (paragraph 5 and Attachment A), which are included in the app under Settings > Licenses.
```

## App Review notes

```
LightEditor is a RAW photo editor that works on the photos in the device's Photos library. No account or login is needed.

To try it: grant Photos access, pick any photo in the library grid, and drag the sliders. Edits save automatically when you leave the photo, and Photos > Revert restores the original.

AI removal: in the editor, open Retouch, choose Remove, and paint over an object. "LaMa + diffusion" runs a Stable Diffusion inpainting model on device with a fixed built-in prompt, only inside the painted area. Users can't enter prompts or generate images. Choosing it the first time shows the model's license (CreativeML Open RAIL-M) to agree to. All licenses are under Settings (gear icon in the library).

Remote editing (optional) needs two devices on iOS or iPadOS 27: on an iPhone, open Devices and turn on "Let nearby devices edit this library"; on an iPad nearby, open Devices and pick the iPhone under Nearby. It uses a direct peer-to-peer Wi-Fi link (Bonjour + Network framework), which is why the app asks for Local Network access.

Background processing: when the user applies an edit to many photos (Select, then Paste, Adjust or Preset) or imports several files, the job keeps running if they leave the app, as a BGContinuedProcessingTask with the system Live Activity showing its progress. It only starts from that user action, and uses background GPU on supported devices for the renders.

The app makes no internet connections and collects no data. It's free and open source (MIT): https://github.com/chriskonstad/LightEditor
```

**Check:** the steps above use the labels in the current UI; confirm them against the build you submit.

## Screenshots

See [screenshots.md](screenshots.md).

## Mac listing (1.0.2, the first Mac version)

Same app record (universal purchase). The description swaps the iPhone Duo and iPad sections for a "Made for the Mac" one; keywords swap "duo" for "desktop". Review notes point to LightEditor › Settings for licenses.

```
LightEditor is a free, open-source RAW photo editor for the Mac, iPhone and iPad, made for quick, color-focused edits. It will always be free of subscriptions: no subscription, no in-app purchases, no account, no ads, no tracking. Your photos never leave your devices.

YOUR PHOTOS LIBRARY IS THE LIBRARY
LightEditor edits the photos already in Apple Photos. Originals stay untouched: every edit is saved non-destructively, syncs through iCloud Photos, and can be reverted at any time, in LightEditor or in Photos.

PRECISE, FAST TOOLS
• RAW decoding with Apple's latest RAW engine, for supported cameras and iPhone ProRAW. JPEG and HEIC work too.
• Light: exposure, contrast, highlights, shadows, whites and blacks, with Auto, Clarity, Texture and Dehaze.
• Color: white balance, vibrance, saturation, and an 8-band HSL mixer.
• Grade: color wheels for shadows, midtones and highlights, film looks, vignette and grain.
• Detail: noise reduction and sharpening applied to the RAW itself.
• Tone curve, crop, straighten, perspective and auto-straighten.
• Sliders stay smooth while you drag, even on large RAW files.

LOCAL ADJUSTMENTS AND AI, ON YOUR MAC
• Masks: linear and radial gradients, brush, luminance and color ranges.
• One-click AI masks for the subject, people and the sky, or click any object to select it.
• Remove distractions with heal, clone and AI removal. The most realistic mode fills the area with an on-device diffusion model.
All AI runs on your Mac. Nothing is uploaded.

EDIT MANY PHOTOS AT ONCE
• Copy and paste edits, choosing exactly which settings to paste.
• Bulk edit a selection: set values, or adjust each photo by an amount.
• Presets with an Amount slider, film-inspired looks, .cube LUTs, and import of XMP presets.

MADE FOR THE MAC
A sidebar for your library, albums and edit history, a filmstrip under the photo, and keyboard shortcuts for undo, copy and paste edits, before/after and moving between photos. Every slow task shows its progress in a job tray and can be cancelled.

PRIVATE BY DESIGN
LightEditor collects no data at all: no analytics, no crash reporting, no accounts, no servers.

FREE AND OPEN SOURCE, FOREVER
LightEditor is free, and it will always be subscription-free. The full source code is on GitHub under the MIT license, so anyone can read it, check what it does, report issues or contribute:
https://github.com/chriskonstad/LightEditor

Requires macOS 27.
```

## What's New (1.0.2)

```
• Now on the Mac too, free like the iPhone and iPad version.
• Faster: photos open about a quarter faster, and saving or sharing a photo again right after saving it is about 6× faster.
```


## What's New (1.0.3)

```
• Zoom and pan everywhere: pinch and move two fingers to zoom in and look around while you crop, retouch or remove objects, and while you draw, move and resize masks or adjust them.
• Crop while zoomed in for precise corners.
```

## What's New (1.0.4)

```
• Presets and imported LUTs sync automatically through iCloud to your iPhone, iPad and Mac.
• Manual lens corrections: distortion, color fringing and lens vignetting, on top of the lens's built-in profile.
• Choose the size and quality of the image each photo saves to your library.
• AI object removal with diffusion now works on iPhone.
• Fixed: a TIFF could fail to reopen with "Couldn't read".
• Fixed: ProRAW previews could be cropped.
```

## What's New (1.0.5)

The first bullet is iPhone and iPad only, so it says so: the Mac version uses these same notes.

```
• Edit straight from Photos on iPhone and iPad: open a photo in Photos, tap Share, then LightEditor, and it opens in the editor on the original RAW. No finding it again in your library.
• Photos you save or export now keep the original's capture date, camera, lens and exposure details. Where the photo was taken is still left out.
• Fixed: an edit saved to your library had no capture date or camera details of its own, so other apps could sort it by the day you edited it.
```

## What's New (1.0.6)

Shared by iOS and the Mac, so the Mac-only bullets say so.

```
• Borders and watermarks for exports and shares: a border in any color, padding to shapes like 4:5, and a text or logo watermark (PNG, PDF or SVG) you can drag, resize and turn right on the photo. The photo saved in your library stays clean. "Last used" puts back the border or watermark from your last photo.
• Depth masks: select by distance from the camera, measured on your device. Tap the photo to pick a distance, a tone or a color for range masks.
• Four-corner perspective: drag four corners onto a building, sign or painting to straighten it.
• Tabs in a more familiar order: color grading now sits in Color, and the new Effects tab holds film LUTs, vignette and grain.
• Colored sliders show what they do, like which way a hue shifts.
• Color wheels open large, with exact Hue, Saturation and Luminance sliders.
• Choose the background behind the photo: dark, black, gray or white.
• The mask overlay hides while you adjust, so you can see the effect.
• On the Mac, open a photo straight from Photos: Share › Edit in LightEditor, or Image › Edit With › LightEditor.
• Fixed: vignette and grain could show outside the photo.
• Fixed: on smaller iPhones the paste sheet could hide its Paste button.
• Fixed: on the Mac, sliders now work with VoiceOver, and the photo's name in the toolbar is no longer cut off.
```

## What's New (1.0.7)

Shared by iOS and the Mac. The shake bullet says where shaking applies.

```
• Edit RAWs in a folder: add any folder from Files and edit the photos in it in place, with the same tools as your library. Each edit is saved next to the photo as a small .lightedit file, so it travels with the photo.
• Send a folder's work onward: export edited copies to your library, to another folder or to share — or add the RAW itself to your library with its edit attached, so you can keep editing it there.
• Match camera JPEG fits the tone and color sliders to the JPEG your camera made for that photo. It arrives as ordinary slider values, so you can dial it back or carry on from it.
• Report a Problem: shake your iPhone or iPad, or open it from Settings; on the Mac it's in the Help menu. You see everything it collects and send it yourself, so the app still sends nothing on its own.
• The tone curve now works in Display P3, so strong greens and teals keep their color instead of flattening out.
• Fixed: a photo that is also in a shared album was listed twice in the library.
• Fixed: a RAW opened from your library could fail to open, saying it got an unreadable copy.
• Fixed: any change to your library reloaded every thumbnail on screen. Now only the photos that actually changed reload.
```

## What's New (1.0.8)

Shared by iOS and the Mac.

```
• Fixed: on screens that can show HDR, the editor could show bright highlights that saved photos can't hold, so thumbnails and exports looked overexposed next to it. The editor now shows exactly what gets saved. For a photo edited before this update, open it and bring Whites or Highlights down until the bright areas look right.
```

## What's New (1.0.9)

Shared by iOS and the Mac, so iPhone/iPad-only items say so.

```
• Four-corner perspective no longer auto-crops your photo — straighten it first, then cut only if and how you want in Crop & Rotate.
• Horizontal and vertical stretch sliders in Crop & Rotate to refine proportions after perspective corrections.
• Watermarks can now be placed in the border and frame space too, with seven quick font presets plus every font installed on your device.
• Tap the photo to hide all controls for full-screen viewing, press and hold the photo for before/after comparison, and reach Undo and Redo directly from the editor bars.
• Fixed: library thumbnails on iPhone and iPad could stay on a blurry low-resolution stand-in; tiles now retry until sharp and show a loading indicator while sharpening.
• Fixed: dragging the border slider on RAW photos could flash or jump.
• Fixed: missing or evicted AI-mask cache files no longer interrupt rendering.
• Fixed: zooming past 40% on high-resolution RAW photos stays sharp and stable without memory crashes or edge artifacts.
• Fixed: batch exports and shares on iPhone and iPad keep the screen awake and continue through standby and background transitions instead of failing mid-batch.
```

## What's New (1.0.10)

Shared by iOS and the Mac, so iPhone-only items say so.

```
• Gray interface: choose Gray in Settings › Editor › Interface, or from the editor's More menu, for neutral surroundings that make color and brightness easier to judge.
• Edit with your iPhone held sideways: the photo stays large on one side, with the tools beside it (iPhone).
• Undo now sits next to Redo at the top of the editor (iPhone).
• If the app ever quits while applying a photo's edit, that photo reopens safely without the edit, and you choose whether to restore or discard it.
• If a photo can't be read, the app now tries another copy from your library.
• Fixed: with Button Shapes turned on in Accessibility, the editor's bars could overflow and push controls off screen (iPhone).
• Fixed: a RAW shared from Files could open a different photo with the same name.
• Fixed: TIFFs with several pages now open at full resolution.
• Fixed: an edit deleted or changed in another app no longer comes back from an unsaved draft.
• Fixed: some LUTs and imported presets with invalid values could crash the app.
```

## What's New (1.0.11)

Shared by iOS and the Mac, so touch-only items say so.

```
• Tone curve: tap or click to add a point, and points no longer jump when you grab them.
• Touch and hold the tone curve, then drag, to add and place a point in one go (iPhone and iPad).
• Double-tapping an empty part of the tone curve no longer resets it. Use Reset curve instead.
• Fixed: swiping over the tone curve changed the curve instead of scrolling the panel (iPhone and iPad).
```

## What's New (1.0.12)

Shared by iOS and the Mac.

```
• Color tone curves: separate Red, Green and Blue curves next to the RGB one, for color casts, faded shadows and film looks.
• Luma curve: changes brightness while keeping hue and saturation.
• Pick a tone from the photo: tap the crosshair by the tone curve and drag over the photo. A loupe shows what you're on and the curve marks its tone. Then drag the handle up or down to brighten or darken just that tone.
• Imported Lightroom presets now bring their color curves along. Import a preset again to add them.
• The whole tone curve now fits in the panel on every screen size.
• Fixed: dragging a tone curve point, especially one at either end, could miss it or add a second point.
```

## What's New (1.0.13)

Shared by iOS and the Mac, so touch-only items say so.

```
• The tone picker's loupe sits above your finger, moves with it and picks what's under the loupe, so your finger never covers the tone you're choosing (iPhone and iPad).
```

## What's New (1.0.14)

Shared by iOS and the Mac.

```
• Masks and Retouch now show your photo as you cropped it, straightening and perspective included. Before, they went back to the whole photo.
• Masks stay on the same part of the photo when you change or remove the crop.
• A new gradient mask starts in the middle of the crop, and a handle the crop leaves out of view waits at the edge so you can drag it back.
• Moving a Detail slider no longer starts a full decode for every value it rests on, so the photo catches up with the latest one sooner.
• If a Detail change can't be shown, the photo stays open with a note and you keep editing, instead of the photo closing.
• Folders: changes from iCloud Drive or other apps are gathered into one reload, instead of reloading the grid for every file.
• Fixed: an edit that couldn't be saved still looked saved. It now stays unsaved, so Save edit now, or leaving the photo, tries again.
• Fixed: AI masks and Retouch Remove spots that came from pasting, Match previous, a preset or undo could stay unanalyzed.
• Fixed: saving to your library or exporting with a size limit made a tall crop of a wide photo smaller than the size you chose.
• Fixed: reverting a photo while its edit was still saving could bring the edit back.
• Fixed: a bulk edit that failed or was cancelled could leave its thumbnails spinning.
• Fixed: zoomed in, a part of the photo that couldn't be drawn was tried again forever, and "Loading detail" never went away.
• Fixed: sharing or saving the same photo twice at once could hand over the wrong image.
• Fixed: a preset's Amount also scaled the size and quality it saves to your library with.
• Fixed: changes kept in case the app quits could be thrown away by mistake, and ones with brush or gradient masks stayed after they were saved.
• Fixed: in a folder, a failed save always blamed the folder's permissions. It now says what went wrong, such as a full disk.
• Fixed: in a folder synced with iCloud, an edit made with a newer version of the app could be replaced from a device with an older one.
• Fixed: if the app quit while a folder's thumbnails were loading, they could all show unedited until each photo was edited again.
• Fixed: a RAW and its JPEG copied into a folder together could get different numbers, pairing the new RAW with an older JPEG.
• Fixed: when editing another device's library, a cancelled request could wait for the next connection and then run anyway.
```

## What's New (1.0.15)

Shared by iOS and the Mac.

```
• Fixed: Rotate in Crop didn't turn the photo. Each tap now turns it a quarter turn, and your crop, straightening and perspective turn with it. The turn stays with the edit.
• The button that switches a crop between portrait and landscape has its own icon, so it isn't mistaken for Rotate.
• With a keyboard, Command-R and Option-Command-R rotate the photo from any tab (Photo menu).
```
