#!/usr/bin/env python3
"""Runs the tests for what changed, and nothing else: the everyday check while
iterating, for people and agents alike. `scripts/test-all.sh` (`just check`) is still
the full run before a merge or a release.

  scripts/test-changed.py              what this branch changed since main, plus uncommitted work
  scripts/test-changed.py --plan       only say what would run, and why
  scripts/test-changed.py --base HEAD  only uncommitted work (any ref works)
  scripts/test-changed.py --ipad       add the iPad mini to any UI tests
  scripts/test-changed.py --mac-ui     also run the Mac UI tests when they're due (takes the mouse)
  scripts/test-changed.py --no-ui      never boot a simulator (compile the app instead)

Slices, cheapest first; each runs only when a changed file needs it (rules below):

  core        EditorCore unit tests, goldens, stored edits (~5 s warm)
  raw         ...plus the real-RAW tests on Fixtures/ (decode, Vision, camera looks)
  models      LaMa, diffusion and depth model tests (~40 s; needs Models/)
  thread      EditorCore under the Thread Sanitizer, for concurrency changes (~1 min)
  memory      ...under the Address and UB Sanitizers, for unsafe-pointer changes (~1 min)
  scripts     syntax checks of changed shell and Python scripts
  build       compile the app (iOS Simulator SDK, or macOS for Mac code); no simulator
  ui          iOS UI tests for the changed screens, on one iPhone SE (a simulator)
  mac-ui      Mac UI tests; named, not run, unless --mac-ui (they take over the mouse)

Stages run one after another, not side by side, so a run leaves the Mac usable, and
the UI tests only start once everything cheaper has passed. The UI tests lease
simulators from the machine-wide pool (scripts/lib/simpool.py), so several agents
testing at once wait their turn instead of booting a dozen simulators.
"""

import argparse
import fnmatch
import os
import re
import signal
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CORE = "Packages/EditorCore/Sources/EditorCore/"

# --- the rules ---
#
# Each rule: (glob patterns on repo paths, slice, detail). A detail is a UI test
# (shard) for "ui", or the platform for "build". A file can match several rules; every
# match counts. Paths no rule matches run nothing, and are listed as such.

