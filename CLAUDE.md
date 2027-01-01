# LightEditor

A subscription-free, Lightroom-style RAW editor for iPhone, iPad and Mac. It is for hobbyist travel editing: shoot RAW, make quick color-focused edits, and get photos to people fast. Apple Photos is the main library; folders in Files are libraries too, edited in place with a `.lightedit` sidecar next to each photo (M5). The code is open source, so keep it clean enough for strangers to read.

Maintainer-only notes (release workflow, test hardware) live in `CLAUDE.local.md`, which is git-ignored and may not exist in your checkout.

Read these before working:

- `docs/DESIGN.md`: architecture, decisions, and open questions.
- `docs/MILESTONES.md`: ordered tasks with acceptance criteria. Work the first unchecked task unless told otherwise.
- `docs/UI-SPEC.md`: screens, layout and interaction.
- `docs/INTEGRATIONS.md`: before connecting to anything off the device (a library like Immich, or a service like cloud inpainting): the rules, the data model and what to flag.

## Current focus

**The editing flow comes first.** M0 through M2 are built: spikes, the single-photo editor, copy/paste, bulk edit and presets. M3 (masking, AI, retouch) and M4 (remote editing) are built; M4.5 still needs real devices. **Now: M5, RAWs in Files** (folders as libraries, sidecars, export of edited copies and editable RAWs to Photos), with the same features on iPhone, iPad and Mac.

Multi-device sync is dropped: **remote editing (M4)** replaces it. The iPhone shares its library over peer-to-peer Wi-Fi and does the heavy work, and the iPad edits it (see "Remote editing" in `docs/DESIGN.md`). Don't build CloudKit or recipe sync. Recipes still carry a photo ID and per-parameter timestamps.

Models aren't in git; `scripts/fetch-models.sh` rebuilds them.

## Principles, in priority order

1. **Performance is critical.** Sliders never block, and every slow job is visible and cancellable. If an Apple API is too slow in a hot path, replace it, and record why in the Decisions log in `docs/DESIGN.md`.
2. **Apple APIs first, open source and open models second, custom code only for the gaps.**
3. **Latest APIs only.** The minimum OS is iOS, iPadOS and macOS 27. Never add availability checks or fallbacks for older OSes.
4. **Everything runs on-device.** No servers of ours, no analytics, no telemetry. The app connects only to the user's own devices (remote editing), to servers they add themselves (an Immich library, issue #11), and to services they sign in to with their own account or key (for example cloud inpainting, being researched), and only once they turn that on. Every feature works without them. `docs/INTEGRATIONS.md` has the rules.

## Stack

- Swift 6 language mode with strict concurrency.
- One native SwiftUI multiplatform app target. No Mac Catalyst.
- `CIRAWFilter` with the RAW 9 decoder, Core Image for grading, and Metal for custom kernels and display (`MTKView`, in standard range like the saved files, so the editor shows what exports hold).
- PhotoKit for the library and for non-destructive edits (`PHContentEditingOutput` + `PHAdjustmentData`).
- GRDB (SQLite) for any local index, only when needed.
- No other third-party dependencies without asking first.

## Repo layout

```
App/                      SwiftUI app, shared across iOS, iPadOS and macOS
Packages/EditorCore/      Swift package with all logic, testable via `swift test`
  Recipe/                 Recipe model, codec, versioning, paste groups
  Render/                 RawDecoder, DecodeCache, GradeGraph, kernels, export
  Presets/                Native JSON presets, .cube parser, XMP mapping
  Library/                PhotoKit adapters behind protocols
  Jobs/                   JobCenter (the visible job tray model)
  Memory/                 MemoryMonitor and MemoryGate: the memory budget for big jobs
  Feedback/               Problem reports, the activity trail and crash detection
UITests/                  XCUITest screen audits (scripts/test-ui.sh)
Spikes/                   Throwaway spike apps; never shipped
docs/                     Design, milestones, UI spec, spike reports
project.yml               XcodeGen spec; never hand-edit the .xcodeproj
justfile                  Common tasks (`just` lists them); thin wrappers over scripts/
```

The views stay thin. Logic lives in `EditorCore` behind protocols so it can be unit-tested without Photos access.

## Build and test

The `justfile` at the root holds the common tasks; `just` lists them by group. The recipes are thin wrappers around `scripts/` and the commands below.

