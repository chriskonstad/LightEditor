# LightEditor tasks. Run `just` to list them, and `just --show <recipe>` to see what
# one runs. Recipes are thin wrappers: the real logic lives in scripts/, so everything
# here also works without just.

set shell := ["zsh", "-euo", "pipefail", "-c"]
# Recipe lines get their arguments as "$@" too, so arguments with spaces survive.
set positional-arguments

derived := "build/DerivedData"
mac_app := derived / "Build/Products/Debug/LightEditor.app"
sim_app := derived / "Build/Products/Debug-iphonesimulator/LightEditor.app"
# The Mac app's sandbox container, where a folder library has to live.
mac_container := env("HOME") / "Library/Containers/com.chriskonstad.lighteditor/Data"

# List the recipes.
default:
    @just --list --unsorted

# --- project ---

# Generate LightEditor.xcodeproj from project.yml.
[group('project')]
generate:
    xcodegen generate

# Generate the project and open it in Xcode.
[group('project')]
open: generate
    open LightEditor.xcodeproj

# Delete build output (build/, the package's .build) and the generated project.
[group('project')]
clean:
    rm -rf build Packages/EditorCore/.build LightEditor.xcodeproj

# --- test ---

# Since main, plus uncommitted work; one stage at a time; simulators only for app UI
# changes. `just test-changed --plan` shows what would run and why. See docs/TESTING.md.
[doc("The everyday check: only the tests for what this branch changed.")]
[group('test')]
test-changed *flags:
    scripts/test-changed.py "$@"

# The inner loop: EditorCore unit tests, failures only; slow AI-model tests skipped
# unless --models. e.g. `just test-fast --filter Recipe`. See docs/TESTING.md.
[group('test')]
test-fast *flags:
    scripts/test-fast.sh "$@"

# UI screen audits (touch targets, clipped text, off-screen layout, accessibility) with
# screenshots in build/ui-screenshots/, in throwaway simulators. Flags pass through,
# e.g. `just test-ui --only editor`, `just test-ui --record-baseline`.
[group('test')]
test-ui *flags:
    scripts/test-ui.sh "$@"

# Record this Mac's performance baselines (Packages/EditorCore/Tests/perf-baselines.json); on a quiet machine.
[group('test')]
record-perf:
    EDITORCORE_RAW_FIXTURES="$PWD/Fixtures" EDITORCORE_PERF_BUDGETS=1 EDITORCORE_PERF_RECORD=1 scripts/test-fast.sh --filter PerformanceBudget

# Peak memory of opening, Fit, 100% and a full-size save on a real 61 MP RAW, against this Mac's baselines (~20 s, alone).
[group('test')]
test-memory:
    EDITORCORE_RAW_FIXTURES="$PWD/Fixtures" EDITORCORE_MEMORY_BUDGETS=1 scripts/test-fast.sh --filter MemoryBudget

# Record this Mac's memory baselines (Packages/EditorCore/Tests/memory-baselines.json), after a change meant to move them.
[group('test')]
record-memory:
    EDITORCORE_RAW_FIXTURES="$PWD/Fixtures" EDITORCORE_MEMORY_BUDGETS=1 EDITORCORE_MEMORY_RECORD=1 scripts/test-fast.sh --filter MemoryBudget

# EditorCore under the Thread, Address and UB Sanitizers; `--models` adds the AI-model tests.
[group('test')]
test-sanitizers *flags:
    scripts/test-sanitizers.sh "$@"

# Fit the built-in Sony or Fujifilm looks to the cameras' own rendering: `just calibrate-looks sony`. See docs/LOOK-CALIBRATION.md.
[group('test')]
calibrate-looks camera step="all":
    scripts/calibrate-looks.sh {{ camera }} {{ step }}

# The Mac app's UI tests: editing, every tab's audit, interruptions and performance (takes over the mouse).
[group('test')]
test-mac-ui *flags:
    scripts/test-mac-ui.sh "$@"

# The app under the Main Thread Checker and Thread Performance Checker while UI tests drive it.
[group('test')]
test-checkers *flags:
    scripts/test-checkers.sh "$@"

