#!/usr/bin/env python3
"""Submits an uploaded build to App Store review.

    scripts/submit-app-store.py ios 2611221339           version from project.yml
    scripts/submit-app-store.py macos 2611232015 1.0.5
    scripts/submit-app-store.py ios 2611221339 --keep-queued

Creates the App Store version for that platform if it doesn't exist yet, sets its
"What's New" from docs/app-store/listing.md, attaches the build, and submits it for
review. The version releases automatically once Apple approves it.

A new build always replaces a version still waiting for or in review (the
maintainer's rule): that version is withdrawn from review, renumbered to this
version, since App Store Connect allows one version in progress per platform, and
submitted again with the new build. "What's New" covers every version since the one
on sale for that platform, so what a replaced version brought isn't dropped from the
notes; the Mac's leave out the touch-only bullets, those ending in "(iPhone).",
"(iPad)." or "(iPhone and iPad).". When nothing was skipped it's exactly the version's own block,
the text scripts/tag-release.sh puts in the GitHub release.

With --keep-queued it lets an earlier version finish first: while one is still in
review or being released on that platform it changes nothing and exits 75 (try again
later), and if one was rejected it changes nothing and exits 76, for a person to look at.

Run it after scripts/testflight.sh has uploaded the build; it waits for App Store
Connect to finish processing. Safe to re-run: it reuses a version that is still
editable, and leaves alone one already in review with this build or on sale.

Authenticates with the App Store Connect API key from Config/AppStoreConnect.env
(ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH). Needs python3 with `cryptography`.
"""
import pathlib, re, sys, time

from asc import APP_ID, call, check, load_env, wait_for_build

PLATFORMS = {"ios": "IOS", "macos": "MAC_OS", "mac": "MAC_OS"}
ROOT = pathlib.Path(__file__).resolve().parent.parent
# States a version can still be edited and submitted in.
EDITABLE = {"PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED",
            "INVALID_BINARY", "DEVELOPER_REMOVED_FROM_SALE"}
# Submitted but not yet approved: a newer build replaces these.
QUEUED = {"WAITING_FOR_REVIEW", "IN_REVIEW"}
# Finished: out, or once out.
SETTLED = {"READY_FOR_SALE", "REPLACED_WITH_NEW_VERSION", "REMOVED_FROM_SALE", "DEVELOPER_REMOVED_FROM_SALE"}
TRY_LATER, NEEDS_A_LOOK = 75, 76  # exit codes with --keep-queued
# Never shipped, so free to take the new version's number.
UNSHIPPED = EDITABLE - {"DEVELOPER_REMOVED_FROM_SALE"}
WHATS_NEW = re.compile(r"^## What's New \((first release|[\d.]+)\)[ \t]*$", re.M)
WHATS_NEW_LIMIT = 4000  # characters App Store Connect accepts
TOUCH_ONLY = ("(iPhone).", "(iPad).", "(iPhone and iPad).")  # how a bullet the Mac doesn't have ends


def project_version() -> str:
    """MARKETING_VERSION from project.yml, the one source for the app's version."""
    text = (ROOT / "project.yml").read_text()
    match = re.search(r'^ *MARKETING_VERSION: *"(.*)"', text, re.M)
    return match.group(1) if match else sys.exit("No MARKETING_VERSION in project.yml")


def parse(version: str) -> tuple:
    return tuple(int(part) for part in version.split("."))


def listing_notes() -> dict:
    """Each version's fenced block under "## What's New (<version>)" in the listing."""
    text = (ROOT / "docs/app-store/listing.md").read_text()
    headings = list(WHATS_NEW.finditer(text))
    notes = {}
    for i, heading in enumerate(headings):
        end = headings[i + 1].start() if i + 1 < len(headings) else len(text)
        blocks = text[heading.end():end].split("```")
        if len(blocks) >= 3:
            notes["1.0" if heading.group(1) == "first release" else heading.group(1)] = blocks[1].strip()
    return notes


def release_notes(version: str, on_sale: str | None, platform: str) -> str:
    """What's New for `version`: its own notes, plus those of any versions this
    platform skipped since `on_sale`, features first and fixes last, without the
    touch-only ones on the Mac."""
    notes = listing_notes()
    covered = [v for v in notes if on_sale and parse(on_sale) < parse(v) < parse(version)]
    if not covered:
        return notes[version]
    covered = sorted(covered + [version], key=parse, reverse=True)
    print(f"What's New covers {', '.join(covered)}: the versions since {on_sale}, the one on sale.")
    lines = [line for v in covered for line in notes[v].splitlines() if line.strip()]
    if platform == "MAC_OS":
        lines = [line for line in lines if not line.endswith(TOUCH_ONLY)]
    fixes = [line for line in lines if line.startswith("• Fixed:")]
    text = "\n".join([line for line in lines if line not in fixes] + fixes)
    if len(text) > WHATS_NEW_LIMIT:
        sys.exit(f"What's New for {', '.join(covered)} is {len(text)} characters, over App Store Connect's "
                 f"{WHATS_NEW_LIMIT}; shorten those notes in docs/app-store/listing.md")
    return text