SCREEN_AUDIT = "ScreenAuditTests/testScreensAtDefaultTextSize"
GRAY_AUDIT = "ScreenAuditTests/testScreensInGrayInterface"
RULES = [
    # Documentation and repo housekeeping: nothing to run.
    (["docs/**", "*.md", "LICENSE", ".gitignore", "Spikes/**", ".claude/**"], None, None),

    # EditorCore: always the unit tests; the slower tiers for the code they exercise.
    (["Packages/EditorCore/**", "Fixtures/**", "scripts/stored-edits/**"], "core", None),
    ([CORE + "Render/RawDecoder.swift", CORE + "Render/DecodeCache.swift", CORE + "Render/LensCorrection.swift",
      CORE + "Render/HighlightHeadroom.swift", "Packages/EditorCore/Tests/EditorCoreTests/HighlightHeadroomTests.swift",
      CORE + "Render/AutoStraighten.swift", CORE + "Render/AIMasks.swift", CORE + "Render/PreviewRenderer.swift",
      CORE + "Render/PreviewSupport.swift", CORE + "Render/Exporter.swift",
      CORE + "Library/OriginalsCache.swift", "Packages/EditorCore/Tests/EditorCoreTests/OriginalsCacheTests.swift",
      CORE + "Presets/SonyLooks.swift", CORE + "Presets/SonyMakerNote.swift", CORE + "Presets/FilmSimulations.swift", CORE + "Presets/FilmSimulationsOnSony.swift",
      "Fixtures/*.ARW", "Fixtures/*.raf", "Fixtures/*.RAF", "Fixtures/*.dng", "Fixtures/*.DNG", "Fixtures/*.jpg",
      "Packages/EditorCore/Tests/EditorCoreTests/Fixtures/Goldens/RAW/*"], "raw", None),
    ([CORE + "Render/Inpainting.swift", CORE + "Render/DiffusionInpainting.swift", CORE + "Render/DiffusionSampler.swift",
      CORE + "Render/DepthEstimator.swift", "scripts/convert_*.py", "scripts/fetch-models.sh"], "models", None),
    # What the heavy paths allocate, measured on a real RAW, alone (MemoryBudgetTests).
    ([CORE + "Render/**", CORE + "Memory/**", "Packages/EditorCore/Tests/EditorCoreTests/MemoryBudgetTests.swift",
      "Packages/EditorCore/Tests/EditorCoreTests/PreviewReadTests.swift", "Packages/EditorCore/Tests/memory-baselines.json"], "budgets", None),
    # Peer links and the job queue: cross-thread state; see also the diff checks below.
    ([CORE + "Remote/**", CORE + "Jobs/**", CORE + "Memory/**"], "thread", None),

    # The app. iOS is the main platform; Mac-only code builds for the Mac (and shared
    # code whose diff touches Mac-only API, see MAC_MARKERS).
    (["App/Editor/**", "App/Library/**", "App/Shared/**", "App/LightEditorApp.swift", "App/Resources/**",
      "ShareExtension/**"], "build", "ios"),
    (["App/Mac/**", "App/Resources/MacAppInfo.plist", "App/Resources/*macOS*", "ShareExtension/*macOS*"], "build", "mac"),
    (["project.yml", "Config/**", "Packages/EditorCore/Package.swift"], "build", "all"),

    # UI tests: the default-size screen walk for any screen change (it saves the
    # screenshots to look at), plus the tests aimed at what changed. Only app code
    # boots a simulator: EditorCore has unit tests of its own, run without one.
    (["App/Editor/**", "App/Library/**", "App/Shared/**", "App/LightEditorApp.swift", "App/Resources/Assets.xcassets/**"],
     "ui", SCREEN_AUDIT),
    (["App/Editor/EditorScreens.swift", "App/Editor/EditorSheets.swift", "App/Editor/RetouchViews.swift",
      "App/Editor/MasksPanel.swift", "App/Editor/FinishPanel.swift", "App/Shared/Theme.swift",
      "UITests/ScreenAuditTests.swift"],
     "ui", "iPhone 12 Pro|ScreenAuditTests/testEditorWithButtonShapes"),
    (["App/Editor/EditorScreens.swift", "App/Editor/EditorSheets.swift", "App/Editor/PhotoCanvas.swift",
      "App/Editor/RetouchViews.swift", "App/Editor/MasksPanel.swift", "App/Editor/FinishPanel.swift",
      "App/Editor/Controls/GradeWheels.swift", "App/Library/LibraryView.swift",
      "App/LightEditorApp.swift", "App/Shared/Theme.swift", "project.yml",
      "UITests/ScreenAuditTests.swift"],
     "ui", "ScreenAuditTests/testScreensInLandscape"),
    (["App/Editor/EditorScreens.swift", "App/Shared/Theme.swift", "App/Shared/InterfaceThemePicker.swift",
      "App/Shared/CanvasBackgroundPicker.swift", "UITests/ScreenAuditTests.swift"],
     "ui", "ScreenAuditTests/testScreensInLandscapeInGray"),
    (["App/Editor/EditorScreens.swift", "App/Editor/FinishPanel.swift", "App/Editor/WatermarkOverlay.swift", "App/Editor/LastUsedFinishing.swift",
      "App/Editor/Controls/ToneCurveEditor.swift", "App/Editor/Controls/ControlTouches.swift", "App/Editor/Controls/CanvasInput.swift",
      "App/Editor/TonePickerOverlay.swift", "App/Editor/EditorModel+ToneCurve.swift",
      "App/Editor/MaskCanvasOverlay.swift", "App/Editor/EditorModel+Masks.swift", "App/Editor/EditorSheets.swift"],
     "ui", "EditorBehaviorTests"),
    (["App/Library/**", "App/Editor/EditorSheets.swift", "App/Editor/SavedImageSheet.swift", "App/Editor/EditorModel.swift",
      "App/Shared/AppModel.swift"],
     "ui", "JourneyTests"),
    (["App/Editor/EditorModel*.swift", "App/Shared/AppModel.swift", "App/Shared/BackgroundActivity.swift",
      "App/Shared/ContinuedProcessing.swift", "App/LightEditorApp.swift", "App/Shared/Feedback/**",
      CORE + "Feedback/LastSession.swift", CORE + "Feedback/ActivityTrail.swift", CORE + "Feedback/CrashSignals.swift"],
     "ui", "InterruptionTests"),
    (["App/Shared/Theme.swift", "App/Shared/InterfaceThemePicker.swift", "App/Shared/CanvasBackgroundPicker.swift",
      "App/Shared/SettingsSheet.swift", "UITests/ScreenAuditTests.swift", "UITests/UIAudit.swift"],
     "ui", GRAY_AUDIT),
    (["App/Shared/Theme.swift", "UITests/ScreenAuditTests.swift"],
     "ui", "iPhone 12 Pro|ScreenAuditTests/testEditorWithButtonShapesInGray"),
    (["App/Shared/Theme.swift", "App/Shared/InterfaceThemePicker.swift", "App/Shared/CanvasBackgroundPicker.swift",
      "App/Shared/SettingsSheet.swift", "UITests/GrayInterfaceTests.swift"],
     "ui", "GrayInterfaceTests"),
    (["UITests/ScreenAuditTests.swift", "UITests/UIAudit.swift", "UITests/audit-baseline.txt"], "ui", SCREEN_AUDIT),
    (["UITests/JourneyTests.swift", "UITests/Fixtures/**"], "ui", "JourneyTests"),
    (["UITests/EditorBehaviorTests.swift"], "ui", "EditorBehaviorTests"),
    (["UITests/InterruptionTests.swift"], "ui", "InterruptionTests"),
    (["App/Editor/EditorModel*.swift", "App/Shared/AppModel.swift", "App/Mac/DebugAutomation.swift", "App/Library/LibraryView.swift",
      "App/Editor/MasksPanel.swift", "App/Shared/JobTray.swift", "UITests/RecoveryTests.swift"],
     "ui", "RecoveryTests"),
    # Zooming in and back out draws every frame from a source sized for the zoom.
    (["App/Editor/EditorModel.swift", "App/Editor/PhotoCanvas.swift", CORE + "Render/PreviewRenderer.swift",
      CORE + "Render/TileCache.swift", CORE + "Render/RawDecoder.swift"],
     "ui", "EditorBehaviorTests/testZoomingOutDrawsAtScreenSize"),
    # Demos, not checks: a change to one is tried with its own script.
    (["UITests/FeatureTourTests.swift", "UITests/AppStoreScreenshotTests.swift"], "build", "ios"),

    # The Mac app's own UI tests.
    (["App/Mac/**", "MacUITests/**"], "mac-ui", None),

    # Test and build tooling.
    (["scripts/**", "justfile"], "scripts", None),
]