# A feature's demo for review: `just ui-tour --only testDepthMask` (add `--device "iPad Pro 13-inch (M5)"` for iPad).
[doc("Scripted tour of recent features, or one demo, with screenshots and a video for review.")]
[group('test')]
ui-tour *flags:
    scripts/ui-tour.sh "$@"

# EditorCore unit tests on the Mac; pass a filter to run a subset, e.g. `just test-core RecipeCodec`.
[group('test')]
test-core filter="":
    swift test --package-path Packages/EditorCore {{ if filter == "" { "" } else { "--filter " + quote(filter) } }}

# The full test script (scripts/test.sh); flags pass through, e.g. `just test --raw --ios`.
[group('test')]
test *flags:
    scripts/test.sh "$@"

# Unit tests plus the real-RAW tests on Fixtures/ (decode, Vision, camera looks, performance).
[group('test')]
test-raw:
    scripts/test.sh --raw

# Unit tests on the Mac and in an iOS simulator (IOS_DESTINATION overrides the simulator).
[group('test')]
test-ios:
    scripts/test.sh --ios

# --- quality gates ---

# Every gate that must pass before a merge or a TestFlight upload (scripts/test-all.sh):
# unit, real-RAW, AI-model, sanitizer and performance-budget tests, the iOS device build and
# the UI tests, side by side under a hang detector, ~15 min. `--full` adds the landscape
# audits; `--no-ui` skips the UI tests.
[group('quality')]
check *flags:
    scripts/test-all.sh "$@"

# --- build ---

# Build for macOS, the iOS Simulator and iOS devices (scripts/build.sh).
[group('build')]
build:
    scripts/build.sh

# Build the Mac app (Debug).
[group('build')]
build-mac: generate
    xcodebuild -scheme LightEditor -destination 'platform=macOS' -derivedDataPath {{ derived }} build -quiet

# Build for iOS devices without signing, to check that it compiles.
[group('build')]
build-ios: generate
    xcodebuild -scheme LightEditor -destination 'generic/platform=iOS' -derivedDataPath {{ derived }} build -quiet CODE_SIGNING_ALLOWED=NO

# Build for the iOS Simulator (Debug).
[group('build')]
build-sim: generate
    xcodebuild -scheme LightEditor -destination 'generic/platform=iOS Simulator' -derivedDataPath {{ derived }} build -quiet

# --- run ---

# Build and launch the Mac app. It uses the Mac's Photos library: prefer run-mac-fixtures.
[group('run')]
run-mac: build-mac
    open -n {{ quote(mac_app) }}

# The folder is copied into the app's sandbox container, the only place it can read.
# Extra args pass to the app, e.g. `just run-mac-fixtures Fixtures -OpenFirstAsset YES`.
[doc("Build and launch the Mac app against a folder library instead of Photos.")]
[group('run')]
run-mac-fixtures folder="Fixtures" *app_args: build-mac
    #!/bin/zsh
    set -euo pipefail
    library={{ quote(mac_container) }}/$(basename {{ quote(folder) }})
    mkdir -p {{ quote(mac_container) }}
    # macOS guards other apps' containers; the terminal needs App Management or Full
    # Disk Access (System Settings › Privacy & Security) to write into it.
    { rm -rf "$library" && cp -R {{ quote(folder) }} "$library"; } || {
        echo "Couldn't copy into $library. Allow your terminal App Management or Full Disk Access in System Settings › Privacy & Security." >&2
        exit 1
    }
    shift
    open -n {{ quote(mac_app) }} --args -FixtureLibrary "$library" "$@"

# --- simulator ---
# `device` is a simulator UDID or name (`xcrun simctl list devices booted`). The
# default, "booted", picks one booted simulator; name one when several are booted.

# Build, install and launch the app in a simulator.
[group('simulator')]
sim-run device="booted": build-sim
    xcrun simctl install {{ quote(device) }} {{ quote(sim_app) }}
    xcrun simctl launch {{ quote(device) }} com.chriskonstad.lighteditor

