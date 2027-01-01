# Testing

How LightEditor is tested, which command to run for which change, and how to read a failure. Everything here runs on a Mac with the repo's own fixtures; nothing touches a real Photos library.

## Which command

**While iterating, run `just test-changed` (`scripts/test-changed.py`).** It looks at what the branch changed since `main`, plus uncommitted and untracked files, and runs only the slices those files need, one after another, cheapest first, stopping at the first failure. `just test-changed --plan` says what it would run and why, and runs nothing. A simulator boots only for a change to the app's screens (`App/`, `UITests/`), and then only for the UI tests aimed at that change, on one iPhone SE. EditorCore never needs one: its logic is tested by `swift test` on the Mac.

**Before a merge to main or a release, run the full check: `just check` (`scripts/test-all.sh`).** It is also there whenever you want the whole picture before pushing a branch.

| Slice | Runs when the change touches… | What runs | Time (M4 Pro) |
| --- | --- | --- | --- |
| core | anything in `Packages/EditorCore/` or `Fixtures/` | `scripts/test-fast.sh`: unit tests, goldens, stored edits, property tests | ~5 s warm, ~40 s cold |
| raw | the RAW decoder, decode cache, lens corrections, auto straighten, Vision masks, camera looks, preview renderer, exporter, the RAW fixtures | the same, with the real-RAW tests (`EDITORCORE_RAW_FIXTURES`) | ~1.5 min |
| budgets | `Render/`, `Memory/`, the memory budget and preview-read tests, `memory-baselines.json` | `MemoryBudgetTests` alone on the 61 MP RAW (see Memory below) | ~20 s |
| models | inpainting, diffusion, depth, the model scripts | the LaMa, diffusion and depth model tests | ~40 s |
| thread | `Remote/`, `Jobs/`, or a diff with locks, `@unchecked Sendable`, `nonisolated(unsafe)`, dispatch queues, continuations or `Task.detached` | EditorCore under the Thread Sanitizer | ~1 min |
| memory | a diff with unsafe pointers, `Unmanaged`, vImage or pixel buffer base addresses | EditorCore under the Address and UB Sanitizers | ~1 min |
| scripts | `scripts/`, `justfile` | syntax checks (`zsh -n`, Python compile, `just --summary`) | 1 s |
| build | `App/`, `ShareExtension/`, a public API change in EditorCore; `project.yml`, `Config/` | `scripts/build.sh --ios-simulator` (`--mac` for Mac-only code, or shared code whose diff touches AppKit; all three platforms for the project) | ~3 min cold, seconds warm |
| ui | the app's screens, `UITests/` | `scripts/test-ui.sh` on an iPhone SE: the default-size screen walk (with screenshots) plus the classes aimed at the change, e.g. `EditorBehaviorTests` for the Finish panel, `JourneyTests` for the library and sheets, `InterruptionTests` for the models and app lifecycle, `RecoveryTests` for failed saves, decodes and bulk edits. The iPad mini too when the diff mentions size classes, iPads or landscape, or with `--ipad` | ~4–6 min |
| mac-ui | `App/Mac/`, `MacUITests/` | named, not run: the Mac UI tests take over the mouse. `--mac-ui` runs them | ~3 min |

The rules are one table at the top of `scripts/test-changed.py`. When you add a screen, a UI test class, or code with slow tests of its own, add its line there; a changed file no rule covers is listed as such. `--only <slice>` and `--add <slice>` narrow or widen a run, `--no-ui` compiles instead of booting a simulator, and `--base <ref>` compares with another ref (`--base HEAD`: only uncommitted work).

Each layer also runs by hand:

| Command | What runs | Time (M4 Pro) |
| --- | --- | --- |
| `scripts/test-fast.sh` | EditorCore unit tests, goldens and property tests. Prints only failures. | ~5 s warm, 1–2 min cold |
| `scripts/test-fast.sh --filter <regex>` | One suite or test, e.g. `--filter RenderGolden` | seconds |
| `scripts/test.sh --raw` | Unit tests plus the real-RAW tests on `Fixtures/`: decode, Vision masks, camera looks, RAW goldens, XCTest performance runs | ~1.5 min |
| `scripts/test-ui.sh` | UI audits, journeys, behavior, interruption, recovery and Gray interface tests on iPhone SE and iPad mini, sharded across pool simulators, with the thread checkers | ~6 min (`--quick`), ~12 min |
| `scripts/test-sanitizers.sh` | EditorCore tests under the Thread Sanitizer, then Address and Undefined Behavior Sanitizers (`--models` adds the AI-model tests) | ~1 min |
| `scripts/test-checkers.sh` | Behavior, interruption and tour UI tests with the Main Thread Checker and Thread Performance Checker in the app | ~6 min |
| `scripts/test-mac-ui.sh` | The Mac app's UI tests: editing, each tab's audit, the watermark, interruptions and opening from Photos, with the checkers (`--perf` adds the performance tests) | ~3 min |
| `scripts/test-all.sh` | All of the above side by side, with the AI-model tests, performance and memory budgets and the iOS device build, under a hang detector, with a summary (`--full` adds the landscape audits) | ~15 min |

A unit run that prints nothing for 5 minutes (`TEST_STALL_SECONDS`) is stopped as hung and lists the tests that started but never finished. Tests that set process-wide state (`RawDecoder.remote`, peer links) nest under the serialized `RemoteSuites`; put any new one there too, or it can deadlock other suites behind `RenderGate.fullSize`.

`just test-changed`, `just test-fast`, `just test-ui`, `just test-sanitizers`, `just test-checkers`, `just test-mac-ui` and `just check` wrap these scripts.

### Simulators

A booted iOS simulator is a few hundred processes, and several agents testing at once used to boot six each and leak them when a run was killed: 22 were once found booted, the oldest for a month, with the load average near 500. Every script that needs a simulator now leases one from a machine-wide pool (`scripts/lib/simpool.py`, through `scripts/lib/simulators.sh`):

- **Slots.** At most `LIGHTEDITOR_SIM_SLOTS` (3) LightEditor test simulators are booted at once, across every worktree. A run takes between one and the number it asks for (`UI_SIMS`, 3; `just test-changed` asks for 2) and otherwise waits its turn, first come first served, saying once a minute who holds the slots. `just sims` shows the pool.
- **Reuse.** Slot K of a device type is one simulator, "LightEditor UITest <device> · slot K", created once and shut down between runs, so a run pays neither for a first boot nor for `simctl create` and `delete`, which hung under load. Isolation comes from the tests: each starts from a fresh copy of the fixture library with `-ResetState YES`. `just sim-clean` deletes the idle ones (they're recreated on demand, and replaced when Xcode brings a newer runtime).
- **Bounded disk.** A pool simulator holds about 3 GB once booted with the app installed, and grows with every run (the tests' copies of the fixture library, the app's caches); with one per slot and device type, eleven of them once filled the disk. When a run releases its slots, the fixture-library copies its UI tests left in the test runner's tmp folder (about 85 MB a test) are deleted, a simulator still past `LIGHTEDITOR_SIM_MAX_GB` (5) is erased, and only the `LIGHTEDITOR_SIM_KEEP` (6) most recently used pool simulators are kept: older idle ones are deleted, then and at the start of the next run. `just sims` shows the pool's count and size.
- **No leaks.** A run's simulators shut down when it ends, however it ends: its exit trap stops its workers and releases its slots on success, failure or Ctrl-C, and a guard process, detached from the run's process group, does it within seconds if the run is killed outright (tried with `kill -9` mid-test: the simulator was shut down, the slot freed and the orphaned `xcodebuild` gone within 10 s). Every run first sweeps: slots whose owner is gone (or held over 3 hours) are reclaimed, pool simulators booted without a lease are shut down, simulators from the old one-per-run scheme older than 3 hours are deleted, and so are the `/private/tmp` work folders of runs that are gone.
- **Timeouts.** Every `simctl` call gives up after a few minutes instead of hanging, since CoreSimulator stops answering when the machine is overloaded.
- **One folder per run.** What a simulator reads and writes is under `/private/tmp/LightEditorUITests-<kind>-<pid>`, so runs in different worktrees don't delete each other's fixture libraries.

The pool never touches simulators you made yourself; `just sims` lists them separately. The Mac UI tests aren't simulators but take over the mouse, so they hold a machine-wide lock (`mac-ui`) the same way: a second run waits for the first.

### The parallel check and the hang detector

`scripts/test-all.sh` runs the performance budgets alone (they time the GPU), then everything else at once: unit, RAW and model tests, both sanitizer builds (each in its own `--scratch-path`), the iOS device build and the iOS UI shards. The Mac UI tests start once the unit and sanitizer stages are done, since they take over the mouse and were timing out under the full load. On this 14-core Mac the whole check takes about 15 minutes, and the iOS UI stage is most of that: about 25 simulator-minutes of tests, and running everything side by side makes each test 2–5× slower than it runs alone. Five minutes isn't reachable without dropping tests.

Every stage runs under `scripts/lib/watchdog.sh`: a stage counts as stuck when for its stall time its log hasn't grown and its whole process tree has used no CPU (a deadlock sits at 0% CPU; a quiet build doesn't). It's then stopped with every process it started, and reported as HUNG with its last output, within minutes, not at a 90-minute timeout. With `WATCH_SAMPLE` set, the stuck app is sampled first (`<log>.sample-<pid>.txt`); `scripts/test-mac-ui.sh` samples the app after a minute without test output. A UI query that never returns usually means the app's main thread is stuck, and the sample shows where. `scripts/test-fast.sh` applies the same rule by itself (`TEST_STALL_SECONDS`, 120 s) and lists the tests that started but never finished. Output alone can't tell: `swift test` hands on the tests' output in blocks when it goes to a file, so a slow, quiet stretch at the end of a run (the camera-match fits) shows no output until it's over.