# Diff-content checks for the sanitizers: a change touching these is worth a run.
THREAD_MARKERS = re.compile(r"@unchecked Sendable|\bMutex\b|nonisolated\(unsafe\)|DispatchQueue|NSLock|"
                            r"OSAllocatedUnfairLock|withChecked(Throwing)?Continuation|Task\.detached|\bactor\b|"
                            r"@Sendable|Synchronization|Atomic")
MEMORY_MARKERS = re.compile(r"Unsafe(Mutable)?(Raw)?(Buffer)?Pointer|withUnsafe|Unmanaged|assumingMemoryBound|"
                            r"bindMemory|memcpy|memset|\.baseAddress|vImage_Buffer|CVPixelBufferGetBaseAddress")
# A public API change in EditorCore can break the app's build.
PUBLIC_API = re.compile(r"^\s*(@\w+\s+)*(public|open)\s")
# Shared app code with a Mac-only branch in the diff is compiled for the Mac too.
MAC_MARKERS = re.compile(r"os\(macOS\)|canImport\(AppKit\)|\bNS(View|Image|Color|Window|Event|Pasteboard|Workspace)\b|"
                         r"\.onExitCommand|\.keyboardShortcut|MacRootView")
# The iPad has layouts of its own; a UI change mentioning them is tried there too.
IPAD_MARKERS = re.compile(r"horizontalSizeClass|verticalSizeClass|userInterfaceIdiom|\.pad\b|isPad|\.regular\b|landscape|iPad")

