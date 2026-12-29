# Calibrating the camera looks

The built-in Sony Creative Looks and Fujifilm film simulations are ordinary slider values. `just calibrate-looks` works them out: it renders many RAWs in every look the way the camera would, and fits the sliders until the app's own render comes as close as it can. No Sony or Fujifilm data ends up in the app, only slider values.

```sh
just calibrate-looks sony          # photos, fit and report (about 6 minutes, half of it downloading)
just calibrate-looks fujifilm fit  # one step: photos, fit or report
just calibrate-looks fujifilm-on-sony  # the Fujifilm looks for Sony photos
```

Results land in `build/looks/<camera>/`: `compare-*.png` (camera, built-in preset and new preset side by side) and `presets.swift`, to paste into `SonyLooks.swift`, `FilmSimulations.swift` or `FilmSimulationsOnSony.swift`.

## How it works

1. **A model of the camera** turns any RAW into a picture in *every* look, so each scene stands in for ten or fourteen photos.
   - **Sony** (`sony.py`): an ARW stores the parameters of all the camera's looks. The module reads them from the file and applies them.
   - **Fujifilm** (`fuji.py`): openly licensed measurements of an X-T5 by the LightCraft project, for the eleven color simulations. Acros, Monochrome and Sepia were measured for this script from X100VI photos.
