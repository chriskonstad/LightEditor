# UI Spec

This spec comes from the mocks at https://claude.ai/artifact/RWe7rQCDhk5K45MKNW6h1U. Where the mocks and this file disagree, this file wins.

## Visual language

- **Interface: Dark · Gray** (a per-device viewing preference, default **Dark** so existing users see no change; never part of an edit, preset or export). It lives in Settings › Editor next to Background, the iPhone More menu, the iPad/Mac view bar's Background menu, and the Mac's Photo menu, and switches live without closing the open photo.
- **Dark UI (default)**, a neutral, dim surround:
  - Ground `#0E0F11`
  - Panels `#141518` and `#1A1B1F`
  - Dividers `#23252A`
  - Text: primary `#ECECEC`, secondary `#9DA1A8`
  - Accent: amber `#E8A33D` (text on amber `#1A1206`); destructive red `#FF453A`
- **Gray UI (opt-in)**, strictly neutral grays (`R = G = B`, no tint) pushed as close to 18% middle gray (`#767676`, `L* = 49.6`) as WCAG 2.1 AA (≥ 4.5:1) allows for primary, secondary and amber accent text, using light text and the dark system appearance so system menus, alerts and keyboards never flash white next to the photo:
  - Ground `#666666` (`L* = 43.2`, library grid, iPhone panel, sheet backdrop)
  - Panels `#626262` (`L* = 41.6`, bars, sidebar, inspector, filmstrip, popovers) and recessed cards `#565656` (`L* = 36.6`, grouped rows, tiles, chips)
  - Dividers `#7C7C7C` (`L* = 52.0`)
  - Control wells and slider tracks `#424242` (`L* = 28.0`)
  - Text: primary `#FFFFFF`, secondary `#E6E6E6`
  - Accent: amber `#FFE654` (text on amber `#1A1206`); destructive red `#FF665E` on dark-red well `#361717` (5.66:1, unmistakably red)
- **One accent:** amber, used for selection, primary actions, slider fill and progress.
- **System font** (SF). Use tabular numerals for all values.
- **Native controls** where a system control fits: segmented tab pickers, standard sheets and menus. Editing sliders and color wheels are custom (see "Adjusting values"), because the system slider can't do fine adjustment, hold-to-compare or double-tap reset.
- **Touch targets** are at least 44 pt on iPhone and iPad.

## Canvas background

- The color around the photo in the editor is a viewing preference, kept on each device and never part of the edit or an export: **Black**, **Dark** (`#0E0F11`), **Dark gray** (`#333333`), **Mid gray (18%)** (`#767676`, neutral 18% gray in linear light, for judging exposure), **Light gray** (`#BDBDBD`) and **White**.
- Until the user explicitly picks a background, it follows the Interface setting (**Dark** → Dark `#0E0F11`, **Gray** → Mid gray 18% `#767676`). An explicit Background choice always wins.
- It's under **Background** in the iPhone More menu, the iPad/Mac view bar, the Mac's Photo menu, and Settings › Editor. The change shows at once.
- Nothing from an edit draws outside the photo: vignette, grain, dehaze and the clipping and mask overlays stay inside it at any zoom, pan and crop. (The crop overlay still dims the uncropped frame around the crop box.)

## Shared behaviors

- **Open a photo:** show the embedded preview instantly, then swap in the RAW 9 render when it's decoded.
- **Open failure:** if the original still can't be opened after refetching and PhotoKit's image-data fallback, hide the preview and overlays behind a clean `"Couldn't open photo"` message with an amber **Try Again** button that clears cached copies and retries.
- **Unreadable saved edit:** if a photo's stored LightEditor edit can't be decoded (damaged data or a newer format), open the original and show an inline warning notice explaining that leaving keeps the saved edit while new edits replace it.
- **Job tray:** a pill in the toolbar showing a spinner and job count. Tapping it opens a popover listing each job with a label, progress bar and cancel.
  - **Open question:** is the pill always visible, or only while jobs run? The current mock shows "No jobs running" on the Mac.