SLICES = ["core", "raw", "budgets", "models", "thread", "memory", "scripts", "build", "ui", "mac-ui"]


def glob_match(path, pattern):
    if pattern.endswith("/**"):
        return path.startswith(pattern[:-2])
    if "**" in pattern:
        return fnmatch.fnmatchcase(path, pattern.replace("**", "*"))
    # Plain globs don't cross folders, except a bare *.md matches anywhere.
    if "/" not in pattern:
        return fnmatch.fnmatchcase(os.path.basename(path), pattern)
    return fnmatch.fnmatchcase(path, pattern) and path.count("/") == pattern.count("/")


def git(*args):
    return subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True).stdout


def changed_files(base):
    """(merge base description, files changed since it, including uncommitted and
    untracked ones)."""
    if base is None:
        for candidate in ("main", "origin/main"):
            mb = git("merge-base", "HEAD", candidate).strip()
            if mb:
                base, label = mb, f"{candidate} (merge base {mb[:9]})"
                break
        else:
            base, label = "HEAD", "HEAD"
    else:
        resolved = git("rev-parse", "--verify", base).strip()
        if not resolved:
            sys.exit(f"Unknown base: {base}")
        label = base
    files = set(git("diff", "--name-only", base).split())
    files |= set(git("ls-files", "--others", "--exclude-standard").split())
    return base, label, sorted(files)


def diff_lines(base, path):
    """Added and removed lines of a file's diff (all of an untracked file)."""
    out = git("diff", "--unified=0", base, "--", path)
    if not out and os.path.exists(os.path.join(ROOT, path)) and path not in git("ls-files", path):
        try:
            return open(os.path.join(ROOT, path), errors="ignore").read().splitlines()
        except OSError:
            return []
    return [l[1:] for l in out.splitlines() if l[:1] in "+-" and not l.startswith(("+++", "---"))]


def plan(base, files, args):
    """What to run: {slice: {detail: [reasons]}} and the files nothing covers."""
    runs, uncovered = {}, []

    def add(slice_, detail, reason):
        runs.setdefault(slice_, {}).setdefault(detail, []).append(reason)

    for path in files:
        matched = False
        for patterns, slice_, detail in RULES:
            if any(glob_match(path, p) for p in patterns):
                matched = True
                if slice_:
                    add(slice_, detail, path)
        if path.endswith(".swift") and path.startswith("Packages/EditorCore/Sources/"):
            lines = diff_lines(base, path)
            text = "\n".join(lines)
            if THREAD_MARKERS.search(text):
                add("thread", None, f"{path} (concurrency code in the diff)")
            if MEMORY_MARKERS.search(text):
                add("memory", None, f"{path} (unsafe memory code in the diff)")
            if any(PUBLIC_API.match(l) for l in lines):
                add("build", "ios", f"{path} (public API changed)")
        if path.startswith(("App/", "ShareExtension/")) and path.endswith(".swift"):
            text = "\n".join(diff_lines(base, path))
            if IPAD_MARKERS.search(text):
                runs.setdefault("_ipad", {}).setdefault(None, []).append(path)
            if MAC_MARKERS.search(text) and not path.startswith("App/Mac/"):
                add("build", "mac", f"{path} (Mac-only code in the diff)")
        if not matched:
            uncovered.append(path)
    if "_ipad" in runs:
        ipad_reasons = runs.pop("_ipad")[None]
    else:
        ipad_reasons = []
    return runs, uncovered, ipad_reasons


# --- running ---

def run(name, command, env=None, limit=None):
    """Runs one stage, showing its output; returns (passed, seconds). A stage past
    `limit` seconds is stopped and fails."""
    print(f"\n▶ {name}: {' '.join(command)}", flush=True)
    started = time.time()
    process = subprocess.Popen(command, cwd=ROOT, env={**os.environ, **(env or {})}, start_new_session=True)
    try:
        code = process.wait(timeout=limit)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGTERM)
        process.wait()
        print(f"{name}: over its {limit} s limit, stopped", flush=True)
        code = 1
    return code == 0, time.time() - started