2. **Photos** (`calibrate.py photos`). `scripts/looks/cameras/<camera>.json` lists RAWs with their addresses and hashes: CC0 files from [raw.pixls.us](https://raw.pixls.us), photos people shared under Creative Commons on [discuss.pixls.us](https://discuss.pixls.us), and this repo's `Fixtures/`. Each one shot in a known look is rendered by the model and compared with the camera's own JPEG inside it, which is the proof the model can be trusted. **No fit ever uses these photos**; they only score it.
3. **Scenes** (`scenes.py`). Few RAWs of any one camera can be found, but the light in a scene doesn't depend on the camera. `scenes.npz` holds the colors of 137 varied CC0 photos by all sorts of cameras as light. `chart.py` writes them, and a chart of 442 regular colors, into the sensor data of one real uncompressed RAW of the camera being calibrated. The app's decoder and the camera model then both see 137 scenes as that camera would have.
4. **Fit** (`calibrate.py fit`). `grade.py` repeats the arithmetic of `GradeGraph` in NumPy, exactly enough to follow every slider's slope, and climbs to the lowest CIEDE2000 from twelve starting points. Every slider has a small cost, so few sliders pull against each other and a preset's Amount fades it evenly. The app has the last word: every score below is from its own render, and the script stops if the two disagree.
5. **Hold out.** The fit is repeated three times, each time without a third of the scenes, and scored on those. If "held out" were much worse than "new", the preset would have learned its scenes instead of the look.

**Which camera the looks are for.** Apple's decoder makes some bodies a little brighter or darker than others. The Sony looks aim at the α7R V and 7CR, the Fujifilm ones at the X-T5. On the other bodies tested, the same presets come out 0 to 2.8 L* darker (Sony) or 0 to 4 L* brighter (Fujifilm); a nudge of Exposure by up to 0.35 EV evens that out.

**Light and white balance.** Presets leave white balance as shot, and that already evens out the color of the light. Sony cameras also change a look's colors a little in warm light (below about 4100 K). That moves a look by 0.6 to 1.6 ΔE2000 on average (VV2: 2.5, BW and SE: 0), so the presets use the daylight version.

**Exposure.** Presets aim for the plain look. What the camera does to one photo (Dynamic Range Optimizer, D-Range Priority, DR200/400) isn't part of it; "Match camera JPEG" covers that. Fujifilm photos taken at DR200 or DR400 come out of Apple's decoder 7 to 15 L* too dark, in any look or none. They are listed (`decodesDark`) but not counted.

## Results, December 2026

Mean ΔE2000 to the camera; about 1 is a just-visible difference side by side. Refitted on 29 December 2026, when Highlights, Shadows, Vibrance and the HSL mixer changed (see the Decisions log in `docs/DESIGN.md`).

- **Scenes**: the colors spread over what each of the 137 scenes has, which counts strong, rare colors as much as common ones. It is the harder test.
- **Real photos**: the same for photos by the cameras the looks are for (7 by α7R V and 7CR, 4 by X-T5), which no fit saw.

| Look | Scenes: no preset | fitted | held out | Real photos |
| --- | ---: | ---: | ---: | ---: |
| ST | 2.4 | 0.94 | 0.97 | 0.76 |
| PT | 2.2 | 0.92 | 0.92 | 0.74 |
| NT | 3.3 | 0.85 | 0.87 | 0.65 |
| VV | 3.6 | 1.09 | 1.13 | 0.86 |
| VV2 | 7.2 | 1.34 | 1.38 | 1.01 |
| FL | 8.0 | 1.16 | 1.21 | 0.92 |
| IN | 9.5 | 1.19 | 1.23 | 0.83 |
| SH | 13.4 | 1.01 | 1.05 | 0.80 |
| BW | 13.2 | 0.46 | 0.49 | 0.36 |
| SE | 18.6 | 0.78 | 0.80 | 0.70 |
| Provia | 3.0 | 1.17 | 1.21 | 0.92 |
| Velvia | 3.8 | 1.31 | 1.38 | 1.15 |
| Astia | 3.0 | 1.12 | 1.20 | 0.88 |
| Classic Chrome | 5.2 | 1.11 | 1.15 | 0.92 |
| Classic Neg. | 7.2 | 1.33 | 1.38 | 1.06 |
| Nostalgic Neg. | 4.3 | 1.16 | 1.21 | 0.97 |
| Pro Neg. Hi | 3.8 | 1.18 | 1.24 | 0.96 |
| Pro Neg. Std | 4.1 | 1.09 | 1.15 | 0.89 |
| Eterna | 4.9 | 0.98 | 1.04 | 0.84 |
| Eterna Bleach Bypass | 8.6 | 1.10 | 1.13 | 0.75 |
| Reala Ace | 3.2 | 1.13 | 1.18 | 0.80 |
| Acros | 13.3 | 0.51 | 0.54 | 0.57 |
| Monochrome | 13.3 | 0.47 | 0.51 | 0.54 |
| Sepia | 17.3 | 1.03 | 1.09 | 1.07 |

Grays land at 0.5 to 0.9 and everyday skin, foliage and sky at about 1 to 1.5. The stubborn colors are strong magentas, purples and bright pinks (3 to 5), and bright sunlit greens (2 to 3).

**What the sliders can't do.** More scenes, more starting points and cheaper sliders no longer change these numbers by more than 0.03, so this is what the app's controls can reach. A smooth free-form color table fitted the same way gets to about 0.3. A control like Lightroom's Calibration, which turns and stretches the three primaries, would bring the hardest looks (held out) to 0.85 for FL, 0.98 for Nostalgic Neg., 0.97 for Classic Neg. and 1.04 for VV2.

**Vibrance.** Fitted with Core Image's old Vibrance (up to version 1.0.18), the Fujifilm looks came out about 0.1 closer: Provia 1.05 on scenes, now 1.17; the Sony looks are within 0.05 of before. Lowered, the old Vibrance took vivid colors toward gray first, which is how a camera eases its strongest colors into range, and the fits used it for that (−15 to −22 in every simulation). The new one, like Lightroom's, mutes dull colors first. Putting back only the old Vibrance makes up the whole difference (Provia 1.06); the old tone math or HSL mixer makes up none of it.

**How close the references are to the cameras' JPEGs** (mean ΔE2000): 0.4 to 1.3 for the α7R V and 7CR, 0.7 for FL, 0.8 to 2.5 for most other Sony bodies; more where Dynamic Range Optimizer worked hard. 0.7 to 1.0 for the X100VI series in twelve simulations, 2.0 for the one X-T5 JPEG.

Not checked against a real JPEG, for lack of one: PT, VV2, IN, SH, BW and SE (the same arithmetic as the others with their own tables; Sepia's tint was measured on an α7 V), and Acros and Monochrome without a color filter.

## Fujifilm looks on Sony photos

Every photo can use every look, but two cameras' RAWs of one scene don't decode to the same colors or brightness. The Fujifilm presets made for an X-T5 were about ΔE 2 off on α7R V photos. So each film simulation has a second version, fitted to Sony RAWs. The app shows one preset, and `Preset.fitted(to:)` picks the version by the photo's make, per photo in bulk edits. Every other camera gets the X-T5's version.

`cameras/fujifilm-on-sony.json` fits them: Sony's RAWs and photos, Fujifilm's looks. No photo exists of one scene by both cameras in every look, so the reference is computed. The same chart written into a RAW of each gives the matrix from what the α7R V's sensor reads to what the X-T5's would, and the Fujifilm model takes it from there. The matrix includes 0.28 EV (0.24 to 0.33 over the scenes): what separates the two sensors when Provia on one is as bright as ST on the other.

| Look | Scenes: X-T5's preset | Sony version | held out | Real α7R V and 7CR photos: X-T5's preset | Sony version |
| --- | ---: | ---: | ---: | ---: | ---: |
| Provia | 2.1 | 1.09 | 1.14 | 2.0 | 0.93 |
| Velvia | 2.3 | 1.25 | 1.32 | 2.3 | 1.12 |
| Astia | 2.0 | 1.04 | 1.13 | 1.9 | 0.91 |
| Classic Chrome | 2.0 | 1.01 | 1.08 | 1.8 | 0.78 |
| Classic Neg. | 2.2 | 1.30 | 1.37 | 1.9 | 0.93 |
| Nostalgic Neg. | 2.1 | 1.10 | 1.17 | 1.9 | 0.86 |
| Pro Neg. Hi | 2.1 | 1.10 | 1.17 | 2.0 | 0.90 |
| Pro Neg. Std | 2.0 | 1.05 | 1.09 | 1.8 | 0.85 |
| Eterna | 1.9 | 0.96 | 0.98 | 1.7 | 0.70 |
| Eterna Bleach Bypass | 2.1 | 1.00 | 1.04 | 1.9 | 0.70 |
| Reala Ace | 2.2 | 1.07 | 1.11 | 1.9 | 0.88 |
| Acros | 1.5 | 0.45 | 0.46 | 1.4 | 0.30 |
| Monochrome | 1.5 | 0.41 | 0.43 | 1.4 | 0.28 |
| Sepia | 2.0 | 0.96 | 1.03 | 2.0 | 0.95 |

Over the whole picture, 29 photos by other Sony bodies go from 1.7 to 1.35 on average. The α7 IV is the exception: Apple's decoder makes it 1 to 2 L* darker, so it goes from about 0.9 to 1.7. A nudge of Exposure fixes that, as with the Sony looks.

## Adding a camera

For another Sony or Fujifilm body, copy its brand's file in `scripts/looks/cameras/`, and set `bodies` and `template` (one uncompressed RAW from it).

For a camera without a model, its own JPEGs are the reference:

1. Put the camera on a tripod in steady daylight, with a scene of many colors: a color chart if you have one, skin, foliage, sky, fabrics.
2. Set a fixed white balance and manual exposure, f/5.6 to f/8 (no dark corners), and turn off Dynamic Range Optimizer, D-Range Priority, Active D-Lighting or the like.
3. Shoot RAW+JPEG or RAW once in every look. Repeat with a few scenes: with one, there's nothing to hold out and the fit leans on that scene's colors.
4. Add `scripts/looks/cameras/<camera>.json` with `"model": "jpeg"`, the `looks`, which of them are `monochrome`, and one sample per RAW: `name`, `file` (in the cache folder), `look` and `scene`.
5. Run `just calibrate-looks <camera>`.

The same series from an α7R V would settle the six Sony looks above. Add those RAWs to `sony.json` with their `look`, and `photos` compares them.