- **RAW-stage changes** (Detail tab): the status reads "Re-decoding RAW 9", a thin progress line runs under the photo, and the old render stays on screen until the new one is ready.
- **Compare:** a toggle shows the original with a "Before" badge. On Mac, the `\` key does the same (Lightroom convention).
- **Copy edits:** shows a brief toast, "Edits copied · Paste on any photo".
- **Undo/redo:** every committed slider change is one step. Undo and redo show a toast naming the step, e.g. "Undid Exposure +0.50".
- **Reset:** a section's Reset resets it to defaults. If the photo already had edits in that section when it was opened, Reset is a menu: "Back to when opened" or "Reset to defaults". The More menu has "Back to when opened" for the whole photo. Each is one undoable step.
- **Safe open (crash recovery):** if a previous foreground launch (or an in-flight save render) quit unexpectedly while a photo was open with edits (not when killed while idle in the background or quit cleanly), reopening that photo shows the unedited original with no stored edit or draft applied and a banner at the top of the control panel (iPhone and iPad portrait) or inspector (iPad landscape and Mac): *"LightEditor quit unexpectedly while this photo was open, so it opened without its edits. Restore or discard them, or start editing from the original to replace them."* with **Restore edits** (amber capsule) and **Discard** (dark bordered capsule). Leaving the photo without acting leaves its stored edit untouched and keeps safe mode for the next open; **Restore edits** re-applies the edit (re-arming the crash guard first); **Discard** removes the draft and reverts any stored edit; making a new edit dismisses the banner and starts from the original, replacing the earlier edit on save. In a Files folder library, a photo whose edited grid preview previously crashed falls back to its unedited thumbnail until its edit changes or is discarded.

## Adjusting values

Every editing slider and color wheel behaves the same way:

- **Drag** for coarse changes. Movement is relative to where the finger lands, so touching a control never makes the value jump.
- **Fine adjustment (Nitro-style):** while dragging a slider, pull the finger above or below the track. The thumb turns blue with a "Fine" label (one tenth of the movement); pull further for "Finer" (one fortieth, purple). Coming back to the track resumes coarse movement from the current value. On the Mac, hold Option.
- **Color wheels:** drag anywhere on a wheel to move the puck relatively. A quick drag moves it with the finger; a slow, deliberate one moves it down to a quarter as far, so precision needs no special gesture. On the Mac, hold Option for a tenth. For exact values, open the wheel (see Color) and use its sliders.
- **Double-tap** a slider or wheel to reset it to its default.
- **Press and hold** a slider or wheel to see the photo without that setting. A "Without exposure" badge shows until release.
- Bipolar sliders fill from their default position (a small tick), not from the left end.
- **Colored tracks** show what moving a slider does, where the effect has a color: Temperature runs blue to amber, Tint green to magenta, Saturation and Vibrance gray to the full spectrum, Exposure, Highlights, Shadows, Whites, Blacks and grade Luminance dark to light. In the HSL mixer, Hue runs from the band's neighbor on one side, through its own color, to the neighbor on the other (Green: yellow, green, aqua), Saturation from gray to the band's color, and Luminance from a dark to a light shade of it. Mask sliders use the same tracks. A colored track shows the default as a tick and no fill; other sliders keep the amber fill.
- Only horizontal drags start on a slider; vertical swipes scroll the panel.

## Zoom

- Zoom and pan work in every mode: the tabs, Masks, Retouch and Crop.
- **Two fingers** pinch to any zoom between Fit and 800%, and move together to pan; the photo follows the fingers. A "NN%" label shows while zooming (and on double-tap). 100% means one original pixel per screen pixel.
- **Double-tap** toggles Fit and 100%, except where taps are a tool's (Retouch, and the brush, object and color masks).
- **One finger** pans when zoomed in, wherever no tool takes it: in Crop it moves the crop box, and in Retouch and the mask brush it paints.
- On the Mac, a trackpad pinch zooms and two-finger scrolling (or a scroll wheel) pans.
- The zoom carries over between tabs and modes. Crop shows the uncropped photo, so when a crop, straighten or perspective makes that a different frame, the zoom goes back to Fit on the way in or out; Masks and Retouch leave out the border, so with one it does the same there.
- Past what the 2560 px preview can show, the canvas renders the full-size RAW (only the visible area).
- The iPad/Mac view bar has Fit and 100% plus the current percentage.

## Compare

- **Before/after toggle:** the whole photo shows the original with a "Before" badge (`\` on the Mac).
- **Split:** a draggable divider, original on the left and edit on the right, with Before and After labels. It starts in the middle of what's on screen, and works at any zoom: the divider stays put in the view while the photo zooms and pans under it. On the photo, tap the compare button for split; press and hold it to see the whole photo before. "Split" is also in the iPad/Mac view bar and the iPhone More menu.

## iPhone — Editor

From top to bottom:

1. **Top bar.** Back ("Library", dropping to a chevron when space is tight) on the left; the filename in the middle, or the re-decode status while one is running; Undo, Redo and the More menu on the right.
2. **Photo** (about 40% of the height). Overlays: a histogram (top right), the camera and decoder badge "A7R V · RAW 9" (bottom left), and the compare toggle (bottom right).
3. **Progress line.** 2 pt, visible only during a re-decode.
4. **Tab picker:** Presets · Light · Color · Effects · Detail · Masks · Finish. Presets come first because they set the sliders in the other tabs, which stay adjustable afterwards (imported .cube LUTs set the Film LUT and its amount instead). The tabs and their sections follow Lightroom's order, which is also roughly the order edits are applied in (see "Grade order" in DESIGN.md). Tab order doesn't change the result: the pipeline order is fixed, whichever control was touched first. The editor opens on Light. Where the names don't fit (the iPhone, and the iPad and Mac inspector) it shows icons, with the current tab's name underneath.
5. **Tab content:**
   - **Light:** an Auto button, then Exposure, Contrast, Highlights, Shadows, Whites, Blacks; a Presence section (Clarity, Texture, Dehaze); and the tone curve.
     - **Tone curve:** chips pick the curve: RGB, Red, Green, Blue or Luma (a menu when they don't fit); an edited curve's chip has a dot, and the other edited curves show faintly behind the current one. RGB, Red, Green and Blue work as in other editors; Luma changes brightness without changing hue or saturation. Drag a point to move it (it doesn't jump to the finger; the ends only move up and down). Drag the line itself to add a point there and move it in one go, as in Lightroom; tap to add a point where you tap, or touch and hold anywhere and then drag to add and place one. Drag a point well past the top or bottom, or double-tap it, to remove it; "Reset curve" clears the current curve. A swipe that starts away from the line and its points scrolls the panel, since the graph fills most of it on an iPhone; the line takes touches only within about 13 pt, narrower than a point's 22. With a mouse, dragging empty space adds a point too.
     - **Tone picker:** the crosshair button beside the chips. Drag over the photo to find a tone: a loupe sits above the finger, always at the same distance, and moves with it. What's under the loupe is magnified and picked, with the tone's value; it stops at the photo's edges (on the Mac it's centered on the pointer). Meanwhile a dashed line and a ring follow on the curve. Lift, and a handle stays there: drag it up or down to brighten or darken that tone on the current curve, reading "10% → 28%" (320 pt of travel covers the whole range, finer than the graph). Dragging the ring on the graph does the same. Picking alone changes nothing; the first drag adds the point, as one undo step. The pick carries over between curves, and clears when a setting that comes before the curves changes. Two fingers zoom and pan, "Done" (or Escape) closes it, and so does leaving the Light tab.
   - **Color:** Temperature (shown in K) and Tint, Vibrance and Saturation, then the HSL mixer with a Color · Hue · Saturation · Luminance picker:
     - **Color:** a row of 8 hue swatches (Red, Orange, Yellow, Green, Aqua, Blue, Purple, Magenta). The selected swatch drives three sliders: hue, saturation and luminance, on colored tracks (see "Adjusting values").
     - **Press and hold** a swatch, or any HSL slider, to see which parts of the photo that band affects: its colors stay and the rest turns dim gray, with a "Showing blues" badge.
     - **Hue, Saturation or Luminance:** Lightroom's layout, with all 8 colors for that one property.

     Then **Color grading**, as in Lightroom's Color panel: four color wheels (Shadows, Midtones, Highlights, Global): a 2×2 grid, or one row of four when the panel is at least 560 pt wide. Under each wheel, its name with a chevron and a readout ("211° · 29 · L −8", or "Neutral"). Drag a wheel for a quick change. Tap it, or its name, to **open** it:
     - A row with a back chevron ("All wheels" where it fits; Escape on a keyboard) and chips for the four wheels, so you can switch without going back; an edited wheel's chip has a dot in its color. When the chips don't fit (large text), they become a menu.
     - The wheel, large, with a crosshair and a dashed ring at the current strength. Beside it (iPhone, and panels at least 560 pt wide) or above it (the iPad landscape and Mac inspector, and accessibility text sizes): **Hue** (0–359°, on a rainbow track), **Saturation** (0–100, gray to the hue) and **Luminance**. Hue and Saturation edit the same point as the wheel and fine-adjust like every slider. Raising Saturation from zero uses the hue last shown, so a neutral wheel keeps the hue you chose. Double-tap Hue or Saturation to reset the wheel; press and hold to see the photo without it.
     - The open wheel fits the iPhone panel without scrolling.
     
     Then Blending and Balance.
   - **Effects:** the creative stages, in the order they're applied: a Film LUT picker and Amount; Vignette (Amount, Midpoint), applied after the crop; Grain (Amount, Size).
   - **Detail:** an info note ("Detail runs in the RAW 9 decoder…"), then Noise reduction, Color noise, Sharpness and Detail, Moiré reduction and the Lens corrections switch (the camera's lens profile). Below, **Manual Lens Corrections**: Distortion (positive fixes barrel, negative pincushion; the frame stays filled), Red/cyan fringe, Blue/yellow fringe (lateral chromatic aberration) and Lens vignetting, with its Midpoint once it's set. These grade without a re-decode; distortion and fringing show outside Masks and Retouch, like perspective.
   - **Masks:**
     - With no masks yet, a grid to create one: Subject, Sky, People, Background, Object (tap to select), Brush, Linear gradient, Radial gradient, Luminance range, Color range, Depth range (when the build bundles the depth model). AI masks are amber.
     - Otherwise:
       - The mask list. Each row shows its icon, name, adjustment count and a show/hide eye, with a menu for Duplicate and Delete; "+ New" adds a mask. Press and hold a row to see that mask's overlay until release, whatever the "Show overlay" toggle says.
       - The selected mask's parts. Each part shows its operation (+ add, − subtract, ∩ intersect), name and AI status (Analyzing…, or why nothing was found), with a menu for Combine, Invert and Delete; "+ Add" adds a part with any operation.
       - The selected part's settings:
         - Brush: Paint/Erase/Move, Size, Feather, Flow.
         - Subject, Sky, People, Background and Object: a "Move and resize" switch. While it's on (or the brush is on Move), the photo shows the part's move box instead of its own tool, and a moved part gets "Reset position and size". Picking another part turns it off. An AI part can be moved once it's analyzed.
         - Luminance range, Color range and Depth range: **tap the photo to pick**. Luminance centers its range on the tapped tone, Depth on the tapped distance (keeping the range's width), and Color picks the tapped color. Luminance has Dark end, Bright end and Smoothness; Depth has Near, Far and Smoothness over a near-to-far bar. The depth map is measured once per photo ("Measuring depth" in the job tray, "Analyzing…" on the part); a tap before it's ready says so.
         - Radial: Feather, Angle.
         - Luminance: a gradient bar plus Dark end, Bright end, Smoothness.
         - Color: a picked-color swatch plus Range.
       - A "Show overlay" toggle, Amount, and the local sliders: Temperature, Tint, Exposure, Contrast, Highlights, Shadows, Whites, Blacks, Clarity, Texture, Dehaze, Saturation, Vibrance.
       - The overlay hides itself while you adjust, as in Lightroom. It shows while the selection is made or refined, and the first change to Amount or a local slider hides it so the effect is visible; the toggle turns off to match. It comes back when you go back to the selection: a brush stroke or tap, moving a gradient, a part or brush setting, adding, deleting, inverting or combining a part, or picking a mask or part. Turning the toggle on by hand keeps the overlay on while you adjust, until you refine the selection again; turning it off keeps it off until you turn it back on. This is view state, not part of the recipe.
     - On the photo, which stays cropped, straightened and corrected as in the other tabs. Masks are stored on the original, so changing the crop later leaves them on the same part of the photo. A new gradient starts in the middle of the crop. At Fit, a handle that the crop leaves outside the view waits at its edge, so it can be dragged back in. The photo zooms and pans as in the other tabs, for detailed masks and to judge local adjustments up close:
       - Linear gradient: lines at the start (solid), middle (dashed) and end (dotted), with handles to move either end or both. Drag the photo away from the handles to pan; pinch or double-tap to zoom.
       - Radial gradient: the ellipse and its feather ring, with center and edge handles. Panning and zooming as for the linear gradient.
       - Brush: one finger paints, with a size cursor (red while erasing); two fingers pinch to zoom and drag to pan, and a second finger cancels a stroke in progress. As in Retouch, the brush stays the same size on screen, so zooming in paints finer.
       - Object and color: tap to add to the selection or pick the color; drag to pan and pinch to zoom.
       - Move box (brush on Move, or "Move and resize" on, issue #9): a dashed frame around what the part selects. Drag inside it, or its middle handle, to move the part; drag the corner handle to resize and turn it at once (snapping to right angles); drag the right or bottom side's handle to stretch it. It follows the finger on the cropped, straightened photo. Painting or tapping afterwards lands under the finger, and a moved part's edge continues past the frame, so a sky or subject the frame cut off stays cut off.
       - The selected mask is tinted red when the overlay is on.
   - **Finish:** what frames the cropped photo, shown on the photo and in every save and export:
     - A caption first: "For exports and shares. The photo saved in Photos stays without a border or watermark." Border and watermark are output settings, not part of the look: they show in the preview, exports and shares, not in the image saved to Photos or in presets, and copy and paste as their own group.
     - **Border:** Width and Extra bottom (for a gallery or instant-film look), both a share of the photo's short edge so the border looks the same at any size; Color chips White · Black · a system color picker; Canvas chips Fit · 1:1 · 4:5 · 9:16 · 3:2 · 2:3, which pad the frame to that shape (e.g. 4:5 for Instagram) without cropping the photo. The section's Reset clears the border and the watermark.
     - **Last used border** and **Last used watermark** buttons (under the Border header and the Watermark switch) apply the border or watermark last used on any photo, as one undo step. Each shows only when there's one saved that differs from this photo's. What's on a photo when the Finish tab opens, and every change made there, becomes the last used; a part that's off is never saved, so opening a plain photo doesn't forget it.
     - **Watermark** switch, off by default. When on: a Text · Logo switch. Text: an empty text field, focused ("Your watermark, e.g. © Your Name"); there's no default text, and an empty watermark draws nothing. Logo: "Choose Logo…" opens the file picker for PNG, JPEG, HEIC, TIFF, PDF or SVG (an SVG is converted to a vector PDF); once chosen, a thumbnail, the file's name and "Replace…". Then a 3 × 3 position grid with the position's name, color chips White · Black · picker (text only; a logo keeps its colors), and Size (Height for a logo), Angle, Opacity and Margin sliders. The watermark sits on the photo, inside its margin; long text and wide logos shrink to fit, and a logo keeps its aspect ratio.
     - **On the photo**, while the Finish tab is open, the watermark has a dashed frame: drag it anywhere (it snaps to the photo's center lines; the grid then reads "Placed by hand" and Margin hides), drag the corner handle to resize and turn it at once, or pinch and rotate on a touch screen; it snaps to right angles. Double-tap straightens it, and tapping a grid cell puts it back on the grid. Text and vector logos are set at the export's pixel size, never scaled as bitmaps; turned watermarks are drawn at twice the size and scaled down with Lanczos.
     - Masks, Retouch and Crop show the photo without its border; the histogram leaves the frame out.
   - **Presets:** 3-column grids of tiles rendered live from the current photo, in three sections:
     - Presets: Original and the built-ins.
     - Fujifilm film simulations.
     - My presets, plus "Import…". Saving a preset ("New preset") takes the look only: never Crop, Detail, the saved image size, or the border and watermark.

     There is also an Amount slider. When a Fuji photo records the film simulation it was shot with, a "Shot as Classic Chrome · Apply" banner tops the tab, and that tile carries a camera badge. Below it, for any RAW on this device, "Match camera JPEG" fits the Light, Color and grading sliders to the camera's own JPEG (a job in the tray, with a spinner on the row while it runs) and applies the result like a preset, "Camera JPEG match", with the Amount slider.
6. **Bottom bar:** Copy edits · Crop · Retouch · Export (accent), shortening labels or dropping to icons on narrow widths and large text so nothing overflows. Undo and Redo sit together in the top bar on iPhone (and stay together in the bottom bar on the iPad stacked editor).

**Retouch mode** (the Retouch button in the bottom bar or view bar) keeps the zoom (see "Zoom"). One finger paints (a tap on a spot selects it); two fingers pinch to zoom and drag to pan, and a second finger cancels a stroke in progress. The brush stays the same size on screen, so zooming in paints finer. It replaces the tabs with:
- a Remove · Heal · Clone picker and a hint;
- Brush size;
- for Remove, the engine for new removals: "LaMa + diffusion" (the default when the build includes it), "LaMa · full resolution" or "LaMa · fast";
- for a diffusion spot, **Try another** for a different variation;
- the selected spot's type, engine (changing it refills the spot), status ("Filling from the full-resolution original…" while AI runs, then what filled it) and Delete;
- Show spots, a spot count, Clear all and Done.

On the photo (cropped, as in the tabs):
- paint to add a spot, or tap a spot to select it;
- spots show as ovals, with amber for the selected one;
- heal and clone spots show a dashed source circle you can drag. The source can be on a part that was cropped away; at Fit its circle then waits at the view's edge.

**Crop mode** replaces the tabs with the crop tools. One finger moves the crop box or drags a corner; two fingers zoom and pan, and zoomed in, drags move the box by finer steps:
- aspect chips: Free, Original, 1:1, 4:5, 3:2, 4:3, 16:9, 65:24 XPan, Custom… (enter any width and height) and swap crop orientation (portrait ⇄ landscape crop; its icon is a rectangle turning, so it isn't mistaken for Rotate);
- Straighten (±45°) with an **Auto** button and, once used, an "Auto · Camera level" or "Auto · Horizon" badge. The slider then fine-tunes the found angle. Double-tap resets to 0 and turns Auto off;
- Vertical perspective and Horizontal perspective;
- **Four corners** ("On" when set) with "Set Corners…" / "Edit Corners…": the photo switches to how it was shot, turned the right way up (no perspective, straighten or crop), with four handles joined by an amber outline, a grid that follows the shape's perspective, and the outside dimmed. Drag the corners onto something that should be rectangular; a handle can't fold the shape over itself. "Apply" goes back to the crop tool with the shape made rectangular (its size follows the shape's sides); "Remove Corners" turns it off. The keystone sliders, straighten and crop then apply on top;
- Reset, **Rotate** and Done. Rotate turns the photo a quarter turn counter-clockwise on each tap; the crop box, aspect (Original stays Original), straighten, perspective and four corners turn with it, so nothing jumps. It's one undo step, and Reset undoes the turn with the rest of the crop. On the Mac, Photo ▸ Rotate Counterclockwise (⌘R) and Rotate Clockwise (⌥⌘R) work from any tab.

The photo shows the turned, corrected, straightened frame with the crop rectangle, corner handles, a fine square grid and the thirds, and the area outside the crop is dimmed.

## iPhone — Editor (landscape)

- Turning the iPhone to landscape left or landscape right (not upside down) switches the compact editor to a side-by-side layout while keeping the same view tree, Metal canvas, scroll position, active tab, undo history, open color wheel, crop/retouch mode and sheets intact without re-decoding the RAW.
- **Leading side:** the photo as large as possible (`PhotoCanvas` and the 2 pt re-decode progress line), bleeding the active canvas background (resolved from the interface theme unless explicitly chosen) into the leading, top and bottom safe areas so the Dynamic Island and home indicator sit cleanly without seams. Overlays (histogram, camera badge, compare toggle, split compare, Crop, Retouch and Masks) stay aligned to the photo frame.
- **Trailing column** (284–320 pt, ~41% of available width, separated by a 1 pt divider):
  1. **Top bar:** Back (dropping "Library" to a chevron when space is tight), filename or decode status, Undo, Redo and the More menu, bleeding the panel surface into the top and trailing safe areas.
  2. **Tab picker** (icon segmented control with the current tab's name below) and scrolling **panel content** (or **Crop** / **Retouch** tools when active). In compact height, the HSL mixer falls back to short labels (`Hue` · `Sat` · `Lum`), Presets use 2 columns, and an open color wheel caps at 152 pt so the full wheel fits on iPhone SE without clipping.
  3. **Bottom bar:** Copy edits · Crop · Retouch · Export (accent), adapting labels/icons via `ViewThatFits` so every control keeps ≥ 44 pt touch targets without clipping or overflow even with Bold Text, Button Shapes or AX5 text sizes, bleeding into the bottom and trailing safe areas.
- **Full screen:** tapping the photo hides the chrome, status bar and home indicator and shows the photo edge to edge across both safe areas.
- **Sheets:** Export, Saved image size, Paste, Bulk export, Devices and connection approval open at the `.large` detent in compact height so nothing clips in 375 pt height.

## iPad in portrait

The side-by-side workspace (filmstrip, photo with view bar, inspector) needs about 1100 pt, more than any iPad has in portrait. Below that width, including narrow Split View, the iPad uses the stacked editor: the photo takes the top half, and the tab picker, panel and bottom bar sit below, at most 680 pt wide and centered. Landscape keeps the workspace.

## iPhone — Library and bulk paste

- **Library grid:** 3 columns of square thumbnails with 2 pt gaps in portrait, switching to adaptive 110 pt columns when the iPhone rotates to landscape, and a "Today's import"-style album title.
- **Select mode:** Cancel / "N Selected" / Select All in the top bar. Selected tiles show an amber check; unselected tiles show a white ring.
- **Header chip:** "Copied: IMG_4821" whenever the clipboard holds a recipe.
- **Paste sheet** (medium detent):
  - Title: "Paste edits to N photos", with the subtitle "From IMG_4821 · copied just now".
  - A segmented control: "Set values" or "Adjust by (+/−)".
  - Checkbox rows for each paste group, all ticked except Crop: White balance, Light, Color and grading, Film LUT (.cube), Detail and noise ("Re-decodes, slower"), Masks ("AI masks re-detect on each photo"), Crop ("Per photo", off by default), Border and watermark ("For exports and shares", off by default; output settings, so this is how they spread to a batch).
  - A primary button: "Paste to N photos".

## Opening a photo from Photos (iPhone and iPad)

- In Photos, Share › **LightEditor** (the app row of the share sheet) opens that photo in LightEditor's editor, from a cold launch or with the app already running. The back button returns to the library as usual, and the status bar offers "◀ Photos".
- The share extension shows only a small card, "Opening in LightEditor…", while it hands off. If it can't, the card explains why and offers Close:
  - "This photo has no capture date, so LightEditor can't find it in your library. Open it from the LightEditor app instead."
  - "LightEditor couldn't be opened from here. Open the app and choose the photo there."
- Toasts in the app: "Your library has 2 identical copies · Opened one", "Couldn't find this photo in your library", and, with limited access, "LightEditor can't see this photo · Allow it in Settings › Privacy › Photos".

## iPad — Editor (landscape)

- **Toolbar:** back to the album, the job tray pill (center), then Copy, Paste, Compare and Export (accent).
- **Left:** a vertical filmstrip (84 pt tiles), with the current photo outlined in amber.
- **Center:** the photo, fit to the view.
- **View bar** under the photo: Fit · 100% · Show clipping · Split before/after · Background, plus "History · N steps" on the right.
- **Right inspector** (about 340 pt): the tab picker, then panel content. The mock shows the color wheels, Blending and Balance (now at the end of the Color tab), plus a Film LUT picker and Amount (now in Effects).
- **Job tray popover:** lists concurrent jobs, e.g. "Pasting edits to 6 photos · 2 left · 4 of 6 saved", "Re-decoding RAW 9 · IMG_4822", "Saving to Photos · IMG_4823 · waiting for earlier saves". While photos are queued, the pill reads "N photos left" instead of the job count.
- **Export sheet:** HEIC or JPEG; size as Full or 24/12/6/2 MP (only those smaller than the photo), each row showing pixel dimensions and an estimated file size; a quality slider; "Save to Photos" (a new photo next to the original) and "Render for sharing" (then a share link). Format, size and quality are remembered.
- **Saved image size** (More menu → "Saved image size…"): the size and quality of the image the edit saves to Photos, which is what Photos, iCloud and sharing use (the original keeps every pixel). "Use the Default" on follows Settings; moving either slider gives the photo its own. Maximum size is a slider from 1 MP to the photo's (cropped) size, whose right end is "Full size"; quality is 40–100%. File Size shows the setting's pixel size with an estimate (from a small sample, within about 20%), and the size of the image saved in Photos now ("Saves when you leave" while there are unsaved changes). "Make … the Default" copies the setting to Settings. The setting pastes as its own group, "Saved image size", off by default, so it can be copied to a batch. Settings has the default under "Saved Image" (the same two sliders, where the size slider's right end, past 100 MP, is "Full size").

## Mac — Editor

- **Toolbar:** sidebar toggle, the filename plus "A7R V · RAW 9", the job tray pill (center), then Copy, Paste, Compare and Export.
- **Sidebar:**
  - Library: All Photos, Recently edited, Favorites.
  - Albums.
  - History: a list of steps, newest first, with the current step highlighted. Clicking a step jumps to it, and a Snapshot button saves the current state.
- **Center:** the photo, with a horizontal filmstrip below it (72 pt tiles).
- **Inspector:** the tab picker, histogram, sliders for the active tab, and a Presets section with "Import .cube or XMP…".
- **Keyboard shortcuts** (proposed):

| Action | Shortcut |
| --- | --- |
| Copy edits | ⇧⌘C |
| Paste edits | ⇧⌘V |
| Before/after | `\` |
| Undo / redo | ⌘Z / ⇧⌘Z |
| Previous / next photo | ← / → |
| Fit / 100% | Z |
| Export | ⌘E |

- **Layout:** fluid. The window resizes, and the inspector stays at a fixed width.

## Not in D0

- Any sync or nearby-sharing UI. That comes in M4.

## Remote editing

- **Devices** (library toolbar, and "Edit Photos on Another Device…" on the first-run access screen) opens a sheet:
  - "Let nearby devices edit this library", a toggle for the device with the photos.
  - **Nearby:** devices sharing their library, each with Edit. Shows "Looking for devices…" while searching.
  - While connected, the sheet shows who is connected and Disconnect.
- **Approval:** both devices show a sheet: "Let iPad edit your photos?" or "Edit the photos on iPhone?", a large six-digit code, "Check that … shows the same code, then allow on both devices", and Don't Allow / Allow. After Allow it shows "Waiting for …" and Cancel until the other device answers.
- **Banner** above the library while connected: "Photos on iPhone" on the editing device and "iPad is editing this library" on the sharing device, each with Disconnect. While the link is down the editing device shows a spinner and "Reconnecting to iPhone… edits are kept here", and the editor shows a small "Reconnecting to iPhone · edits are kept" badge on the photo; the sharing device shows "iPad will reconnect".
- **Allowed devices** in the Devices sheet lists trusted devices with Forget. Trusted devices reconnect without the code.
- On the editing device, Import is disabled. Job tray entries for work done on the other device say so, e.g. "Saving edit to iPhone".

## Opening from Photos

- **iPhone and iPad:** Share › Edit in LightEditor opens the photo's original in the editor.
- **Mac:** Share › Edit in LightEditor, or Image › Edit With › LightEditor (also Finder's Open With), opens the library photo in the editor. The edit saves to the library photo as usual; the file Photos hands over isn't changed.
- A photo with no capture date can't be matched: a toast (Mac) or the extension's card says to open it from LightEditor instead.

## Folders in Files (M5)

- **Library picker** (iPhone: the album menu; iPad and Mac: the sidebar): **Photos** with its albums, then **Folders**, listing each added folder by name with its location ("iCloud Drive", "On My iPhone", "SD Card", a share's name), then "Add Folder…". A folder's albums are All Photos, RAW, Recently Edited and its subfolders.
- A folder that can't be reached (a drive that isn't plugged in) is dimmed with "Not available"; tapping it explains why and offers Locate… and Remove. Swipe or right-click › Remove Folder forgets it, and never deletes anything.
- Grid tiles that aren't downloaded yet show a small cloud badge. Opening one downloads it as a job ("Downloading DSC01234.ARW").
- A folder that can't be written (some SD cards and shares) can be browsed and exported from, but leaving an edited photo shows the save's error in the job tray: "… can't be changed, so the edit can't be saved next to the photo."
- Import is disabled while a folder is the library; files are managed in Files.
- The first-run Photos access screen also offers "Edit RAWs in a Folder…" and the folders added before, so Files works without Photos access.
- A photo opened with a Lightroom edit toasts "Started from the Lightroom edit · 3 settings skipped".
- **Export sheet** (one photo or a selection, from any library): Format, Size and Quality as now, then:
  - **Save to Photos** (an edited copy), **Save to Files…** (one photo) or **Save N Photos to a Folder…** (a selection), **Export to Share…**
  - For a photo in a folder: **Add to Photos, editable**, footer "Adds the RAW with this edit to Photos, where you can keep editing it. The file here stays as it is."
  - A footer under the copies: "Only the edited photo is shared, never the RAW or its edit."
- In Select mode the selection bar gains **Export** (the same sheet, for N photos).

## Report a Problem

- **Opening it:** shake the iPhone or iPad on any screen (a "Report a Problem?" alert first, with Report a Problem, Turn Off Shake to Report and Cancel, since a shake can be an accident); Settings › Feedback › Report a Problem…; or Help › Report a Problem… (Mac, and iPad with a keyboard). Settings › Feedback › Shake to Report a Problem (iPhone and iPad, on by default) turns the shake off.
- **Where:** a sheet over whatever is open on iPhone and iPad, including other sheets. On the Mac, its own window sized to fit, laid out as a dialog: the Problem / Idea picker, a text box, an Include box of checkboxes with Preview Report…, the note, then Cancel on the left and Share…, Email… and Open GitHub Issue (Return) on the right. Closing it any way discards the report, and the next one starts fresh; opening it while it's open brings it to the front.
- **The sheet:** Problem / Idea, a text field ("What happened, and what did you expect?"), then **Include** toggles, both on: App and Device Info (version, OS, device model, chip, memory, thermal state, language, and the screen, open photo's camera and decoder, Photos access and remote state), and Logs from the Last 15 Minutes (with "Reading…" and then a line count). Preview the Report shows the whole text exactly as it goes out. The footer says nothing leaves the device until it's sent.
- **Send** (a bar of three buttons pinned to the bottom, so it's in reach without scrolling): GitHub (a prefilled new-issue page: title from the first line, labeled bug or enhancement, the logs cut to the newest lines that fit in the link), Email (the system mail sheet with the full logs attached; with no Mail account, the default mail app without attachments), and Share (the report as a text file). No screenshot for now. The buttons wait until the logs are read, when they're included.