```sh
just test-changed           # the everyday check: only the tests for what this branch changed
just test-changed --plan    # what it would run, and why
just test-fast              # EditorCore tests, failures only (~5 s)
just test-ui                # UI audits + screenshots on simulators from the shared pool
just check                  # everything before a merge or release, in parallel with hang detection (~15 min)
just test-sanitizers        # EditorCore under Thread, Address and UB Sanitizers (~1 min)
just test-checkers          # UI tests with the Main Thread Checker and Thread Performance Checker
just test-mac-ui            # Mac app UI, interruption and performance tests (takes over the mouse)
just record-perf            # record this Mac's performance baselines
just test-core [filter]     # plain swift test, optionally filtered
just test                   # scripts/test.sh; also `just test-raw`, `just test-ios`
just build                  # scripts/build.sh: macOS, iOS Simulator and iOS device builds
just build-mac              # or build-ios, build-sim
just run-mac-fixtures       # the Mac app against Fixtures/, never the real Photos library
just sim-import [folder] [device]   # import RAWs into a simulator's Photos library
just sims                   # the machine-wide test simulator pool; `just sim-clean` deletes its idle ones
just link-models            # in a git worktree: symlink Models/ from the main checkout
just calibrate-looks sony   # refit the built-in camera looks to the cameras (or fujifilm, fujifilm-on-sony; docs/LOOK-CALIBRATION.md)
just freeze-edits v<version>  # after tagging a release: freeze its stored edits for StoredEditsTests
```

Without `just` (`brew install just`), the raw commands are:

```sh
swift test --package-path Packages/EditorCore
xcodegen generate
xcodebuild -scheme LightEditor -destination 'platform=macOS' build
xcodebuild -scheme LightEditor -destination 'generic/platform=iOS' build
```

Performance numbers only count from real devices. The Simulator is fine for UI and logic, never for RAW 9 or render timing.

`docs/TESTING.md` says which test covers what. In short:

- **While iterating, run `just test-changed`.** It runs only the slices the branch's changes need (EditorCore unit tests in about 5 s, the RAW, model and sanitizer tiers when their code changed, an app build for app code), one at a time, and boots a simulator only for a change to the app's screens, then only for the UI tests aimed at it. Don't run `just test-ui` or `just check` by hand for a change it covers: several agents share this Mac.
- **Before a merge to main or a release, run `just check`** (or whenever you want the full picture before a push): everything, side by side; a stage that stops making progress is stopped and reported as HUNG within minutes.
- Simulators come from a machine-wide pool of 3 (`LIGHTEDITOR_SIM_SLOTS`), shared by every worktree: a run waits its turn, and its simulators shut down however it ends, even if killed. Never boot test simulators outside the scripts.
- `just test-ui` audits every main screen for clipped text, small touch targets and off-screen layout, and saves screenshots to `build/ui-screenshots/` to look at after a UI change (`just test-changed` runs the default-size walk for screen changes).
- **When a change shows in the app, finish with a demo video for review.** Once it works and its tests pass, add a `test<Feature>` method to `UITests/FeatureTourTests.swift` that walks through it (the file's helpers bring controls on screen), then run `just ui-tour --only test<Feature>`. Add `--device "iPad Pro 13-inch (M5)"` for an iPad change; for landscape, rotate inside the test and pass `--landscape`. Check the step screenshots it saves, and put the video path it prints in your final report. The maintainer reviews videos after the work is done, so never wait for approval. The Mac app can't be recorded this way; for a Mac-only change, say so.

Render and recipe goldens fail on purpose when output or the stored format changes; re-record them only when the change is intended. When you add a screen, a UI test class, or code with slow tests of its own, add its rule to the table at the top of `scripts/test-changed.py`.

## Testing

Test in a simulator's local Photos library or a folder library, never a real one. Remote editing can be tested with two simulators: turn on sharing on one, and the other lists "Simulator on this Mac" (simulators can't use Bonjour, so Debug simulator builds use loopback port 52731). `docs/spikes/simulator-tooling.md` covers importing RAWs into a simulator (`-ImportFolder`), the axe shim for Xcode 27, and running the Mac app against a folder (`-FixtureLibrary`).

## GitHub issues and releases

Keep the issue tracker and GitHub releases in step with what's really shipped. People who report bugs read the issues, so an out-of-date comment is a broken promise. Check the facts first: `gh issue list` and `gh release list` for GitHub, and `scripts/asc.py` (see "Checking state" in the release skill) for what each platform has on sale or in review. iOS and the Mac often run different versions.