def platform_versions(platform: str) -> list:
    status, body = call("GET", f"/v1/apps/{APP_ID}/appStoreVersions?filter[platform]={platform}&limit=50"
                               f"&fields[appStoreVersions]=versionString,appStoreState")
    return check(status, body, "Listing the versions").get("data", [])


def on_sale_version(platform: str) -> str | None:
    live = [v["attributes"]["versionString"] for v in platform_versions(platform)
            if v["attributes"]["appStoreState"] == "READY_FOR_SALE"]
    return max(live, key=parse) if live else None


def attached_build(version_id: str) -> str | None:
    status, body = call("GET", f"/v1/appStoreVersions/{version_id}/build?fields[builds]=version")
    build = check(status, body, "Reading the attached build").get("data")
    return build["attributes"]["version"] if build else None


def version_state(version_id: str) -> str:
    status, body = call("GET", f"/v1/appStoreVersions/{version_id}?fields[appStoreVersions]=appStoreState")
    return check(status, body, "Reading the version")["data"]["attributes"]["appStoreState"]


def withdraw(version: dict, platform: str, timeout=10 * 60):
    """Cancels the platform's review submission, leaving the version editable
    (DEVELOPER_REJECTED)."""
    name = f"{version['attributes']['versionString']} ({platform})"
    status, body = call("GET", f"/v1/reviewSubmissions?filter[app]={APP_ID}&filter[platform]={platform}"
                               f"&filter[state]=WAITING_FOR_REVIEW,IN_REVIEW&fields[reviewSubmissions]=state")
    for submission in check(status, body, "Looking for the submission in review").get("data", []):
        check(*call("PATCH", f"/v1/reviewSubmissions/{submission['id']}", {"data": {
            "type": "reviewSubmissions", "id": submission["id"], "attributes": {"canceled": True}}}),
              f"Withdrawing {name} from review")
    deadline = time.time() + timeout
    while (state := version_state(version["id"])) not in EDITABLE:
        if time.time() > deadline:
            sys.exit(f"{name} is still {state} {timeout // 60} minutes after withdrawing it; run this script again later")
        print(f"{name}: {state}, waiting for the withdrawal…", flush=True)
        time.sleep(15)
    version["attributes"]["appStoreState"] = state
    print(f"Withdrew {name} from review; this build replaces it.")


def make_room(version: str, platform: str, build: str):
    """Clears the way for `version`: withdraws any version still in review with a
    different build, and renumbers an unshipped one to `version`, since App Store
    Connect allows only one version in progress per platform."""
    versions = platform_versions(platform)
    for v in versions:
        same = v["attributes"]["versionString"] == version and attached_build(v["id"]) == build
        if v["attributes"]["appStoreState"] in QUEUED and not same:
            withdraw(v, platform)
    if any(v["attributes"]["versionString"] == version for v in versions):
        return
    for v in versions:
        if v["attributes"]["appStoreState"] in UNSHIPPED:
            old = v["attributes"]["versionString"]
            check(*call("PATCH", f"/v1/appStoreVersions/{v['id']}", {"data": {
                "type": "appStoreVersions", "id": v["id"], "attributes": {"versionString": version}}}),
                  f"Renumbering {old} to {version}")
            print(f"Renumbered the unshipped {old} ({platform}) to {version}.")
            return


def stop_if_queued(version: str, platform: str):
    """For --keep-queued: exits unless every other version on the platform is settled."""
    others = [(v["attributes"]["versionString"], v["attributes"]["appStoreState"]) for v in platform_versions(platform)
              if v["attributes"]["versionString"] != version and v["attributes"]["appStoreState"] not in SETTLED]
    for old, state in others:
        if state in UNSHIPPED:
            print(f"{old} ({platform}) is {state}, not released: look at it before submitting {version}. Nothing changed.")
            sys.exit(NEEDS_A_LOOK)
    for old, state in others:
        print(f"{old} ({platform}) is still {state}; {version} waits for it. Nothing changed.")
        sys.exit(TRY_LATER)


def find_version(version: str, platform: str):
    status, body = call("GET", f"/v1/apps/{APP_ID}/appStoreVersions?filter[versionString]={version}"
                               f"&filter[platform]={platform}&fields[appStoreVersions]=versionString,appStoreState")
    found = check(status, body, "Looking for the version").get("data", [])
    return found[0] if found else None


