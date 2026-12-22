# App Review risks and release checklist

Checked against the build settings in `project.yml` and the code as of October 2026. The first release is iPhone and iPad; the Mac follows.

## Handled

- **Model licenses.** Settings › Licenses (the gear in the library, or "About and Licenses" on the first-run screen) shows the full MIT, Apache-2.0 (LaMa) and CreativeML Open RAIL-M (Stable Diffusion) texts. The first "LaMa + diffusion" removal asks the user to agree to the Open RAIL-M use restrictions; until then new removals default to LaMa. `listing.md` also has optional EULA text for App Store Connect.
- **Usage strings.** `NSPhotoLibraryUsageDescription`, `NSPhotoLibraryAddUsageDescription` and `NSLocalNetworkUsageDescription` are specific and accurate; `NSBonjourServices` lists `_lighteditor._tcp`.
- **Privacy manifest.** `App/Resources/PrivacyInfo.xcprivacy` declares no tracking and no collected data, plus the required reasons for UserDefaults (CA92.1) and file timestamps (C617.1, the decode cache's own files).
- **Debug hooks.** `-ImportFolder` and the Mac debug automation are compiled only into Debug builds. `-FixtureLibrary` and the diagnostics flags exist in Release but only act on launch arguments, which App Store users can't pass.
- **No login, no network, no third-party SDKs,** so there's no demo account to provide and the privacy label is "Data Not Collected".
- **Generative AI.** The diffusion engine only runs inside a user-drawn mask with a fixed "empty background" prompt; users can't type prompts. The review notes in `listing.md` say so.

## Watch for

1. **App size.** The models add about 880 MB (LaMa ~100 MB, Stable Diffusion ~780 MB). Within Apple's limits, but iOS asks before downloading over cellular. If reviewers or users push back, move Stable Diffusion to Apple-hosted Background Assets (a download from Apple's servers on first use).
2. **Trademarks (guideline 5.2.1).** The built-in presets use Fujifilm film simulation names. Settings and THIRD-PARTY.md say they're approximations and trademarks of Fujifilm. If App Review objects, rename them and keep the Fujifilm mapping only for detecting the simulation a RAF was shot with.
3. **Export compliance.** `ITSAppUsesNonExemptEncryption = NO`. The only encryption is CryptoKit (Curve25519, ChaCha20-Poly1305) for the device-to-device link, i.e. Apple OS encryption.
4. **Opening the app from the share extension (1.0.5).** "LightEditor" in Photos' share sheet opens the app by calling the public `UIApplication.open` on the application object in the extension's responder chain, since `NSExtensionContext.open` only works for widgets. If App Review objects, the fallback is a local notification ("Tap to edit in LightEditor") or asking the user to switch to the app, where the pending photo would open.
5. **Name.** "LightEditor" was taken on the App Store when the record was created; the record is "LightEditor RAW". The home-screen name is LightEditor either way.

## Mac

Release Mac builds sign with the team (Debug stays ad-hoc so anyone can build it), and `scripts/testflight.sh --mac` archives and uploads them. LightEditor › Settings… (⌘,) opens the about, privacy and licenses window. The remote-editing identity key uses the data protection keychain on the Mac too: the legacy login keychain blocked launch on a password prompt whenever the app's signature changed. Screenshots come from a Debug build (see `docs/app-store/screenshots.md`).

## Every release

1. Bump `MARKETING_VERSION` in `project.yml` and add the version's "What's New" to `listing.md` (no price words, no camera brands).
2. `scripts/test.sh`, then `scripts/testflight.sh` and `scripts/testflight.sh --mac`. After a new capability or entitlement, the first export of each needs the Apple ID (see the 1.0.2 and 1.0.4 notes below).
3. `scripts/submit-app-store.py ios <build>` and `scripts/submit-app-store.py macos <build>`: each creates that platform's version, sets its "What's New" from `listing.md`, attaches the build and submits it for review. Approved versions release automatically.
4. `scripts/tag-release.sh <version> <commit>`: tags the commit the builds came from as `v<version>` and creates a GitHub release with the same notes.
5. `just freeze-edits v<version>` (`scripts/freeze-stored-edits.sh`): freezes what this release stores in people's photos, so later versions are tested against it. Commit the new `StoredEdits/<version>/`.

