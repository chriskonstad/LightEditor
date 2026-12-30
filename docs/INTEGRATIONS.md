# Libraries and services

What it takes to connect LightEditor to anything outside the device. A **library** is a place photos already live: Apple Photos, folders in Files, an Immich server. A **service** is somewhere the user sends part of a photo for processing, for example better inpainting. Read this before proposing or building either, and use the checklist at the end to flag what needs the maintainer.

Immich (issue #11, `docs/spikes/immich-library.md`) is the worked example for a library. Optional cloud inpainting (`docs/spikes/cloud-inpaint.md`) is being researched as the first service.

## The short version

1. **Everything works on the device.** A library or service is opt-in and adds something. Nothing the app already does may come to depend on it.
2. **No servers of ours.** We never run, rent or pay for a server or proxy, and the app ships no API keys of ours. The user brings their own: their own server, or their own account or key with a service.
3. **Off until the user turns it on,** in Settings. Removing it deletes its credentials and caches.
4. **Edits live with the photo,** in the library's own per-photo storage, as the same bytes everywhere. Never only on the device.
5. **We never change the user's photos.** We write the edit, and new copies when the user exports one. Nothing else.
6. **Apple's frameworks only.** A third-party dependency needs the maintainer's yes first; there are none today.
7. **The user knows what leaves the device:** to whom, what, and when.

## Libraries

### Browsed in place

The app has no catalog or database of its own. A library is read where it is, with no import and no copy of the library. Everything the app keeps about a library on the device is a cache it can rebuild: thumbnails, previews, downloaded originals (`OriginalsCache`), listing snapshots. Deleting the app, or removing the library, loses nothing the user made.

### Where edits live

Each library keeps the edit in its own storage for that photo:

| Library | Where the edit is | What the library shows for an edited photo |
| --- | --- | --- |
| Apple Photos | The photo's adjustment data (`PHAdjustmentData`: format identifier, version, data) | The rendered image we save with it, which Photos shows everywhere |
| Folders in Files | A sidecar next to the photo, `<file name>.lightedit` | A 1024 px preview in the app's caches |
| Immich (in progress) | One asset metadata entry, key `com.chriskonstad.lighteditor`, value `{ formatIdentifier, formatVersion, data }` with `data` in base64 | A preview in the app's caches |

The stored bytes are the same in every library: `AdjustmentFormat.encode(recipe)`, the recipe as zlib-compressed JSON. So:
- an edit moves between libraries unchanged;
- one format is versioned and migrated;
- `StoredEditsTests` covers every library against what each release stored.

A new library stores those bytes in whatever per-photo storage it offers, with the format identifier and version beside them.

Rules for every library:

- **Never only on the device.** If a catalog has no per-photo storage a client may write, it can't be a library. Flag it rather than storing edits locally.
- **The recipe is the edit.** Rendering is a pure function of (original, recipe). Masks are recipes (shapes, strokes, AI model and seed), never bitmaps.
- **Other apps' edits are left alone.** A photo edited elsewhere (Photos' own edits, another app's, Immich's crop and rotate) opens from the original with a note, `StoredEdit.foreign`. Our save replaces only our own edit, and only after the user edits.
- **An edit we can't read** opens the original with a note and stays untouched until the user makes new changes (`StoredEdit.unreadable`).
- **Conflicts:** before writing over an edit, check that it hasn't changed since we read it: iCloud's conflict versions for sidecars, `updatedAt` for Immich. A newer edit from another device isn't overwritten silently.
- **What we write:** the edit, and new photos or copies when the user explicitly adds or exports them. Never change or delete an original. Never write other files into a user's folder. No bulk management in a first version: trash, albums, favorites.

### The contract: `PhotoLibrary`

A library is a type in `Packages/EditorCore/Sources/EditorCore/Library/` that conforms to `PhotoLibrary`. The app's library switcher, grid, editor, bulk edits and jobs then work with it unchanged.

| Member | What it does |
| --- | --- |
| `displayName`, `authorizationStatus()`, `requestAuthorization()` | Its name in the switcher, and whether the app may use it |
| `albums()`, `assets(in:)` | What to browse. A RAW+JPEG pair is one photo with the RAW preferred, as Photos and folders show it |
| `thumbnail(for:pixelSize:)`, `thumbnails(for:pixelSize:)` | Grid and filmstrip tiles, progressively |
| `quickPreview(for:maxPixelSize:)` | The current look, shown at once while the original loads |
| `beginEditing(_:progress:)` | The original on the device (through `OriginalsCache` for anything downloaded) and the stored edit |
| `supportsEditingFallback`, `beginEditingWithFallback(_:progress:)`, `discardLocalCopy(of:)` | Recovery when a copy of the original won't decode |
| `storedEdit(for:)` | Only the stored edit, for bulk edits |
| `save(_:recipe:rendered:format:)`, `saveBatch(_:)`, `revert(_:)` | Write or remove our edit |
| `addPhoto(fileAt:rawAlternate:)` | A new photo, for explicit exports |
| `changes()` | Changes made elsewhere, so the grid refreshes |
| `savedImageBytes(for:)`, `savedImageOptions(for:format:)` | How big the image saved with an edit is, and how to render it |

The views stay thin: no library logic in `App/`, only the settings to add one and the hooks into the switcher. The library looks the same as the others, with the same grid, tiles and editor, and no style of its own.

## Services

A service processes part of a photo the user chooses to send: for example, generative fill for Remove when the on-device models aren't good enough. Rules on top of the common ones below:

