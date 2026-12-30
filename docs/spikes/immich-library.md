# Immich as a library

Issue #11 proposes a self-hosted [Immich](https://immich.app) server as a third kind of library, next to Apple Photos and folders in Files. The maintainer accepted it on 2026-12-29:

- It's off until the user adds their own server in Settings.
- It's always compiled in, with no build flag.
- The app talks only to that server; nothing depends on a service of ours.
- **Edits stay with the photo, on the server**, as they do in Photos (adjustment data) and in folders (sidecars), not only on the device.

This note covers which Immich versions to support, the endpoints, where edits live, and what to check in the contributor's code. The research behind it:

- Immich's OpenAPI specs at `v3.0.0`, `v3.2.0`, `v3.4.3` and `v4.0.1` (`open-api/immich-openapi-specs.json` in `immich-app/immich`), compared endpoint by endpoint.
- The server source at `v4.0.1`.
- The [v3](https://immich.app/blog/v3-migration) and [v4](https://immich.app/blog/v4-migration) migration notes.

## Versions: 3.2.0 and later

| Version | Released |
| --- | --- |
| 3.0.0 | 2026-07-02 |
| 3.1.0 | 2026-07-29 |
| 3.2.0 | 2026-09-10 |
| 3.3.0 | 2026-10-07 |
| 3.4.0 | 2026-11-10 (3.4.3 on 2026-12-16) |
| 4.0.0 | 2026-12-18 (4.0.1 on 2026-12-21) |

v4 is less than two weeks old, so requiring it would shut out most servers. 3.2.0 is the earliest version that one code path can serve:

- **The same API from 3.2.0 to 4.0.1.** Every endpoint below has the same path, parameters and fields in both. The spec differences are OpenAPI 3.0 becoming 3.1 (`nullable` written as union types) and deprecations.
- **Two removals in v4, neither needed.** `size=original` on thumbnails is gone (use `/assets/{id}/original`), and so is `resized` on assets.
- **Cursor paging starts in 3.2.0.** Searches page with `cursor` and `nextCursor`. Before 3.2, there was only the `page` number that v4 deprecates.
- **3.0 and 3.1 differ more:** upload fields, album responses and search defaults changed in 3.0. That's not worth a second code path for servers that are three months out of date.

On connect, check `GET /server/version`:
- Below 3.2.0, refuse with a message saying which version is needed.
- With a newer major version than we've tested, connect anyway and log it.

Only use endpoints marked **Stable** (`x-immich-state`):
- `GET /timeline/buckets` and `/timeline/bucket` are **Internal**, and the web app's private API; use `POST /search/metadata`.
- The bulk `PUT /assets/metadata` is **Beta**; use the per-asset `PUT /assets/{id}/metadata`.

## Endpoints

All of these are Stable in 3.2.0 to 4.0.1. The API key goes in the `x-api-key` header. Since v4, request bodies must be `application/json`.

| What | Request | Key permission |
| --- | --- | --- |
| Is it Immich, and which version | `GET /server/ping`, `GET /server/version` | none |
| What the key may do | `GET /api-keys/me` (its `permissions`) | none |
| Albums | `GET /albums`, `GET /albums/{id}` | `album.read` |
| Photos in a view | `POST /search/metadata` with `type: IMAGE`, `albumIds`, `isFavorite`, `order`, `size`, `cursor`, then `nextCursor` | `asset.read` |
| One photo | `GET /assets/{id}` | `asset.read` |
| Thumbnails and previews | `GET /assets/{id}/thumbnail?size=thumbnail\|preview\|fullsize` (`fullsize` may redirect to the original) | `asset.view` (`asset.download` for the redirect) |
| The original | `GET /assets/{id}/original?edited=false` | `asset.download` |
| Read our edit | `GET /assets/{id}/metadata/{key}` | `asset.read` |
| Save our edit | `PUT /assets/{id}/metadata` | `asset.update` |
| Revert | `DELETE /assets/{id}/metadata/{key}` | `asset.update` |
| Send an edited copy | `POST /assets` (multipart; takes `metadata` items too), then `POST /stacks` with the original's ID first | `asset.upload`, `stack.create` |

Immich API keys have granular permissions:
- **Browsing and editing** need `asset.read`, `asset.view`, `asset.download`, `asset.update` and `album.read`.
- **Sending edited copies** also needs `asset.upload` and `stack.create`.

After connecting, the app reads `GET /api-keys/me` and names any permission that's missing, instead of failing later on a 403.

## Where edits live: asset metadata

Immich keeps free-form metadata per asset (`GET`/`PUT /assets/{id}/metadata`, Stable since v2). In the server:
- It's the `asset_metadata` table: primary key (asset, key), with the value a JSON object in `jsonb` (`server/src/schema/tables/asset-metadata.table.ts`).
- Keys are any string (`z.string()` in `server/src/dtos/asset.dto.ts`); Immich reserves `mobile-app` for itself.
- Rows are deleted with their asset (cascade). Changes go through an audit table, which is how Immich syncs.
- JSON request bodies may be up to 10 MB (`json({ limit: '10mb' })` in `server/src/app.common.ts`). A recipe, masks included, is a few kilobytes.

So the edit is one metadata entry per photo:
- **Key:** `com.chriskonstad.lighteditor`.
- **Value:** `{ "formatIdentifier", "formatVersion", "data" }`.
  - `data` is the base64 of exactly the bytes we store as Photos adjustment data and in `.lightedit` sidecars.
  - That keeps one stored format: `StoredEditsTests` covers Immich too, and an edit moves between libraries unchanged.
- **Conflicts:** the response carries `updatedAt`. Like iCloud sidecar conflicts, check it before writing over a newer edit from another device.
- **Saved previews** (the library grid's look of an edited photo) stay in the app's caches. They can always be rendered again from the original and the recipe.

Immich has non-destructive edits of its own, crop, rotate and mirror (`/assets/{id}/edits`, Beta since v2.5.0; `isEdited` on the asset). Treat them as Photos' edits from other apps are treated:
- open the original with `edited=false`;
- say the photo has Immich edits;
- never remove them.

## Transport and privacy

- **HTTPS by default.** Plain HTTP only to the local network, through `NSAllowsLocalNetworking`, never `NSAllowsArbitraryLoads`. No exceptions to certificate validation; a self-signed server needs its certificate trusted on the device.
- **Local Network prompt:** a server on the local network triggers iOS's prompt, so `NSLocalNetworkUsageDescription` must mention it. The Mac already has `com.apple.security.network.client`.
- **The key lives in the Keychain,** never in `UserDefaults`, URLs or logs. Removing the server deletes the key and the cached thumbnails and originals.
- **Redirects:** `URLSession` copies custom headers onto redirected requests. A redirect to another host would hand it the key, so refuse cross-host redirects in `urlSession(_:task:willPerformHTTPRedirection:newRequest:completionHandler:)`.
- **Privacy:** the privacy policy and ground rule 4 change. The app still collects nothing, so the App Store label stays "Data Not Collected". The policy says the app connects only to your own devices and to a server you add.

## First version

- **Settings:** add a server with its URL and API key. It's checked as above.
- **Library switcher:** the server appears next to Photos and the folders. It uses the same grid, tiles and editor as the other libraries; no separate style or filter chips.
- **Albums:** albums and favorites. RAW+JPEG pairs show as one photo with the RAW preferred, as Photos and folders do.
- **Opening:** originals download through `OriginalsCache` (size cap, readability checks, and the logging from issue #10), as a job in `JobCenter`, and can be cancelled.
- **Saving and reverting:** edits are saved and reverted in asset metadata.
- **Export:** sends an edited copy back as a new asset, stacked with the original. It's an explicit export, never automatic.
- **Not in the first version:** deleting or trashing, adding to albums, changing favorites, video.
- **Remote editing:** an Immich library isn't shared over the peer link in the first version. Each device adds the server itself.
- **Platforms:** iPhone, iPad and Mac.
- **Tests:** EditorCore tests against recorded responses from 3.2 and 4.0 servers, with no live server needed. They cover the version check, missing permissions, paging, the edit round trip and conflicts. Plus a UI test against a stub server.

## Reviewing the contributor's code

Check before merging:

- [ ] Server-supplied file names (`originalFileName`) never become paths unchecked: no `/`, `..` or leading dots. Originals are cached under our own names.
- [ ] The key is only ever in the header, in the Keychain, and out of logs and error messages.
- [ ] Cross-host redirects are refused; TLS validation is untouched.
- [ ] Downloads are size-checked, cancellable and in the job tray; no decoding or networking on the main thread.
- [ ] JSON decoding tolerates unknown fields and `null`s (v4 returns more `null`s, and v5 will return them everywhere).
- [ ] Only Stable endpoints (no `/timeline/*`), and only cursor paging.
- [ ] Edits use asset metadata as above, with the same bytes as Photos and sidecars; nothing edit-related only on the device.
- [ ] A server that's offline, slow or wrong (bad URL, missing permission, too old) gives a clear message, and the other libraries keep working.
- [ ] Works on iPhone, iPad and Mac, and passes the UI audits.
