#!/usr/bin/env python3
"""Stops secrets and private data from reaching the repo, which is public on GitHub.

    scripts/check-secrets.py           the staged changes (the pre-commit hook)
    scripts/check-secrets.py --push    the commits a push would send, read from the
                                       pre-push hook's stdin, messages included
    scripts/check-secrets.py --all     every tracked file

It flags:
- the values in the git-ignored local config (Config/AppStoreConnect.env, the App Store
  Connect .p8 key it names, Config/Signing.local.xcconfig), read here at run time so the
  values themselves never appear in this file;
- private keys and API tokens (GitHub, Anthropic, OpenAI, AWS, Slack, Google, Hugging Face);
- email addresses other than the app's public feedback address and noreply/example ones,
  since TestFlight crash reports and feedback carry testers' emails;
- home-folder paths (/Users/<name>/), which Mac crash logs and local paths carry;
- files that only hold secrets or private data: keys, profiles, .env files, crash logs.

scripts/hooks/ runs it before every commit and push once a clone opts in with
`git config core.hooksPath scripts/hooks`. If it flags something that really is public,
reword it or ask the maintainer; don't skip the hook.
"""
import os, pathlib, re, subprocess, sys

REPO = pathlib.Path(__file__).resolve().parent.parent
SELF = "scripts/check-secrets.py"  # its own patterns would match themselves

PATTERNS = {
    "a private key": r"-----BEGIN [A-Z ]*PRIVATE KEY-----",
    "a GitHub token": r"\bgh[pousr]_[A-Za-z0-9]{36}\b|\bgithub_pat_[A-Za-z0-9_]{22,}",
    "an Anthropic API key": r"\bsk-ant-[A-Za-z0-9_-]{20,}",
    "an OpenAI API key": r"\bsk-(?:proj-)?[A-Za-z0-9_-]{32,}",
    "an AWS access key": r"\bAKIA[0-9A-Z]{16}\b",
    "a Slack token": r"\bxox[abopsr]-[A-Za-z0-9-]{10,}",
    "a Google API key": r"\bAIza[0-9A-Za-z_-]{35}\b",
    "a Hugging Face token": r"\bhf_[A-Za-z0-9]{30,}\b",
    "a home-folder path": r"/Users/(?!Shared/)[A-Za-z0-9._-]+/",
}
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}")
PUBLIC_EMAIL = re.compile(r"^(?:noreply@.*|.*@users\.noreply\.github\.com|.*@example\.(?:com|org|net)|git@github\.com)$", re.I)
SECRET_FILE = re.compile(
    r"\.(?:p8|p12|pfx|pem|mobileprovision|provisionprofile|ips|crash)$|(?:^|/)\.env$|(?:^|/)AuthKey_"
    r"|(?:^|/)AppStoreConnect\.env$|(?:^|/)Signing\.local\.xcconfig$|(?:^|/)CLAUDE\.local\.md$", re.I)


def git(*args, stdin=None):
    return subprocess.run(["git", *args], cwd=REPO, capture_output=True, text=True, input=stdin).stdout


def checkouts():
    """This checkout and the main one: in a worktree, the git-ignored config lives only in the main checkout."""
    common = pathlib.Path(git("rev-parse", "--path-format=absolute", "--git-common-dir").strip())
    return {REPO, common.parent}


def local_secrets():
    """{value: where it comes from} for the values in the git-ignored local config."""
    found = {}
    for root in checkouts():
        for name in ("Config/AppStoreConnect.env", "Config/Signing.local.xcconfig"):
            path = root / name
            if not path.exists():
                continue
            for line in path.read_text().splitlines():
                line = line.strip().removeprefix("export ")
                if "=" not in line or line.startswith(("#", "//")):
                    continue
                key, value = (s.strip() for s in line.split("=", 1))
                value = value.strip("\"'")
                if key == "ASC_KEY_PATH":
                    key_file = pathlib.Path(os.path.expanduser(os.path.expandvars(value)))
                    if key_file.exists():
                        for body in key_file.read_text().splitlines():
                            if len(body) >= 40 and "-----" not in body:
                                found[body] = f"the App Store Connect key ({key_file.name})"
                elif len(value) >= 6:
                    found[value] = f"{name} ({key})"
    return found


def public_emails():
    """The app's feedback address is public on purpose: problem reports go there."""
    source = REPO / "App/Shared/Feedback/FeedbackCenter.swift"
    text = source.read_text() if source.exists() else ""
    return {m.lower() for m in re.findall(r'static let email = "([^"]+)"', text)}


class Checker:
    def __init__(self):
        self.secrets = local_secrets()
        self.allowed = public_emails()
        self.findings = []

    def text(self, where, line, path=""):
        for value, origin in self.secrets.items():
            if value in line:
                self.findings.append(f"{where}: a value from {origin}")
        if path == SELF:
            return
        for what, pattern in PATTERNS.items():
            if re.search(pattern, line):
                self.findings.append(f"{where}: {what}")
        for email in EMAIL.findall(line):
            if not PUBLIC_EMAIL.match(email) and email.lower() not in self.allowed:
                self.findings.append(f"{where}: an email address ({mask(email)})")

    def file(self, where, path):
        if SECRET_FILE.search(path) and not path.endswith(".example"):
            self.findings.append(f"{where}: {path} is a file for secrets or private data")

    def diff(self, label, patch):
        """Added lines of a unified diff (from `git diff -U0` or `git show -U0`)."""
        path = ""
        for line in patch.splitlines():
            if line.startswith("+++ "):
                path = line[6:] if line.startswith("+++ b/") else ""
                if path:
                    self.file(label, path)
            elif line.startswith("+") and path:
                self.text(f"{label} {path}", line[1:], path)


def mask(email):
    user, _, domain = email.partition("@")
    return f"{user[:2]}…@{domain}"


def main():
    checker = Checker()
    mode = sys.argv[1] if len(sys.argv) > 1 else "--staged"
    if mode == "--staged":
        checker.diff("staged", git("diff", "--cached", "-U0", "--no-color", "--no-ext-diff", "--diff-filter=ACMR"))
    elif mode == "--push":
        zero = "0" * 40
        for line in sys.stdin.read().splitlines():
            _, local, _, remote = line.split()
            if local == zero:
                continue  # deleting a branch sends nothing
            span = [local, "--not", "--remotes"] if remote == zero else [f"{remote}..{local}"]
            for commit in git("rev-list", *span).split():
                short = commit[:7]
                for message_line in git("log", "-1", "--format=%B", commit).splitlines():
                    checker.text(f"commit {short} message", message_line)
                checker.diff(f"commit {short}", git("show", "-U0", "--no-color", "--no-ext-diff", "--format=", commit))
    elif mode == "--all":
        for path in git("ls-files").splitlines():
            checker.file("tracked", path)
            full = REPO / path
            try:
                lines = full.read_text().splitlines() if full.is_file() and not full.is_symlink() else []
            except (UnicodeDecodeError, OSError):
                continue
            for number, line in enumerate(lines, 1):
                checker.text(f"{path}:{number}", line, path)
    else:
        sys.exit(__doc__)

    if checker.findings:
        print("Secrets or private data would reach the repo, which is public on GitHub:", file=sys.stderr)
        for finding in dict.fromkeys(checker.findings):
            print(f"  {finding}", file=sys.stderr)
        print("Take them out (git-ignored config, or a placeholder). See scripts/check-secrets.py.", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
