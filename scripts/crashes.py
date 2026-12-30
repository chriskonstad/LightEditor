#!/usr/bin/env python3
"""TestFlight crash reports: which are unaddressed, and where each one crashed.

    scripts/crashes.py              unaddressed reports, newest first, with where each crashed
    scripts/crashes.py --all        every report, with the commits that addressed them
    scripts/crashes.py show <id>    one report in full: the crashed thread, the exception
                                    backtrace and the paths of its files

These are the reports testers send from the TestFlight prompt after a crash (App Store
Connect › TestFlight › Crashes). Each new report's log is downloaded and, when a dSYM with
the crashed binary's UUID is kept, symbolicated. scripts/testflight.sh keeps each build's
dSYMs (and the commit it was archived from) in ~/Library/Developer/LightEditor/dSYMs/.

A report counts as addressed once a commit on main names its ID, as fix commits name
issues: "Don't crash when … (TestFlight crash AABRHKLnvZMxK8ImjnRF9BU)".
Until then it is listed as NEW, or as NOTED once its folder has a notes.md (first line: a
one-line diagnosis), so a diagnosed crash isn't diagnosed again.

Reports and logs stay on this Mac in ~/Library/Developer/LightEditor/crashes/<id>/, not
in the repo: they hold testers' comments and device details. Keep testers' names, emails
and comments out of commits and issues.
"""
import argparse, datetime, json, os, pathlib, re, shutil, subprocess, sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import asc

REPO = pathlib.Path(__file__).resolve().parent.parent
HOME = pathlib.Path.home() / "Library/Developer/LightEditor"
CRASHES = HOME / "crashes"
DSYMS = HOME / "dSYMs"
APP_IMAGE = re.compile(r"/LightEditor[^/]*\.app/")  # the app, its extensions and frameworks
SYMBOLICATOR = "SharedFrameworks/CoreSymbolicationDT.framework/Versions/A/Resources/CrashSymbolicator.py"


def fetch_reports():
    """Every crash report for the app, newest first, with its build number."""
    path = (f"/v1/apps/{asc.APP_ID}/betaFeedbackCrashSubmissions?limit=200&include=build"
            "&fields[builds]=version")
    reports = []
    while path:
        body = asc.check(*asc.call("GET", path), "Listing TestFlight crash reports")
        builds = {b["id"]: b["attributes"]["version"] for b in body.get("included", []) if b["type"] == "builds"}
        for item in body["data"]:
            report = dict(item["attributes"], id=item["id"])
            report.pop("email", None)  # never stored or printed
            build = ((item.get("relationships") or {}).get("build") or {}).get("data") or {}
            report["build"] = builds.get(build.get("id"), "")
            reports.append(report)
        path = body.get("links", {}).get("next", "").removeprefix(asc.BASE)
    return sorted(reports, key=lambda r: r["createdDate"], reverse=True)


def folder(report_id):
    return CRASHES / report_id