`.claude/skills/release/SKILL.md` walks through all of it, including the export failures to expect.

## Release checklist

- [x] In-app licenses and the diffusion agreement.
- [x] `MARKETING_VERSION` 1.0.
- [x] Repository public, so the privacy policy and support URLs resolve.
- [x] App Information, pricing (Free), App Privacy, age rating and the listing text in App Store Connect.
- [x] EU Digital Services Act trader status (not a trader).
- [x] Screenshots per `screenshots.md` (iPhone 6.9", iPad 13", iPhone Duo).
- [x] Build 2610291908 (iOS 27.1 SDK, adds background bulk edits) submitted for review on 2026-10-29, replacing 2610291034 before review began. Upload with plain `scripts/testflight.sh`: `--internal-only` builds can't be attached to an App Store version.
- [x] Approved and released 2026-11-01: https://apps.apple.com/app/lighteditor-raw/id6824085422
- [x] 1.0.1 (build 2611041042) submitted 2026-11-04, released automatically on approval
- [x] 1.0.1 approved and released by 2026-11-07
- [x] 1.0.2 submitted 2026-11-07 for iOS (build 2611070958) and, for the first time, the Mac (build 2611071007), both released automatically on approval. The first Mac export needed the Apple ID (Mac App Store profile and Mac Installer Distribution certificate), like the first export after a new entitlement.
- [x] The Mac's 1.0.2 was rejected for "Free" in the subtitle (guideline 2.3.7). It shipped as 1.0.3 (build 2611101128) with the subtitle "Open-source RAW photo editor", alongside iOS 1.0.3 (build 2611101120).
- [x] 1.0.4 submitted 2026-11-18 for iOS (build 2611182104) and the Mac (build 2611182107), released automatically on approval. iCloud Drive was a new capability, so both exports needed the Apple ID once.
- [x] 1.0.5 submitted 2026-11-23 for iOS (build 2611221339) and the Mac (build 2611232015), released automatically on approval. Both exports needed the Apple ID once: the share extension is a new iOS target, and the Mac distribution certificates aren't cloud-managed for the API key. Submitted with `scripts/submit-app-store.py`, new in this release.
- [x] 1.0.6 submitted 2026-11-27 for iOS (build 2611271125) and the Mac (build 2611271134), released automatically on approval, with new iPhone 6.9" and iPad 13" screenshots uploaded by `scripts/upload-screenshots.py` (the Mac and iPhone Duo sets were kept from earlier versions). The Mac export needed the Apple ID again for its distribution certificates.
- [x] 1.0.6 resubmitted 2026-11-27 with iOS build 2611272053 and Mac build 2611272101 (withdrawn from review before it started, to add opening from Photos on the Mac and three fixes); its v1.0.6 tag and GitHub release moved to their commit, 9b9372f. The Mac export needed the Apple ID again (the share extension is a new Mac target).
- [x] 1.0.7 submitted 2026-11-30 for iOS (build 2611300905) and the Mac (build 2611300914) from commit 1fa7c87, released automatically on approval. Screenshots were kept: the release adds folder libraries and Report a Problem, and the screens the store shots show are unchanged. The Mac export needed the Apple ID again for its distribution certificates. The Mac's 1.0.6 was still IN_REVIEW after three days and blocked a new Mac version (409 ENTITY_ERROR.RELATIONSHIP.INVALID), so it was cancelled (`PATCH /v1/reviewSubmissions/<id>` with `canceled: true`) and, since App Store Connect still refused a second version next to the DEVELOPER_REJECTED one, that version record was renumbered to 1.0.7 (`PATCH /v1/appStoreVersions/<id>`) and submitted. The Mac therefore never shipped 1.0.6; 1.0.7 carries everything it held.
- [x] 1.0.7 screenshots replaced after submitting (user request: the colored sliders were new since the last set). Both platforms were pulled back from WAITING_FOR_REVIEW (`PATCH /v1/reviewSubmissions/<id>` with `canceled: true`, which leaves the version DEVELOPER_REJECTED and editable), the iPhone 6.9", iPad 13" and Mac sets were re-uploaded, and both were submitted again, losing their place in the queue. The iPhone Duo set was kept: capturing it needs someone to press Open pose in Device Hub. `scripts/app-store-screenshots.sh` had been silently skipping the Mac's 03-grading and 05-effects since the presets whose names hold an ampersand lost it to (z) word splitting, and the unmatched glob then aborted the run.
- [x] 1.0.7 iPhone Duo screenshots added 2026-11-30, captured against the maintainer's own unfolded Duo simulator (the pool's boots folded and nothing scriptable unfolds it). Only the iOS version was pulled back for it, so the Mac kept its place in the queue. Two bugs in the capture came out of it: `XCUIScreen.main` on a foldable is the dark outer screen, so the first set was seven solid-black 2034 x 1398 images, and the upright PNG was drawn by points, losing a half pixel (2852 x 2006). Both are fixed; XCUITest still captures one pixel short of what simctl reports, so the Duo PNGs are resized to 2853 x 2007 before upload.
- [x] 1.0.8 submitted 2026-12-02 for iOS (build 2612020820) and the Mac (build 2612020838) from commit 5184cd5, released automatically on approval: the fix for thumbnails and exports looking overexposed next to the editor on HDR screens (user report). iOS was approved and on sale the same morning. The Mac's 1.0.7 was still IN_REVIEW, so it was replaced, per the new rule that a newer build always replaces a queued version: `scripts/submit-app-store.py` now withdraws it, renumbers the record to 1.0.8 and submits the new build, with What's New covering 1.0.6 to 1.0.8, since the Mac still sold 1.0.5. Screenshots kept (no screen changed). The Mac export needed the Apple ID again for its distribution certificates.
- [x] 1.0.9 submitted 2026-12-15 for iOS (build 2612152207) and the Mac (build 2612152217) from commit 5b83b91 with the production `AppIcon` (`--release-icon`), released automatically on approval: uncropped four-corner perspective + H/V stretch sliders, frame-space watermarks with preset & all installed fonts, accessible Undo/Redo + long-press compare + single-tap full screen, sharp library thumbnail retries, stable border slider & evicted AI-mask cache guards, >40% zoom tile stability, and standby-resilient batch export/share. The Mac export needed the Apple ID again for its distribution certificates.
- [x] 1.0.10 submitted 2026-12-21 for iOS only (build 2612210800) from commit 137b9fa with the production `AppIcon` (`--release-icon`), released automatically on approval; the Mac follows separately. It brings the Gray interface, iPhone landscape editing, Undo beside Redo, crash-loop safe open, the Button Shapes fix (#7) and the #3 open fixes. New iPhone 6.9" and iPad 13" screenshots, since the iPhone editor's Undo moved to the top bar (iPhone Duo kept). 1.0.9's train was closed to new builds once 1.0.9 was approved, hence 1.0.10. The first upload failed with a full disk (`Failed to write path for the executable`); the archive's export was re-run alone. The build couldn't go to the external Friends group while an earlier 1.0.10 TestFlight build (2612202144) was still in Beta App Review (422 ANOTHER_BUILD_IN_REVIEW). No new stored edits to freeze.
- [x] 1.0.11 submitted 2026-12-22 for iOS (build 2612221332) and the Mac (build 2612221341) from commit dc1162f with the production `AppIcon` (`--release-icon`), released automatically on approval: swipes over the tone curve scroll the panel instead of changing the curve (#8). The Mac skipped 1.0.10, so its What's New covers both versions. Screenshots kept: the curve looks the same, and only one word of its hint changed on the Mac. The Mac export needed the Apple ID again for its distribution certificates.
- [x] GitHub releases v1.0 to v1.0.11 tagged at the commits each version's builds came from (`scripts/tag-release.sh`).