def create_version(version: str, platform: str):
    status, body = call("POST", "/v1/appStoreVersions", {"data": {
        "type": "appStoreVersions",
        "attributes": {"platform": platform, "versionString": version, "releaseType": "AFTER_APPROVAL"},
        "relationships": {"app": {"data": {"type": "apps", "id": APP_ID}}}}})
    return check(status, body, f"Creating version {version}")["data"]


def set_release_notes(version_id: str, notes: str):
    status, body = call("GET", f"/v1/appStoreVersions/{version_id}/appStoreVersionLocalizations"
                               f"?fields[appStoreVersionLocalizations]=locale")
    existing = [l for l in check(status, body, "Reading the listing").get("data", [])
                if l["attributes"]["locale"] == "en-US"]
    if existing:
        check(*call("PATCH", f"/v1/appStoreVersionLocalizations/{existing[0]['id']}", {"data": {
            "type": "appStoreVersionLocalizations", "id": existing[0]["id"],
            "attributes": {"whatsNew": notes}}}), "Setting the release notes")
    else:
        check(*call("POST", "/v1/appStoreVersionLocalizations", {"data": {
            "type": "appStoreVersionLocalizations",
            "attributes": {"locale": "en-US", "whatsNew": notes},
            "relationships": {"appStoreVersion": {"data": {"type": "appStoreVersions", "id": version_id}}}}}),
              "Adding the release notes")


def attach_build(version_id: str, build_id: str):
    check(*call("PATCH", f"/v1/appStoreVersions/{version_id}/relationships/build",
                {"data": {"type": "builds", "id": build_id}}), "Attaching the build")


def submit(version_id: str, platform: str):
    """Puts the version in a review submission and submits it."""
    status, body = call("GET", f"/v1/reviewSubmissions?filter[app]={APP_ID}&filter[platform]={platform}"
                               f"&filter[state]=READY_FOR_REVIEW,UNRESOLVED_ISSUES&fields[reviewSubmissions]=state")
    open_submissions = check(status, body, "Looking for an open submission").get("data", [])
    if open_submissions:
        submission = open_submissions[0]
    else:
        status, body = call("POST", "/v1/reviewSubmissions", {"data": {
            "type": "reviewSubmissions", "attributes": {"platform": platform},
            "relationships": {"app": {"data": {"type": "apps", "id": APP_ID}}}}})
        submission = check(status, body, "Creating the review submission")["data"]

    status, body = call("POST", "/v1/reviewSubmissionItems", {"data": {
        "type": "reviewSubmissionItems",
        "relationships": {
            "reviewSubmission": {"data": {"type": "reviewSubmissions", "id": submission["id"]}},
            "appStoreVersion": {"data": {"type": "appStoreVersions", "id": version_id}}}}})
    if status == 409:
        print("The version is already in this review submission.")
    else:
        check(status, body, "Adding the version to the submission")

    status, body = call("PATCH", f"/v1/reviewSubmissions/{submission['id']}", {"data": {
        "type": "reviewSubmissions", "id": submission["id"], "attributes": {"submitted": True}}})
    return check(status, body, "Submitting for review")["data"]["attributes"]["state"]


def main():
    options = [a for a in sys.argv[1:] if a.startswith("--")]
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    if len(args) < 2 or args[0].lower() not in PLATFORMS or set(options) - {"--keep-queued"}:
        sys.exit(__doc__)
    load_env()
    platform = PLATFORMS[args[0].lower()]
    build = args[1]
    version = args[2] if len(args) > 2 else project_version()
    if version not in listing_notes():
        sys.exit(f"No fenced notes under \"## What's New ({version})\" in docs/app-store/listing.md")

    if options:
        stop_if_queued(version, platform)
    build_id = wait_for_build(build, platform)
    make_room(version, platform, build)
    notes = release_notes(version, on_sale_version(platform), platform)
    existing = find_version(version, platform)
    if existing:
        state = existing["attributes"]["appStoreState"]
        if state == "READY_FOR_REVIEW" and attached_build(existing["id"]) == build:
            # An earlier run put it in a review submission, but sending that failed
            # (right after a withdrawal, Apple can answer "not ready to be submitted yet").
            state = submit(existing["id"], platform)
            print(f"Submitted {version} ({platform}) with build {build} for review: {state}.")
            print("It releases automatically once Apple approves it.")
            return
        if state not in EDITABLE:
            sys.exit(f"{version} for {platform} is {state}; nothing to submit.")
        print(f"Reusing the {version} version for {platform} ({state}).")
        version_id = existing["id"]
    else:
        version_id = create_version(version, platform)["id"]
        print(f"Created {version} for {platform}.")

    set_release_notes(version_id, notes)
    attach_build(version_id, build_id)
    state = submit(version_id, platform)
    print(f"Submitted {version} ({platform}) with build {build} for review: {state}.")
    print("It releases automatically once Apple approves it.")


if __name__ == "__main__":
    main()