def download_log(report):
    """The report's log file, downloading it the first time; None while Apple is still processing it."""
    where = folder(report["id"])
    for name in ("crash.ips", "crash.txt"):
        if (where / name).exists():
            return where / name
    status, body = asc.call("GET", f"/v1/betaFeedbackCrashSubmissions/{report['id']}/crashLog")
    if status == 404:
        return None
    text = asc.check(status, body, "Downloading a crash log")["data"]["attributes"]["logText"]
    where.mkdir(parents=True, exist_ok=True)
    (where / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    path = where / ("crash.ips" if parse_ips(text) else "crash.txt")
    path.write_text(text)
    return path


def parse_ips(text):
    """(header, body) of an .ips crash log, or None for the older text format."""
    first, _, rest = text.partition("\n")
    try:
        header, body = json.loads(first), json.loads(rest)
    except ValueError:
        return None
    return (header, body) if isinstance(body, dict) and "threads" in body else None


def dsym_for(uuid):
    """A kept or Spotlight-indexed dSYM containing the binary with this UUID."""
    uuid = uuid.upper()
    for dsym in sorted(DSYMS.glob("*/*.dSYM")) if DSYMS.exists() else []:
        out = subprocess.run(["dwarfdump", "--uuid", str(dsym)], capture_output=True, text=True).stdout
        if uuid in out.upper():
            return dsym
    found = subprocess.run(["mdfind", f"com_apple_xcode_dsym_uuids == {uuid}"], capture_output=True, text=True).stdout.split()
    return pathlib.Path(found[0]) if found else None


def symbolicate(log):
    """(the log to read, a note on its symbols). Symbolicates an .ips log once, when its dSYMs exist."""
    done = log.with_name("crash.symbolicated.ips")
    if done.exists():
        return done, "symbolicated"
    parsed = parse_ips(log.read_text())
    if not parsed:
        return log, "text-format log, not symbolicated"
    app_images = [i for i in parsed[1].get("usedImages", []) if APP_IMAGE.search(i.get("path", "")) and i.get("uuid")]
    dsyms = {i["uuid"]: dsym_for(i["uuid"]) for i in app_images}
    found = [d for d in dsyms.values() if d]
    if not found:
        return log, "app frames show offsets only: no dSYM with the app's UUID is kept for this build"
    xcode = subprocess.run(["xcode-select", "-p"], capture_output=True, text=True).stdout.strip()
    tool = pathlib.Path(xcode).parent / SYMBOLICATOR
    args = ["python3", str(tool), "--only-missing", "-o", str(done)]
    for dsym in sorted({str(d.resolve()) for d in found}):  # the symbolicator doesn't follow links
        args += ["-d", dsym]
    result = subprocess.run(args + [str(log)], capture_output=True, text=True)
    if result.returncode or not done.exists() or not parse_ips(done.read_text()):
        done.unlink(missing_ok=True)
        return log, f"symbolication failed: {(result.stderr or result.stdout).strip()[-300:]}"
    missing = [uuid for uuid, d in dsyms.items() if not d]
    return done, "symbolicated" + (f" (no dSYM for {', '.join(missing)})" if missing else "")


def frame_lines(frames, images, limit):
    lines = []
    for n, frame in enumerate(frames[:limit]):
        image = images[frame["imageIndex"]] if 0 <= frame.get("imageIndex", -1) < len(images) else {}
        mark = ">" if APP_IMAGE.search(image.get("path", "")) else " "
        where = (f"{frame['symbol']} + {frame.get('symbolLocation', 0)}" if "symbol" in frame
                 else f"+ {hex(frame.get('imageOffset', 0))}")
        source = f"  ({pathlib.Path(frame['sourceFile']).name}:{frame.get('sourceLine', '?')})" if frame.get("sourceFile") else ""
        lines.append(f"  {mark}{n:>3} {image.get('name', '???'):<30} {where}{source}")
    if len(frames) > limit:
        lines.append(f"       … {len(frames) - limit} more")
    return lines


def describe(log, limit):
    """Why and where the app crashed, as lines of text. App frames are marked with >."""
    text = log.read_text()
    parsed = parse_ips(text)
    if not parsed:  # older text format: the exception and the crashed thread as written
        lines = text.splitlines()
        keep = [l for l in lines if l.startswith(("Exception Type", "Exception Subtype", "Termination Reason", "Crashed Thread"))]
        start = next((i for i, l in enumerate(lines) if re.match(r"Thread \d+ Crashed", l)), None)
        if start is not None:
            keep += lines[start:start + limit + 1]
        return ["  " + l for l in keep]
    _, body = parsed
    images = body.get("usedImages", [])
    lines = []
    exception = body.get("exception") or {}
    if exception:
        lines.append(f"  {exception.get('type', '?')} ({exception.get('signal', '?')}) {exception.get('subtype', '')}".rstrip())
    termination = body.get("termination") or {}
    if termination:
        reasons = "; ".join(termination.get("reasons") or termination.get("details") or [])
        lines.append(f"  termination: {termination.get('namespace', '')} {termination.get('indicator', '')} {reasons}".rstrip())
    for image, messages in (body.get("asi") or {}).items():
        for message in messages:
            lines.append(f"  {image}: {message.strip()}")
    threads = body.get("threads") or []
    index = body.get("faultingThread", 0)
    if 0 <= index < len(threads):
        thread = threads[index]
        label = ", ".join(x for x in (thread.get("name"), thread.get("queue")) if x)
        lines.append(f"  thread {index} crashed" + (f" ({label})" if label else "") + ":")
        lines += frame_lines(thread.get("frames", []), images, limit)
    if body.get("lastExceptionBacktrace"):
        lines.append("  last exception backtrace:")
        lines += frame_lines(body["lastExceptionBacktrace"], images, limit)
    return lines


def build_commit(report):
    """The commit a build was archived from: kept with its dSYMs, else guessed from its timestamp number."""
    platform = "macOS" if report.get("appPlatform") == "MAC_OS" else "iOS"
    kept = DSYMS / f"{platform}-{report['build']}" / "commit"
    if kept.exists():
        return kept.read_text().strip()[:7]
    try:
        when = datetime.datetime.strptime(report["build"], "%y%m%d%H%M")
    except ValueError:
        return ""
    out = git("log", "main", "-1", "--format=%h", f"--until={when:%Y-%m-%d %H:%M}:59")
    return f"{out} (guessed from the build time)" if out else ""


def git(*args):
    return subprocess.run(["git", *args], cwd=REPO, capture_output=True, text=True).stdout.strip()


def addressed_by(report_id):
    return git("log", "main", "--format=%h %s", f"--grep={report_id}").splitlines()


def notes(report_id):
    path = folder(report_id) / "notes.md"
    return path.read_text().strip().splitlines()[0] if path.exists() and path.read_text().strip() else ""


def heading(report, status):
    created = datetime.datetime.fromisoformat(report["createdDate"].replace("Z", "+00:00")).astimezone()
    device = report.get("deviceModel", "?").replace("_", ",")
    os_name = {"IPAD": "iPadOS", "MAC": "macOS"}.get(report.get("deviceFamily"), "iOS")
    return (f"{status:<9} {report['id']}  {created:%Y-%m-%d %H:%M}  build {report['build'] or '?'}  "
            f"{device} {os_name} {report.get('osVersion', '?')}")


def print_report(report, status, limit, full):
    print(heading(report, status))
    if report.get("comment"):
        print(f"  tester's comment: {report['comment']!r}")
    if full:
        extra = {k: report.get(k) for k in ("appUptimeInMilliseconds", "diskBytesAvailable", "batteryPercentage",
                                             "connectionType", "screenWidthInPoints", "screenHeightInPoints", "locale")}
        print("  " + ", ".join(f"{k}={v}" for k, v in extra.items() if v is not None))
        print(f"  commit: {build_commit(report) or '?'}")
    log = download_log(report)
    if not log:
        print("  log: not ready yet (App Store Connect is still processing it); try again later")
        return
    readable, note = symbolicate(log)
    print("\n".join(describe(readable, limit)))
    print(f"  log: {readable} ({note})")
    if full and (folder(report["id"]) / "notes.md").exists():
        print(f"  notes: {folder(report['id']) / 'notes.md'}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("command", nargs="?", choices=["show"], help="show one report in full")
    parser.add_argument("id", nargs="?", help="the report ID, from the listing or the App Store Connect URL")
    parser.add_argument("--all", action="store_true", help="include addressed reports")
    args = parser.parse_args()
    asc.load_env()
    reports = fetch_reports()

    if args.command == "show":
        report = next((r for r in reports if r["id"] == args.id), None)
        if not report:
            sys.exit(f"No TestFlight crash report {args.id}")
        commits = addressed_by(report["id"])
        print_report(report, "ADDRESSED" if commits else ("NOTED" if notes(report["id"]) else "NEW"), 40, True)
        for commit in commits:
            print(f"  addressed by {commit}")
        return

    shown = 0
    commits_for = {r["id"]: addressed_by(r["id"]) for r in reports}
    for report in reports:
        commits = commits_for[report["id"]]
        if commits:
            if args.all:
                print(heading(report, "ADDRESSED"))
                for commit in commits:
                    print(f"  by {commit}")
                shown += 1
            continue
        note = notes(report["id"])
        if note:
            print(heading(report, "NOTED"))
            print(f"  {note}")
        else:
            print_report(report, "NEW", 12, False)
        shown += 1
    open_count = sum(1 for commits in commits_for.values() if not commits)
    print(f"\n{len(reports)} crash report{'s' * (len(reports) != 1)}, {open_count} unaddressed." if shown else
          f"No unaddressed crash reports ({len(reports)} in all).")


if __name__ == "__main__":
    main()