- **TestFlight crash reports** (`just crashes`) count as addressed once a commit on main names the report's ID (`TestFlight crash AABRHKLnvZMxK8ImjnRF9BU`), so name it in the fix commit. Testers' names, emails and comments stay out of commits and issues.
- **When a commit fixes or builds an issue**, name the issue in the commit message and the Decisions log entry (`issue #8`), and reply on the issue: what changed, in the user's words, the short commit hashes, and the version it ships in.
- **Every release gets a tag and a GitHub release** (`scripts/tag-release.sh`; see the release skill). Link the release from the issues it fixes.
- **When a version is submitted, replaces a queued one, or is approved**, update each open issue whose last comment names a version or a state that's no longer true. For example: "1.0.16 replaces 1.0.15", or "1.0.16 is now on the App Store for iPhone and iPad; the Mac is still in review".
- **Close an issue only when the fix is on sale on the platform the reporter uses and either:** the reporter confirmed it, or nothing was waiting on them and we're sure it's done (a requested feature that shipped as asked, or a bug we reproduced and a test now covers). Say why in the closing comment and invite them to reopen it.
- **Keep it open while we're waiting on a reply we need**: a bug we couldn't reproduce, a fix we asked them to check, or a change that reworks the behavior they reported. Post the update and leave it open.
- Never close an issue as fixed while the fix is only in TestFlight or App Store review.

## Performance rules

- Never decode a RAW on the main thread.
- Decode once into a cached scene-linear RGBA16F intermediate. Only RAW-stage parameters (noise reduction, detail, sharpening) trigger a re-decode; grading changes never do.
- Use one Metal-backed `CIContext` for everything interactive (`RenderContext.shared`). Full-size saves and exports run one at a time through `RenderGate`, queued by `RenderPriority`, on their own `RenderContext.fullSize`.
- Coalesce slider input to the display refresh rate, and cancel stale renders instead of queueing them.
- Wrap every pipeline stage (decode, grade, display, export) in `os_signpost`.
- Keep `XCTest` performance tests with device baselines for decode, grade and export.
- Any background work longer than about 100 ms goes through `JobCenter`, so it shows up in the job tray.
- Work that needs hundreds of MB (a decode, a full-size render, an ML model) reserves it through `MemoryGate` first, and any model or cache that can be rebuilt is freed by `MemoryMonitor.relieve`. iOS ends an app over its memory limit with no crash report ("Memory" in `docs/DESIGN.md`).
- Every stage of the grade graph reads about what it draws. Wide blurs and whole-image measures (area averages, haze estimates) come from `GradeInputs.presenceGuide`, never the full-resolution frame: zoomed in, the preview grades the whole 61 MP frame and draws a screen of it, so a stage that reads the whole frame renders all of it every frame, outside any job. Add a case to `ZoomedInRegionTests` for a new wide stage.
- Memory regressions fail tests. `PreviewReadTests` and `MemoryBudgetTests` (`just test-memory`) must pass, and every UI test fails on a `MemoryAlarm`. A new render path or heavy stage gets a case in them (add it to `PreviewReadTests.everything()`); re-record `memory-baselines.json` (`just record-memory`) only for a change meant to move memory, and say so in the commit. Work that should never allocate big raises a `MemoryAlarm` when it does.
- Record in the activity trail (`ActivityTrail.shared.record`) what the app starts and what the person does: a new job, tool, mode or edit kind, and heavy work that isn't a job, each get a line, so a report after iOS ends the app shows what led there. Kinds and names only, never file names, places or what's in a photo.

## Conventions

- The recipe is the single source of truth, and rendering is a pure function of (original RAW, recipe). Views hold no hidden edit state.
- Border and watermark are output settings, not part of the look: stored in the edit's separate `output` block, rendered in the preview and exports, never in the image saved to Photos (`Recipe.look`) or in presets. They copy and paste as their own group.
- The recipe is `Codable` and versioned. Never break decoding of old recipes; add a migration instead. `StoredEditsTests` checks every change against what each release really stored (`Fixtures/StoredEdits/`, frozen by `scripts/freeze-stored-edits.sh` at each release): no value lost, no key renamed, no default changed. Never re-record those files.
- Write tests for recipe encode/decode/migrate/merge, paste-group filtering, .cube parsing and XMP mapping.
- Mark uncertain Apple API behavior as a spike question in `docs/MILESTONES.md` rather than guessing. Spike results go in `docs/spikes/<slug>.md`.
- Keep `docs/DESIGN.md` current when a decision changes, and add a one-line entry to its Decisions log.

## Don't

- Build CloudKit or recipe sync; remote editing replaces it.
- Write anything into a user's folder except `.lightedit` sidecars, or modify their photos.
- Store masks as bitmaps in the recipe. Masks are recipes (shapes, strokes, AI model + seeds), regenerated on each device. The one image an edit may hold is a cloud service's fill, which can't be regenerated (`docs/INTEGRATIONS.md`).
- Use Catalyst, deprecated APIs, or compatibility shims for old OS versions.
- Add dependencies, network calls or telemetry without asking.
- Commit secrets or private data: keys, tokens, values from the git-ignored `Config/` files, testers' emails, home-folder paths or crash logs. `scripts/check-secrets.py` stops them in the pre-commit and pre-push hooks (`git config core.hooksPath scripts/hooks`, once per clone); never skip it with `--no-verify`.
- Hand-edit the `.xcodeproj`.
