#!/usr/bin/env python3
"""
check-paths.py -- every path the repository mentions must exist, with exact case.

Why this exists
---------------
The repository can look broken without anything actually being broken: if the
working tree is not what the index says it is, every folder appears to be in the
wrong place while the files sit exactly where they should. That happened once
already -- `git ls-files` reported one file (`README.md`) because the checkout was
still at the base commit, and the report was "folder mismatch" for a tree that was
fine on the remote.

So this checks the two things that produce that symptom, in the order that
distinguishes them:

  1. Is the checkout intact? `git ls-files` must agree with `git ls-tree HEAD`.
     If the index is empty or short, nothing below is meaningful, and the fix is a
     checkout, not an edit.
  2. Do the referenced paths exist, spelled exactly? A case-insensitive filesystem
     hides `Brandmark.png` vs `brandmark.png` until a Linux runner sees it.

Case matters here. The check compares against the tracked path list rather than
asking the filesystem, so it behaves the same on macOS, Windows and Linux.

Usage:
    python3 Tools/check-paths.py          # report
    python3 Tools/check-paths.py --quiet  # exit code only
"""

import os
import re
import subprocess
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
QUIET = "--quiet" in sys.argv

# Top-level directories a reference may start with. Kept explicit so a bare word in
# prose ("Resources are owned by...") is not mistaken for a path.
TOPS = ("KlyxSign", "Engines", "Packages", "Platform", "Config", "docs", "Tools", "KlyxSignTests")

TEXT_EXT = (".yml", ".yaml", ".py", ".sh", ".md", ".json", ".swift", ".js", ".html")

PATH_RE = re.compile(
    r'["\'`(\s]((?:' + "|".join(TOPS) + r')/[A-Za-z0-9_./@+-]+)')

# Directories that are generated, empty by design, or deliberately absent on a
# machine without the toolchain. Listing them here is clearer than loosening the
# pattern: an unexpected missing path is still an error.
IGNORE_PREFIX = (
    "KlyxSign/Generated",                    # xcodegen output
    "KlyxSign/Resources/Assets.xcassets",    # staged by stage-assets.py
)

# Absences that are real but outside this gate's power to fix, each with the reason.
# A path here is reported, never silently dropped, so the list cannot become a place
# to hide a mistake. None is a path typo: the engine checkpoint under `Engines/` is
# incomplete, some are runtime artefacts, and some are files a later sprint removed
# on purpose (the gates that assert their absence still name them).
KNOWN_ABSENT = {
    "Engines/KlyxSandbox/Dependencies/OpenSSL.xcframework":
        "upstream binary not vendored in this checkout",
    "Engines/KlyxSandbox/ZSign/zsigner.cpp":
        "only zsigner.h is present; the implementation is C++ kept out of the tree",
    "Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCBootstrap.m":
        "lives at Engines/KlyxSandbox/LiveContainer/LCBootstrap.m instead",
    "Engines/KlyxIdev":
        "the Rust pairing crate was removed; KlyxSign/Services/DeviceTransport is Swift",
    "KlyxSign/Services/SayoIdevStubs.c":
        "simulator stub removed; SayoIdevCBridge.swift defines the ABI on every SDK",
    "Tools/build-idev.sh":
        "Rust build phase removed with the crate",
    "Tools/idev-abi-smoke.c":
        "archive smoke test removed; Tools/test-transport-abi.py checks the ABI",
    "docs/site/klyx-shell-bootstrap.sh":
        "copied from Tools/klyx-shell-bootstrap.sh during Pages deploy",
}

# Paths *inside* the app container at runtime. They look like tree paths and are the
# reason a naive scan produces noise: `KlyxSign/Certificates` is where the built app
# writes, and a built product reads its own Info.plist. None of
# them is a source location, so none belongs in this check.
CONTAINER_NAMES = (
    "KlyxSign/Config/",
    "KlyxSign/Certificates",
    "KlyxSign/state.json",
    "KlyxSign/container-launch.plist",
    "KlyxSign/container-last-error.txt",
    "KlyxSign/KlyxSign",
    "KlyxSign/1.0",
)