- **An upgrade over an on-device path that keeps working.** Remove and Heal always work on the device; a service is another engine the user picks.
- **The user's own account or key.** Either sign in in the app with OAuth (`ASWebAuthenticationSession`, PKCE, no client secret in the app), or paste their own API key. Both go in the Keychain. There's no account with us and no key of ours, and we never pay for their usage. (As of late 2026 no inpainting service offers a sign-in that bills the user's own account, so it's a pasted key.)
- **Terms that allow it.** Read the service's terms for bring-your-own-key use from someone else's app, consumer use, age limits, and training on what's sent. Rule out services that train on inputs with no opt-out.
- **Send the least that works.** For example, the masked area with enough surroundings, at the size the service needs. Never the whole RAW, and no metadata: strip EXIF and location. Only on an explicit action, never in the background or ahead of time.
- **Say what goes where, and ask first.** Before the first request, a consent screen names the service, what's sent and links its data terms (App Review guideline 5.1.2(i) requires it for third-party AI); Settings repeats it.
- **A service's result is stored in the edit** (maintainer decision, 2026-12-29). On-device engines are reproducible: a Remove spot stores its engine and seed (`variation`), and every device regenerates the same fill. A cloud result can't be regenerated identically: most services take no seed, models retire within a year or two, and calling the service again on each device would cost the user money and give a different fill. So the returned patch, cropped to the spot and compressed, is stored in the edit itself, wherever the library keeps the edit. Service, model and prompt are kept beside it as a record only, and the mask stays a recipe. It's the only image an edit holds. How big a patch can be in each library is still a spike question (`docs/spikes/cloud-inpaint.md`).

## Common rules

### Dependencies

- **Apple's frameworks first:**
  - `URLSession` and Network for connections;
  - Security (Keychain) and AuthenticationServices for sign-in;
  - PhotoKit, Core Image, Vision, Core ML and CryptoKit for the rest.
- **Third-party code only with the maintainer's yes,** asked before writing it. Today the app has none (`THIRD-PARTY.md`). GRDB is pre-approved for a local index, if one is ever needed.
- **No vendor SDKs.** Write a small client for just the endpoints used, so every request can be reviewed, and never generate a client for a whole API. Never use an SDK that includes analytics, crash reporting or tracking.
- Models and anything else bundled must have licenses compatible with MIT, and be listed in `THIRD-PARTY.md` and Settings › Licenses.

### Connections and credentials

- **HTTPS.** Plain HTTP only to the local network, through `NSAllowsLocalNetworking`; never `NSAllowsArbitraryLoads`, and never relax certificate checks.
- **Credentials** live in the Keychain, are sent only in a header, and never appear in URLs, logs or error messages.
- **Redirects:** refuse ones to another host (`URLSession` copies custom headers onto redirects, credentials included).
- **Only a stable API.** Use only endpoints the service documents as stable, and the oldest version that serves them all with one code path. Check the server's version on connect and refuse ones that are too old with a clear message. Decode responses tolerantly: unknown fields and `null`s are fine.
- **Slow, offline or misconfigured:**
  - Requests time out, can be cancelled, and run in `JobCenter` when they take longer than about 100 ms.
  - Nothing networked runs on the main thread.
  - An offline or misconfigured server, or a missing permission, gets a clear message, and the other libraries keep working.
- **Prompts:** a server on the local network triggers iOS's Local Network prompt. Its text (`NSLocalNetworkUsageDescription` in `project.yml`) only mentions remote editing today, so the first such library extends it.

### Privacy and the App Store

- **The privacy policy** (`docs/app-store/privacy-policy.md`) gets a section for each integration when it ships: what's sent, to whom, when, and that it's off until the user turns it on.
- **The App Store privacy label** says "Data Not Collected" today. It stays true while data goes only to the user's own devices and servers. A service the user signs up for themselves still needs checking against Apple's definitions before it ships; flag it.
- **No telemetry, ever,** and no requests the user didn't cause.

### Logging

Problem reports (Settings › Report a Problem) attach this launch's log, so log what explains a failure:
- which integration and its version;
- the endpoint path without a query string;
- status codes, sizes and durations;
- for files, `FileDiagnostics`.

Never log credentials, tokens, server addresses, folder names, prompts or photo content. Use `privacy: .public` only for those safe details.

### Testing

- **EditorCore tests against recorded responses** from every supported version; never a live server or service in tests. Cover the version check, missing permissions, paging, offline, the edit round trip and conflicts.
- **The stored edit:** a library's stored bytes go through `StoredEditsTests`.
- **UI:** a UI test against a stub, a rule in the table at the top of `scripts/test-changed.py`, and the UI audits on iPhone, iPad and Mac.
- **A demo video** (`just ui-tour`) once it works.

## Proposal checklist

Answer these in the issue before writing code. Anything in **Flag** needs the maintainer's explicit yes.

| Question | Flag if… |
| --- | --- |
| Where do edits live? | Anywhere but the library's own per-photo storage; only on the device |
| What does it write to the user's storage? | Anything but our edit and explicit exports; deleting or changing originals |
| Whose servers does it talk to, and when? | A server we'd run or pay for; a request the user didn't cause; anything before it's turned on |
| Whose account or key? | A key or account of ours shipped in the app; a client secret in the app |
| What do the service's terms say? | Training on inputs with no opt-out; no consumer use; an age limit; no bring-your-own-key use from another app |
| What leaves the device? | More than the feature needs; metadata or location; whole originals sent to a service |
| What dependencies? | Any third-party code, SDK or model |
| Which API versions, and how stable? | Internal, alpha or beta endpoints; a version check that can't be done |
| What if it's offline or slow? | Anything blocking; existing features depending on it |
| Does a service's result live in the edit? | Anywhere else: only on the device, or regenerated by calling the service again |
| What do the privacy policy and App Store label need? | The label changes |
| Is it built in for everyone? | Build flags or variants: integrations are always compiled in and turned on in Settings |
