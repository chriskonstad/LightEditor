---
name: release
description: Ship a LightEditor version — bump the version, write the release notes, upload iOS and Mac builds to TestFlight, submit both to App Store review, and tag the release on GitHub. Use for "release 1.0.6", "ship this to the App Store", "submit to the store", "upload a TestFlight build", or "tag the release".
---

# Releasing a version

One version ships both platforms: iPhone/iPad and the Mac, from the same commit and
the same release notes. Work top to bottom; each step says what to check before moving on.

## 1. Version and notes

- Bump `MARKETING_VERSION` in `project.yml`. It's set once at project level so the app
  and the share extension always match; never put it on a target.
- Add the version's notes to `docs/app-store/listing.md` as a fenced block under
  `## What's New (<version>)`. That block is the single source: `scripts/submit-app-store.py`
  sends it to App Store Connect and `scripts/tag-release.sh` puts it in the GitHub release.
  - No price words ("free" in the Mac subtitle was rejected under guideline 2.3.7) and no
    camera brand names.
  - The Mac uses the same notes, so end the bullet with "(iPhone).", "(iPad)." or
    "(iPhone and iPad)." when a feature is iPhone/iPad only.
  - Write what the user sees, and give a fix its own bullet starting "Fixed:".
- Commit the bump and the notes **before** archiving, so the tag can point at the commit
  the builds came from.

## 2. Test

```sh
scripts/test.sh
```

Performance numbers only count from real devices; the Simulator is fine for logic and UI.

## 3. Upload the builds

```sh
scripts/testflight.sh --release-icon          # iPhone and iPad; also sends it to the external "Friends" group
scripts/testflight.sh --mac --release-icon    # the Mac
```

**Always pass `--release-icon` for an App Store build.** Without it the build gets the beta
icon (`AppIconBeta`), which is only for TestFlight-only builds.

Build numbers are timestamps, printed as it archives. Read one back from an archive with:

```sh
/usr/libexec/PlistBuddy -c "Print :ApplicationProperties:CFBundleVersion" build/release/LightEditor-macOS.xcarchive/Info.plist
```

**Export failures are normal and fixable.** After a new target, capability or entitlement,
and for the first Mac export after signing changes, the export step fails with
"Cloud signing permission error", plus "No profiles for …" or "No signing certificate
'Mac App Distribution' found": the App Store Connect API key can't create cloud-managed
profiles or certificates. The archive is already in `build/release`, so don't re-archive —
re-run just the export with the Apple ID signed in to Xcode (no API key):

```sh
xcodebuild -exportArchive -archivePath build/release/LightEditor-macOS.xcarchive -exportPath build/release/export -exportOptionsPlist build/release/ExportOptions.plist -allowProvisioningUpdates
```

The plist says `destination upload`, so this uploads too. Later runs of `scripts/testflight.sh`
work again, because the profile and certificate now exist.

Don't use `--internal-only` for a build meant for the App Store: TestFlight-internal builds
can't be attached to a version.

## 4. Screenshots, when the UI changed

```sh
just screenshots --ios          # or plain `just screenshots` from a terminal for the Mac too; --duo asks for one unfold
just upload-screenshots ios     # replaces each display type that has a folder in build/screenshots/
just upload-screenshots macos
```

Upload before submitting: a version in review can't change its screenshots. Look at
the images first (`docs/app-store/screenshots.md` says which photos are allowed).

## 5. Submit to the App Store

```sh
scripts/submit-app-store.py ios 2611221339
scripts/submit-app-store.py macos 2611232015
```

Each run waits for processing, creates that platform's version if needed, sets its
"What's New" from the listing, attaches the build and submits it. The release type is
"after approval", so an approved version goes live on its own. The script is safe to
re-run, and leaves alone a version on sale or already in review with this build.

**A new build always replaces a queued one** (maintainer's rule, 2026-12-02): don't wait
for an older version to clear review. If the platform has a version waiting for or in
review, the script withdraws it, renumbers that version record to the new version (App
Store Connect allows one version in progress per platform) and submits it with the new
build. Its "What's New" then covers every version since the one on sale for that
platform, so the replaced version's notes aren't lost. The Mac's leave out the bullets
ending in "(iPhone).", "(iPad)." or "(iPhone and iPad).". It stops if the notes pass 4000 characters,
which is after the withdrawal: shorten them in the listing and run it again.

When the maintainer asks to let the earlier version through first, add `--keep-queued`:
the script then never withdraws anything. It exits 75 while an earlier version is still in
review, and 76 if one was rejected.

## 6. Tag it on GitHub

```sh
scripts/tag-release.sh <version> <commit> "iOS build <n>, Mac build <n>"
```

`<commit>` is the one the builds were archived from. This pushes `v<version>` and creates
the GitHub release with the same notes. The maintainer asked for this on every release, so
it needs no separate yes.

Then bring the GitHub issues up to date, following "GitHub issues and releases" in
`CLAUDE.md`. On every open issue this version fixes, and every one whose last comment names a
version this one replaced, post the version and its release link, and say whether it's
waiting for review or already on sale. Don't close anything yet.

## 7. Freeze its stored edits

```sh
just freeze-edits v<version>     # scripts/freeze-stored-edits.sh
```

Builds the tagged release's own EditorCore and freezes the edit it writes into Photos (every
parameter, mask, retouch and output setting, plus its defaults) into
`Packages/EditorCore/Tests/EditorCoreTests/Fixtures/StoredEdits/<version>/`, so every later
version is tested against it (`StoredEditsTests`). A release whose recipe code didn't change
writes nothing. If it says no generator builds, the recipe API changed: update
`scripts/stored-edits/StoredEditGenerator.swift`, keeping the old one as
`StoredEditGenerator-<previous tag>.swift`.

## 8. Finish up

- Add a line to the release checklist at the end of `docs/app-store/review-risks.md`
  saying what was submitted, with both build numbers and the date.
- Commit, and push `main` to its remotes.
- Tell the user both build numbers, and that TestFlight reaches their phone in 5–15 minutes
  while App Store review takes longer.

## 9. Once it's approved

Approval often lands in a later session, so check for it with the query below whenever you
work on issues or the next release. When a platform's version is on sale, post on each issue
waiting on that version that it's out now and on which platforms. Close the issues the rules in
`CLAUDE.md` allow, and leave open any that wait on the reporter to confirm.

## Checking state without the App Store Connect website

`Config/AppStoreConnect.env` is git-ignored, so it exists only in the main checkout. In a
worktree, load it from there first (`set -a; . <main checkout>/Config/AppStoreConnect.env; set +a`).

`scripts/asc.py` is the shared API client. For a one-off query:

```sh
python3 -c "
import sys; sys.path.insert(0, 'scripts')
import asc; asc.load_env()
print(asc.call('GET', f'/v1/apps/{asc.APP_ID}/appStoreVersions?limit=4&fields[appStoreVersions]=versionString,appStoreState,platform')[1])"
```