def syntax_check(paths):
    failed = []
    for path in paths:
        full = os.path.join(ROOT, path)
        if not os.path.exists(full):
            continue
        if path.endswith(".py"):
            cmd = [sys.executable, "-m", "py_compile", full]
        elif path.endswith(".sh") or path == "justfile":
            first = open(full, errors="ignore").readline()
            if path == "justfile":
                cmd = ["just", "--justfile", full, "--summary"] if shutil_which("just") else None
            else:
                # The repo's scripts are zsh, sourced libraries (no shebang) included.
                cmd = ["bash" if "bash" in first else "zsh", "-n", full]
        else:
            continue
        if cmd is None:
            continue
        result = subprocess.run(cmd, capture_output=True, text=True)
        if result.returncode != 0:
            failed.append(path)
            print(f"  {path}: {(result.stderr or result.stdout).strip()}")
        else:
            print(f"  {path}: ok")
    return not failed


def shutil_which(name):
    from shutil import which
    return which(name)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--base", help="compare with this ref instead of the merge base with main")
    parser.add_argument("--plan", "-n", action="store_true", help="say what would run, and why; run nothing")
    parser.add_argument("--ipad", action="store_true", help="also run any UI tests on an iPad mini")
    parser.add_argument("--mac-ui", action="store_true", help="run the Mac UI tests when they're due")
    parser.add_argument("--no-ui", action="store_true", help="never boot a simulator; compile the app instead")
    parser.add_argument("--keep-going", action="store_true", help="run every stage even after one fails")
    parser.add_argument("--only", choices=SLICES, action="append", help="run only these slices (repeatable)")
    parser.add_argument("--add", choices=SLICES, action="append", default=[], help="run these slices too (repeatable)")
    args = parser.parse_args()

    base, label, files = changed_files(args.base)
    runs, uncovered, ipad_reasons = plan(base, files, args)
    for extra in args.add:
        runs.setdefault(extra, {}).setdefault("ios" if extra == "build" else (SCREEN_AUDIT if extra == "ui" else None), []).append("--add")
    if args.only:
        runs = {k: v for k, v in runs.items() if k in args.only}
    if args.no_ui and "ui" in runs:
        runs.setdefault("build", {}).setdefault("ios", []).append("(UI tests skipped with --no-ui)")
        runs.pop("ui")
    # The UI tests' build compiles the iOS app, so a separate iOS build would repeat it.
    if "ui" in runs and "build" in runs:
        runs["build"].pop("ios", None)
        if not runs["build"]:
            runs.pop("build")
    ipad = args.ipad or bool(ipad_reasons)
    mac_ui_due = runs.pop("mac-ui", None) if not args.mac_ui else None

    print(f"Changed since {label}, with uncommitted work: {len(files)} file(s)")
    if not files:
        print("Nothing changed; nothing to test.")
        return 0
    if "raw" in runs and "core" in runs:
        runs["raw"].setdefault(None, []).extend(r for rs in runs.pop("core").values() for r in rs)
    order = [s for s in SLICES if s in runs]
    if not order:
        print("Nothing to run for these changes (documentation or files no test covers).")
    for slice_ in order:
        details = runs[slice_]
        reasons = sorted({r for rs in details.values() for r in rs})
        what = {
            "core": "EditorCore unit tests",
            "raw": "EditorCore unit tests and the real-RAW tests",
            "budgets": "memory budgets on a real 61 MP RAW, alone",
            "models": "AI model tests",
            "thread": "EditorCore under the Thread Sanitizer",
            "memory": "EditorCore under the Address and UB Sanitizers",
            "scripts": "syntax check",
            "ui": lambda: "UI tests on " + ("iPhone SE and iPad mini" if ipad else "iPhone SE") + ": "
                          + ", ".join(sorted(d for d in details if d)),
            "build": lambda: "compile the app for " + " and ".join(
                {"ios": "the iOS Simulator", "mac": "macOS", "all": "macOS and iOS"}[d] for d in sorted(d for d in details if d)),
        }[slice_]
        what = what() if callable(what) else what
        shown = reasons[:4] + ([f"… {len(reasons) - 4} more"] if len(reasons) > 4 else [])
        print(f"  {slice_:8} {what}")
        for r in shown:
            print(f"             ← {r}")
    if ipad and "ui" in runs:
        print(f"  (iPad too: {', '.join(ipad_reasons[:3]) if ipad_reasons else '--ipad'})")
    if mac_ui_due:
        reasons = sorted({r for rs in mac_ui_due.values() for r in rs})
        print(f"  Not run: the Mac UI tests take over the mouse; run `just test-mac-ui` when the Mac is free,")
        print(f"           or pass --mac-ui.  ← {', '.join(reasons[:3])}")
    if uncovered:
        print(f"  No test covers: {', '.join(uncovered[:6])}{' …' if len(uncovered) > 6 else ''}")
    if args.plan:
        return 0

    results = []

    def stage(slice_, name, command, env=None, limit=None):
        if results and not all(ok for _, ok, _ in results) and not args.keep_going:
            results.append((name, None, 0))
            return
        ok, seconds = run(name, command, env, limit)
        results.append((name, ok, seconds))

    fixtures = {"EDITORCORE_RAW_FIXTURES": os.path.join(ROOT, "Fixtures")}
    if "core" in runs or "raw" in runs:
        if "raw" in runs:
            # The RAW tests need the fixtures; the XCTest timings only print numbers on a Mac.
            stage("raw", "unit and RAW tests", ["scripts/test-fast.sh", "--skip", "PerformanceTests"], fixtures)
        else:
            stage("core", "unit tests", ["scripts/test-fast.sh"])
    if "budgets" in runs:
        # ~20 s; a path that starts allocating far more usually crawls too (masks back at
        # full resolution took minutes a frame), so it gets a limit.
        stage("budgets", "memory budgets", ["scripts/test-fast.sh", "--filter", "MemoryBudget"],
              {**fixtures, "EDITORCORE_MEMORY_BUDGETS": "1"}, limit=300)
    if "models" in runs:
        if not os.path.exists(os.path.join(ROOT, "Models")):
            subprocess.run(["just", "link-models"], cwd=ROOT) if shutil_which("just") else None
        stage("models", "model tests", ["scripts/test-fast.sh", "--models", "--filter",
                                         "InpaintTests|DiffusionInpaintTests|DepthModelTests"])
    if "thread" in runs:
        stage("thread", "Thread Sanitizer", ["scripts/test-sanitizers.sh", "--only", "thread"])
    if "memory" in runs:
        stage("memory", "Address and UB Sanitizers", ["scripts/test-sanitizers.sh", "--only", "address"])
    if "scripts" in runs:
        paths = sorted({r for rs in runs["scripts"].values() for r in rs if not r.startswith("--")})
        print("\n▶ script syntax")
        started = time.time()
        results.append(("script syntax", syntax_check(paths), time.time() - started))
    if "build" in runs:
        platforms = set(d for d in runs["build"] if d)
        if "all" in platforms:
            stage("build", "build (macOS, iOS Simulator, iOS)", ["scripts/build.sh"])
        else:
            if "ios" in platforms:
                stage("build", "build for the iOS Simulator", ["scripts/build.sh", "--ios-simulator"])
            if "mac" in platforms:
                stage("build", "build for macOS", ["scripts/build.sh", "--mac"])
    if "ui" in runs:
        shards = sorted(d for d in runs["ui"] if d)
        devices = "iPhone SE (3rd generation)" + (",iPad mini (A17 Pro)" if ipad else "")
        command = ["scripts/test-ui.sh", "--devices", devices]
        for shard in shards:
            command += ["--only", shard]
        # Two simulators at most for a focused run: the pool's other slots stay free for
        # other agents.
        stage("ui", "UI tests", command, {"UI_SIMS": os.environ.get("UI_SIMS", "2")})
    if "mac-ui" in runs:
        stage("mac-ui", "Mac UI tests", ["scripts/test-mac-ui.sh"])

    print()
    for name, ok, seconds in results:
        state = "PASS" if ok else ("skip" if ok is None else "FAIL")
        print(f"{state:5} {seconds:6.0f} s  {name}{'  (after an earlier failure; --keep-going runs it)' if ok is None else ''}")
    failed = any(ok is False for _, ok, _ in results)
    if "ui" in runs and not failed:
        print("Screenshots of the screens walked: build/ui-screenshots/")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