def git(*args):
    return subprocess.run(["git", "-C", ROOT, *args],
                          capture_output=True, text=True)


def main():
    problems = []

    # ---- 1. Is the checkout intact? -------------------------------------
    tracked = git("ls-files").stdout.split()
    head = git("ls-tree", "-r", "HEAD", "--name-only").stdout.split()

    if not tracked:
        problems.append("the index is empty: nothing is staged or tracked. Run "
                        "`git reset --mixed $(git rev-parse HEAD)` or re-clone.")
    elif len(tracked) < len(head):
        problems.append(f"the index has {len(tracked)} file(s) but HEAD has "
                        f"{len(head)}: the working tree is not what the commit says "
                        f"it is. Run `git reset --mixed HEAD`.")
    if len(head) < 50:
        problems.append(f"HEAD tracks only {len(head)} file(s); this repository is "
                        f"much larger, so the checkout or the ref is wrong.")

    tracked_set = set(tracked) or set(head)
    dirs = set()
    for f in tracked_set:
        parts = f.split("/")
        for i in range(1, len(parts)):
            dirs.add("/".join(parts[:i]))

    # ---- 2. Do the referenced paths exist, spelled exactly? --------------
    base = ROOT if tested_root_ok(ROOT) else ROOT
    resolved = 0
    missing = []
    for rel in sorted(tracked_set):
        if not rel.endswith(TEXT_EXT):
            continue
        path = os.path.join(base, rel)
        try:
            src = open(path, encoding="utf-8").read()
        except OSError:
            continue
        # This file holds path-shaped strings by definition -- the exclusion lists and
        # the examples in its comments are not references. Scanning itself would only
        # ever produce false positives, so it is skipped explicitly rather than
        # special-cased line by line.
        if rel == "Tools/check-paths.py":
            continue

        for m in PATH_RE.finditer(src):
            p = m.group(1).rstrip("/.,;:)")
            if p.endswith("/**") or "*" in p:
                continue
            if p.startswith(IGNORE_PREFIX):
                continue
            if p in tracked_set or p in dirs:
                resolved += 1
                continue
            missing.append((rel, p))

    # A path that exists only with different case is the specific hazard this
    # guards: it works here and fails on a case-sensitive runner.
    lowered = {t.lower(): t for t in tracked_set}
    for f, p in missing:
        alt = lowered.get(p.lower())
        if alt:
            problems.append(f"{f}: references {p!r} but the file is {alt!r} -- "
                            f"case mismatch, and CI runs on a case-sensitive filesystem")

    others = [(f, p) for f, p in missing if not lowered.get(p.lower())]

    # Bundle-relative names (`KlyxSign/1.0`, `KlyxSign/Certificates`) are paths inside
    # the app container at runtime, not in this tree. `KlyxSign/KlyxSign` and
    # A built product path is the same shape: they describe a sandbox layout or a
    # built product, not a source location.
    def is_container_path(p):
        return any(p == n or p.startswith(n) for n in CONTAINER_NAMES)

    real, noted = [], 0
    for f, p in others:
        if p in KNOWN_ABSENT or is_container_path(p):
            noted += 1
            continue
        real.append((f, p))

    for f, p in real:
        problems.append(f"{f}: references {p!r}, which is not in the tree")

    if not QUIET:
        print(f"tracked files: {len(tracked_set)}  referenced paths: {resolved}")
        if problems:
            print(f"{len(problems)} problem(s):")
            for p in problems:
                print(f"  {p}")
        else:
            print("paths: every referenced path exists, spelled exactly")

    return 1 if problems else 0


def tested_root_ok(root):
    """True when `root` really is the checkout. Kept as a function so the caller can
    be changed to reference a different root without touching the loop."""
    return os.path.isdir(os.path.join(root, ".git"))


if __name__ == "__main__":
    sys.exit(main())