# Goes through the app's own importer, since `simctl addmedia` rejects ARW and RAF.
[doc("Import a folder of RAWs into a simulator's Photos library (grants Photos access first).")]
[group('simulator')]
sim-import folder="Fixtures" device="booted": build-sim
    xcrun simctl install {{ quote(device) }} {{ quote(sim_app) }}
    xcrun simctl privacy {{ quote(device) }} grant photos com.chriskonstad.lighteditor
    xcrun simctl launch --terminate-running-process {{ quote(device) }} com.chriskonstad.lighteditor -ImportFolder "$(cd {{ quote(folder) }} && pwd)"

# Grant a simulator's Photos access to the app.
[group('simulator')]
sim-grant device="booted":
    xcrun simctl privacy {{ quote(device) }} grant photos com.chriskonstad.lighteditor

# The machine-wide test simulator pool: who holds which slot, and what's booted.
[group('simulator')]
sims:
    python3 scripts/lib/simpool.py status

# Shut down and delete the pool's idle test simulators (and any a crashed run left).
[group('simulator')]
sim-clean:
    python3 scripts/lib/simpool.py clean

# --- models ---

# Build the AI removal models into Models/: LaMa and Stable Diffusion inpainting (20-40 min, needs uv).
[group('models')]
fetch-models:
    scripts/fetch-models.sh

# Download only the depth model for depth range masks (about 50 MB).
[group('models')]
fetch-models-depth:
    DEPTH_ONLY=1 scripts/fetch-models.sh

# Build only the LaMa model (about 100 MB).
[group('models')]
fetch-models-lama:
    SKIP_DIFFUSION=1 scripts/fetch-models.sh

# Symlink Models/ from another checkout (default: the main worktree), so a git worktree builds with AI removal.
[group('models')]
link-models from="":
    #!/bin/zsh
    set -euo pipefail
    src={{ quote(from) }}
    [[ -n "$src" ]] || src="$(git worktree list --porcelain | sed -n '1s/^worktree //p')/Models"
    [[ -d "$src" ]] || { echo "No models at $src"; exit 1; }
    [[ "${src:A}" != "${PWD:A}/Models" ]] || { echo "This is the checkout that holds the models"; exit 0; }
    [[ ! -e Models || -L Models ]] || { echo "Models/ already exists here and isn't a symlink"; exit 1; }
    ln -sfn "$src" Models
    echo "Models -> $src"

# --- release (maintainers) ---

# Flags: --ios, --mac (one platform only), --no-build. See docs/app-store/screenshots.md.
[doc("App Store screenshots (iPhone 6.9\", iPad 13\", Mac) into build/screenshots/.")]
[group('release')]
screenshots *flags:
    scripts/app-store-screenshots.sh "$@"

# Replace a version's App Store screenshots with build/screenshots/: `just upload-screenshots ios [version] [--only iphone]`.
[group('release')]
upload-screenshots platform *args:
    python3 scripts/upload-screenshots.py "$@"

# Build a Release build and install it on a paired iPhone or iPad (default: the first connected iPhone).
[group('release')]
install-device udid="":
    scripts/install-device.sh "$@"

# Archive the iOS app and upload it to TestFlight; flags pass through (--internal-only, --no-upload, --mac).
[group('release')]
testflight *flags:
    scripts/testflight.sh "$@"

# Archive the Mac app and upload it to TestFlight.
[group('release')]
testflight-mac *flags:
    scripts/testflight.sh --mac "$@"

# Scan every tracked file for keys, tokens, testers' emails and crash logs (the hooks check each commit and push).
[group('quality')]
check-secrets:
    scripts/check-secrets.py --all

# TestFlight crash reports not yet addressed, with where each crashed; `just crashes show <id>` for one in full.
[group('release')]
crashes *args:
    scripts/crashes.py "$@"

# Submit an uploaded build for App Store review: `just submit ios|macos <build> [version]`.
[group('release')]
submit platform build *version:
    scripts/submit-app-store.py "$@"

# Tag an App Store release on GitHub, e.g. `just tag-release 1.0.5 <commit> "iOS build …"`.
[group('release')]
tag-release *args:
    scripts/tag-release.sh "$@"

# StoredEditsTests then checks every later change against it. Commit the result.
# After tagging a release, freeze what it stores in people's photos, e.g. `just freeze-edits v1.0.7`.
[group('release')]
freeze-edits tag:
    scripts/freeze-stored-edits.sh "{{tag}}"