`scripts/test-ui.sh` splits the tests into shards (each audit configuration, the journeys, behavior with interruptions and the Gray interface, and the recovery tests) and runs them on up to `UI_SIMS` (3) simulators leased from the pool and booted while the app builds. Each simulator works through the shards longest first, its own device type's first, and switches device type when those run out, reading the app's checker reports from its log before it shuts down. A shard with no progress for `UI_STALL_SECONDS` (120; the slowest single query seen under full load took 27 s) or past `UI_SHARD_LIMIT` (900) is stopped. A failed or hung shard is retried once, alone, after the rest, and the summary says so (the first try's log is `shard-N.first-try.log`), so a retried pass is visible rather than hidden. The hang the retries absorb so far was sampled (2026-11-28): the app's `Kernels.compiled` waited on a synchronous XPC reply from the simulator's Metal compiler service, which stopped answering while six simulators launched the app at once, so the editor never finished decoding. Run alone, the same shard passes. Compiling the kernels ahead of time into a metallib would avoid the runtime compile (and shorten a cold launch on devices); that's an open question in `docs/DESIGN.md`, not done.

Simulators read and write only under `/private/tmp/LightEditorUITests-*`: the repo usually lives in `~/Desktop`, which macOS guards with a privacy prompt that a simulator waits on silently (the library came up empty and the run stalled). The test runner gets its paths as `TEST_RUNNER_UITEST_*` variables, and results are copied back to `build/`.

## EditorCore unit tests

`Packages/EditorCore/Tests/EditorCoreTests`, run by `swift test`. Most are Swift Testing (`@Test`); `PerformanceTests` is XCTest for its `measure` baselines.

Tests that need something big are skipped unless it's there:

- `EDITORCORE_RAW_FIXTURES=<folder>` (`scripts/test.sh --raw` sets it to `Fixtures/`) runs the decode, Vision, straighten, camera-look, RAW golden and RAW performance tests.
- `Models/` (from `scripts/fetch-models.sh`) runs the real LaMa, diffusion and depth model tests (`DepthModelTests`; `DEPTH_CHECK=<folder>` also writes the fixtures' depth maps to look at). They take about 40 s, so `scripts/test-fast.sh` skips them unless you pass `--models`. A git worktree has no `Models/`; `scripts/test-ui.sh` links the main checkout's, or run `ln -s <main checkout>/Models Models`.

- `GLOW_CHECK=<folder>` makes `GlowCheckTests` write bloom and halation pictures to look at: a synthetic night scene (lamps of several sizes, a lit window, neon, a gray wall that isn't a light) and, with RAW fixtures, each RAW, in several settings. `GlowTests` checks the behavior itself.
- `GLOW_PROFILE=1` makes `GlowProfileTests` print what bloom and halation cost: the GPU time, passes and pixels of preview frames, a full-size tile and a 61 MP export, with and without them. Add `EDITORCORE_RAW_FIXTURES` to grade a real ARW, and `GLOW_PROFILE_ONLY=<variant>` with `CI_PRINT_TREE=4` to see one variant's passes.
- `FILM_CHECK=<folder>` makes `FilmCheckTests` render every film-stock preset on each RAW in `EDITORCORE_RAW_FIXTURES`, whole and as a 100 % crop, to look at. `FILM_CHECK_ONLY=<name>` picks one RAW, and `FILM_CHECK_SWEEP="<name>=<key>:<value>,…;…"` renders those settings instead of the presets. `FilmTextureTests` checks Softness and the grain's Roughness and Color.
- `LOOK_CALIBRATION` is set by `just calibrate-looks` (see [LOOK-CALIBRATION.md](LOOK-CALIBRATION.md)), which uses `LookCalibrationTests` to decode and render. `BuiltInLookTests` checks its results on every run: gray ramps stay in order, also at half Amount, blown highlights stay white, and hues don't jump or swap.

`MemoryGateTests` covers the memory gate (side by side when jobs fit, one at a time when they don't, priorities, cancellation, the last-resort timeout, nested work, optional work that won't fit) and `CrashReportTests` the activity trail and how the next launch tells a crash, running out of memory and a normal exit apart. Neither needs a device: they fake the footprint. Real peaks on a phone are logged against `MemoryCost`'s estimates (`log stream --predicate 'category == "memory"' --level debug`).

### Recipe format

The recipe is stored in every edited photo and must decode forever.

- `RecipeCompatibilityTests` pins the encoding. `Fixtures/recipe_v1_all_kinds.json` holds one of every value kind (scalars, wheels, curves, LUTs, crop with auto straighten, every mask shape, every retouch kind, a reset). The test checks that it decodes to the same recipe and that today's encoder writes the same bytes. If it fails, the encoding changed: bump `Recipe.currentSchemaVersion`, add a migration in `RecipeCodec`, keep the old file, and record the new version's (`EDITORCORE_RECORD=1`). It also checks that every older version has a migration and a fixture, and that the parameter catalog is consistent. The kitchen sink is the look only, so this also proves the look's stored form is unchanged; `Fixtures/recipe_v1_output_block.json` pins the separate `output` block (border, canvas, watermark with text and a logo) the same way.
- `StoredEditsTests` guards the past: `Fixtures/StoredEdits/<version>/` holds what each release wrote into people's photos, made by `scripts/freeze-stored-edits.sh <tag>` from that release's own code (1.0, 1.0.4 and 1.0.6 so far; the releases between wrote the same). Each holds one edit using everything that version could store, as recipe JSON and as the compressed adjustment data Photos keeps, plus that version's parameter list and defaults. The tests check that Photos would still hand us each version's edits (the format identifier); that decoding and saving again keeps every stored value (new fields may appear, none may go or change); that every parameter an old edit can hold is still one the app reads (a renamed key would decode and then be ignored); that no default changed (an edit stores only what you changed, so a new default changes every old edit that left that slider alone); and that each old edit still renders the same (`Goldens/stored-<version>.json`). The files are append-only, pinned by `StoredEdits/SHA256SUMS`. A deliberate change goes in `StoredEditsTests.intendedChanges` with its reason, never as a re-recorded file.

  When a stored-edit test fails after your change: you broke old edits, so fix the code, not the files. A lost or renamed value needs a decode of the old form (`decodeIfPresent` with the old default, or a step in `RecipeCodec.migrations` with a bumped `Recipe.currentSchemaVersion`); a changed default needs a migration that writes the old default into old edits that left it alone. After each release, `just freeze-edits v<version>` adds its folder; if no generator builds against it, the recipe API changed: copy `scripts/stored-edits/StoredEditGenerator.swift` to `StoredEditGenerator-<previous tag>.swift` and update the original to the new API (new value kinds, masks or output settings included, since `goldensHoldEveryKindOfValue` lists them). `goldensHoldEveryKindOfValue` makes the current-format goldens hold one of every value kind and mask shape: its switches have no `default`, so a new case doesn't compile until it's added. Each of these checks was tried against a deliberate break (a renamed watermark field, a changed format identifier, a changed default, a renamed key) and failed with its message.
- `RecipePropertyTests` runs codec, clamping and paste invariants on 200 seeded random recipes: round trips, Set-mode paste copies the source, paste never touches unselected groups, pasting twice equals once, paste groups partition the catalog. A failure names its seed; `RecipeGenerator(seed:)` rebuilds the case. New parameters are covered automatically.

### Render goldens

Rendering is a pure function of (original, recipe), so `RenderGoldenTests` grades a synthetic 96 × 64 chart (hues across, brightness up past 1.0, a gray ramp) with 21 recipes, one per tool area plus an "everything" case. Each result is averaged into 12 × 8 blocks and compared with `Fixtures/Goldens/<case>.json`: at most 0.01 difference per block channel and 0.002 on average, in linear light. That passes GPU-to-GPU float noise and fails on any visible change. `caseChangesTheChart` makes sure no case is a silent no-op.

`RawGoldenTests` does the same for each RAW in `Fixtures/` at 384 px, at a looser tolerance, to catch decoder changes (an OS update to RAW 9, a changed RAW-stage default) that would change how existing edits look.

On a mismatch the message names the worst block, and PNGs of the actual render and of the expected and actual grids are written to `build/test-artifacts/render-goldens/`. If the change is intended:

```sh
EDITORCORE_RECORD=1 scripts/test-fast.sh --filter RenderGolden    # synthetic chart
EDITORCORE_RECORD=1 scripts/test.sh --raw                         # also the RAW goldens
```

then review the JSON diff and commit it with the change. When you add a grading parameter or stage, add a case to `RenderGoldenTests.cases`.

### Performance

Two layers, because the Simulator and the Mac aren't the devices that matter (CLAUDE.md):

- **`PerformanceTests`** (XCTest `measure`) times decode, grade and export. Their baselines are meant to be recorded per device in Xcode; on a Mac via `swift test` they only print numbers. Device baselines are still to record (M1.11).
- **`PerformanceBudgetTests`** are coarse regression guards for local runs, enabled with `EDITORCORE_PERF_BUDGETS=1` (`scripts/test-all.sh` runs them as their own stage, after the parallel unit run, since GPU contention from the model tests made a 5 ms frame take 500 ms). Each prints a `BUDGET` line with the median of several runs and fails over a budget set at several times what an M4 Pro measures, with room for an M1: graph build on the slider path (0.2 ms, budget 5 ms), a 2560 px frame with a mask (7 ms, budget 60 ms), the recipe codec, and with RAW fixtures a cold preview decode (1.4 s idle, 6.5 s with the machine busy; budget 15 s) and a full-size HEIC export (7.3 s idle, 17 s busy; budget 40 s). They catch an accidental re-decode, a CPU fallback or a slow graph build, not a 10% slip; for that, measure on a device.

Each measurement is also compared with this Mac model's baseline in `Packages/EditorCore/Tests/perf-baselines.json`: more than 1.5× the baseline plus 2 ms fails, which catches much smaller slips than the budgets. The budgets also cover depth (a 1536 px depth map, 140 ms on an M4 Pro), a frame with depth, luminance and color range masks, a frame with bloom and halation at their widest (5 ms), and a finished frame with four-corner perspective, a border and a turned watermark. `just record-perf` records this Mac's baselines; do it on a quiet machine, and only after a change meant to move the numbers. A Mac model with no baseline only checks the budgets.

### Memory

iOS ends an app that passes its memory limit with no crash report, so memory gets guards of its own, in three layers. Each regression found so far read 15× to 1000× what it should have, so they're set to catch that, not a 10% slip.

- **What every frame reads, exactly** (fast tier): `PreviewReadTests` draws an edit with every stage on (`everything()`: every setting, curves, wheels, four kinds of mask with local clarity and dehaze, heal and clone spots, a straightened crop, a border) the way the canvas does, at Fit and zoomed in on a 61 MP frame, and counts the source pixels Core Image reads for each pixel shown (`regionOfInterest`): under 4 (Fit and 100%), under 16 at 50%. `ZoomedInRegionTests` holds the single-stage cases, and `fitNeedsAboutTheScreen` the size the canvas grades back at Fit. Masked dehaze without its guide and unbounded heal spots both fail here (19× and 17×).
- **What the heavy paths allocate, on a real RAW** (`MemoryBudgetTests`, `just test-memory`, alone in `scripts/test-all.sh` and `just test-changed`): opening, a frame at Fit, a screen of tiles and a frame at 100%, and a full-size save of `everything()` on the 61 MP α7R V fixture, each warmed up and then measured from a 1 ms footprint sampler. On a Mac Metal's buffers count in the footprint, as on an iPhone, but Core Image uses two to three times the memory (a save: 4.1 GB here, 1.2–1.4 GB on an iPhone 16 Pro), so these are compared with this Mac model's baseline in `Packages/EditorCore/Tests/memory-baselines.json` (more than 1.5× plus 128 MB fails; `just record-memory` records, only after a change meant to move them), with coarse ceilings on other Macs, and a 3 minute limit for a path that crawls.
- **Alarms in the app, checked by every UI test** (`MemoryAlarm`): a frame that reads more than 8× the pixels it shows and over 2 million in all (`PreviewRenderer.overdrawn`), memory climbing more than 15% of the limit (at most 1 GB) within a second beyond what jobs reserved (`MemoryClimb`), and a job rising half again and 256 MB past its reservation (`MemoryCost.isOverrun`). Each goes in the activity trail, so problem reports show it, and in the log as a fault in the `alarm` category. `scripts/test-ui.sh` reads the app's alarms from each simulator's log before it shuts down, like the checker reports, and fails the run on any, whatever test raised it; a canary launch (`-DebugMemoryAlarm`) proves alarms get through first. The simulator leaves GPU memory out of the app's footprint, so there the frame alarm is the one that fires; the climb and reservation alarms speak up on devices, in reports. `EditorBehaviorTests.testZoomingOutDrawsAtScreenSize` zooms a 61 MP RAW in and out twice and checks, through the canvas's Debug accessibility value, that no frame overdrew; with the 1.0.20 zoom-out bug put back it fails.

## Sanitizers and thread checkers

**Sanitizers** (`scripts/test-sanitizers.sh`): the EditorCore tests built with the Thread Sanitizer, then with the Address and Undefined Behavior Sanitizers. Swift 6 catches most data races at compile time, but not inside `@unchecked Sendable` types, `Mutex`-guarded state, `nonisolated(unsafe)` globals or C callbacks; the Thread Sanitizer catches those at run time, and any report fails the run even when every test passes. Its first runs found a race on `PeerLink`'s global heartbeat timing, which a test changed while other links read it (now per link), and, through the slower timing, a decline that the iPad could see as "Connection reset by peer" (now the declined side closes the link). A race depends on timing, so a clean run is evidence, not proof; the script runs in every `scripts/test-all.sh`.

**Thread checkers** (`scripts/test-checkers.sh`): the app with the Main Thread Checker (UI calls off the main thread) and the Thread Performance Checker (`libRPAC`: the main thread waiting on lower-priority work, a hang risk) loaded through `DYLD_INSERT_LIBRARIES` (`UITestConfig.makeApp` when `UITEST_CHECKERS=1`), while `EditorBehaviorTests`, `InterruptionTests` and `FeatureTourTests` drive it in a throwaway iPhone simulator. Both report to the system log, and the script reads the app's reports from the simulator's log afterwards and fails on any. First it launches the app with `-DebugCheckerViolation`, which breaks both rules once on purpose, and checks both reports arrive: a clean run means clean, not that the checkers never loaded. The Mac UI tests do the same on the Mac (`MAC_UITEST_CHECKERS=1`); macOS redacts the messages as `<private>`, so reports are counted by subsystem, and details need a run from Xcode with the checkers on.

## UI tests

`UITests/` (target `LightEditorUITests`, scheme `LightEditorUITests`), run by `scripts/test-ui.sh`.

`ScreenAuditTests` launches the app on a folder library (`-FixtureLibrary`, a fresh copy of one ARW and one JPEG from `Fixtures/` for each test) and walks the main screens: library, Settings, Devices, the editor and each tab (scrolled too) including Finish with the watermark switched on and an open color wheel, a radial mask, the More menu, crop, retouch and export. It does that at the default text size and in landscape. The largest accessibility text size has its own walk, `testScreensAtLargestAccessibilityTextSize`, which no script runs by default: those sizes aren't a layout target (2026-12-28), so run it with `scripts/test-ui.sh --only testScreensAtLargestAccessibilityTextSize` when you want a look. On each screen it:

- saves a screenshot to `build/ui-screenshots/<device>/<orientation>-<size>/NN-<screen>.png`, so you (or an agent) can look at every screen after a UI change;
- checks touch targets of 44 × 44 pt or more on the buttons and fields we lay out (system switches, sliders, list rows and bar buttons are left to Apple's audit, since their hit areas are larger than their frames);
- checks that nothing is laid out past the window's sides outside a scroll view;
- runs Apple's accessibility audit (`performAccessibilityAudit`). Clipped text and hit regions are enforced; text a scroll view cuts off at its edge isn't. Contrast, Dynamic Type support, descriptions and traits are reported as warnings.

The app is dark-only, so there's no light-mode pass.

Each configuration's findings go to `audit.txt` next to its screenshots:

- **FAIL**: new, enforced. These fail the test.
- **known**: listed in `UITests/audit-baseline.txt`. The audit was added to an app that already had findings; the baseline lets it catch regressions without blocking on those. Fix one and the report lists its line under "Fixed"; delete the line, or re-record.
- **warn**: reported only.

```sh
scripts/test-ui.sh                        # iPhone SE (3rd generation) and iPad mini, in parallel
scripts/test-ui.sh --all                  # plus iPhone 18 Pro Max and iPad Pro 13-inch
scripts/test-ui.sh --devices "iPhone 17e"
scripts/test-ui.sh --only testScreensAtDefaultTextSize
scripts/test-ui.sh --only JourneyTests --only EditorBehaviorTests   # a shard each
scripts/test-ui.sh --no-build             # reuse the last build
scripts/test-ui.sh --record-baseline      # accept the current findings as known
```

Only re-record the baseline when a finding is accepted on purpose (say so in the commit), never to make a regression go away. The simulators come from the pool (see "Simulators" above), on the newest iOS runtime that supports each device, so the script never disturbs a simulator you're using. A failed run doesn't collect simulator diagnostics, which took ten minutes.

`EditorBehaviorTests` checks behavior only the running app shows, on every device `scripts/test-ui.sh` tests: so far, that every character typed into the watermark field lands and survives Return, and that a swipe over the tone curve scrolls the panel instead of changing the curve, and that a tone picked on the photo adds its point only once its handle is dragged, and that masks and their handles follow the crop, and that Rotate in Crop turns the photo, keeps the turn after reopening, and leaves masks and Retouch working on the turned photo (`--only EditorBehaviorTests/<method>` runs one). XCUITest drops keystrokes typed before the keyboard has appeared, so wait for `app.keyboards` first.

`FeatureTourTests` is a demo, not an audit. Each visible feature gets a method there, and its video goes in the report for review (see CLAUDE.md). `scripts/ui-tour.sh` (`just ui-tour`) runs the tour in a throwaway simulator and records `build/ui-tour/<device>/tour.mp4` plus a screenshot per step; `--only testDepthMask` runs one method (`Class/method` runs any UI test) and names the video after it, and `--landscape` turns the video upright for a demo held in landscape (the simulator always records portrait). With ffmpeg installed, the video is scaled to 1280 px and compressed to about 1 MB a minute, small enough to watch on a phone. Each video is also copied to the main checkout's `build/review/<branch>/`, so it outlives the worktree. The full tour covers canvas backgrounds with a strong vignette, the color wheels opened with their sliders, the mask overlay hiding on adjust, and the Finish tab (border, the color picker, a typed watermark, a 4:5 canvas). `testLogoWatermark` imports an SVG logo through `-WatermarkLogo` (the same import the Finish tab runs, without the file picker) to check SVG conversion on iOS. Run it to look at a UI change; `scripts/test-ui.sh` skips it. It brings controls on screen by tapping their labels, since a scroll drag can grab a control (one moved a tone-curve point).

`JourneyTests` runs whole journeys and checks what lands on disk (the simulator's test runner can read the folder library): open a photo, edit, go back, and the recipe and a full-size saved image are written and the edit is there on reopening; copy edits and paste them onto another photo from the library, and the look arrives without the border; add a border and export a copy, which comes out larger than the saved image; save a preset and apply it to another photo. A control it has to scroll to is recorded with a screenshot, and the paste sheet's Paste button must be on screen without scrolling. Its first runs found the paste sheet hiding Paste, the title and Cancel at half height on an iPhone SE (now full height on iPhone).

`InterruptionTests` checks that an edit survives the app being sent to the background, killed (the draft brings it back), warned about memory (simulated: the test posts a Darwin notification the Debug app turns into `UIApplication.didReceiveMemoryWarningNotification`, which `MemoryMonitor` passes on, so every handler runs), and turned on iPad. It also kills the app in the foreground and checks that the next launch offers a crash report once, filled in, and that a kill in the background doesn't (UI tests suppress the prompt unless `-CrashPrompt YES`; `-SimulateCrashReport oom|crash` offers a made-up one for demos).

### Mac UI tests

`MacUITests/` (target and scheme `LightEditorMacUITests`), run by `scripts/test-mac-ui.sh`. The tests take over the mouse and keyboard, and macOS asks an administrator to allow UI automation unless it's been allowed once with `sudo automationmodetool enable-automationmode-without-authentication` (`scripts/test-all.sh` skips the stage until then, and says so). The sandboxed Debug app can read a sample library only under `/private/tmp/LightEditorUITests/` (a Debug-only entitlement), where each test makes a fresh copy of two fixtures.

- `MacEditorTests`: editing with the mouse, ⌘Z and ⇧⌘Z, every tab with a screenshot and Apple's accessibility audit (known findings in `MacUITests/audit-baseline.txt`; `--record` rewrites it), and typing and dragging a watermark.
- `MacInterruptionTests`: hiding the app and coming back, and quitting (the draft brings the edit back).
- `MacOpenFromPhotosTests`: hands the app a photo file (as Photos' Edit With does) and a share-extension link, through the Debug `-OpenURL` argument, and checks the matching library photo opens. Not with `XCUIApplication.open`, which under load could start a second copy without the test's arguments, on the real library.
- `MacPerformanceTests`: launch (`XCTApplicationLaunchMetric`), opening a 61 MP ARW until the editor is ready, and display frames while dragging a slider (`XCTOSSignpostMetric` on the app's `DisplayFrame` signpost). The script prints each average from the result bundle; they run only with `--perf`, first and on their own, since stray app instances made the launch measurement hang.

Both iOS scripts check `xcodebuild`'s own exit status before testing; a failed build used to fall through to testing the previous build.

When you add a screen, add it to the walk and give its controls accessibility identifiers (`area.control`, as in `editor.export`). For anything the walk can't reach, the Mac's `-SnapshotTo` and the iOS tooling in `docs/spikes/simulator-tooling.md` still work.

## Before merging

While iterating, `just test-changed` is enough. Before a merge to main or a release:

1. `scripts/test-all.sh` passes. It prints a PASS/FAIL table with times and logs in `build/test-all/`.
2. After a UI change, look at the screenshots in `build/ui-screenshots/` for the screens you touched, at both text sizes.
3. Performance-sensitive changes still need real-device numbers (CLAUDE.md).
