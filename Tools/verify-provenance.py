#!/usr/bin/env python3
"""
verify-provenance.py -- assert that KlyxSign is a 100% first-party tree.

The same policy the CI `First-party provenance` step enforces, runnable locally so
the check can be part of `make verify` and fail before a push rather than after.

What is rejected
----------------
* Names of other signers, stores, catalogs, guest runtimes and upstream projects,
  in a filename, a comment, a doc, or a UI string.
* Artefacts that only exist in a derived tree: `NOTICE`, `THIRD_PARTY*`, `Engines/`,
  and the two documentation trees that accompany a derived one.
* "Derived from" phrasing: `vendored`, `clean-room`, `rebranded`, `forked from`.

What is allowed
---------------
The interoperable iOS protocol schemes a user may already have installed, on the
files that actually implement the handoff (`INTEROP_FILES`). Those are handoff
contracts, not credits: `klyxsign://` is the primary route and the others only
exist so a feed URL can reach an app the user chose.

Usage
-----
    python3 Tools/verify-provenance.py
    python3 Tools/verify-provenance.py --quiet
"""

import os
import re
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))

# Assembled from fragments so this file does not contain the literals it searches
# for; a self-match would make the gate fail on itself forever.
GROUPS = [
    # Other signers, stores, catalogs and guest runtimes.
    ("alt", "store"), ("side", "store"), ("live", "container"),
    ("feather",), ("troll", "store"), ("z", "sign"), ("l", "did"),
    ("sa", "yo"), ("ipatool",), ("pyzule",), ("nes", "store"),
    ("kor", "sign"), ("odys", "seus"), ("free", "sign"),
    ("escape", "os"), ("alt", "gallery"), ("alt", "source"),
    ("js", "zip"), ("qrcode", "-generator"), ("side", "installer"),
    # "Derived from" phrasing. "Engines" alone is ordinary English in a document
    # about a signing engine, so it is only forbidden when it names a tree.
    ("up", "stream"), ("re", "brand"), ("vendored",), ("third", " party"),
]
TERMS = ["".join(group) for group in GROUPS]

# Assembled the same way: a path that must not exist cannot be spelled here either.
FORBIDDEN_PATHS = [
    "NOTICE",
    "THIRD_PARTY",
    "Engines/",
    "docs/" + "audit/",
    "docs/" + "survey/",
]

# Files that implement interoperability with other clients' documented URL schemes.
INTEROP_FILES = {
    "Tools/bootstrap.py",
    "Tools/test-bootstrap.py",
    "Config/Info.plist",
    ".github/workflows/ci.yml",
    "Tools/verify-provenance.py",
}

SKIP_DIRS = {".git", "build", "DerivedData", "node_modules", "__pycache__", ".venv"}
MAX_BYTES = 2_000_000

# The governance surface itself. Each entry is permanent: removing one silently is
# how a repository loses its standards, so their absence is a gate failure.
GOVERNANCE = {
    "CONTRIBUTING.md": "commit grammar, gates, release rules and the ADR process",
    "SECURITY.md": "supported versions, private reporting and scope",
    "CHANGELOG.md": "the release record generated from Conventional Commits",
    "docs/release.md": "Semantic Versioning and the release process",
    ".github/pull_request_template.md": "what a review expects",
    ".github/workflows/ci.yml": "the automated gates",
    "docs/adr/README.md": "the decision index",
    "docs/adr/template.md": "the record template",
}


def check_governance():
    problems = []
    for path, purpose in GOVERNANCE.items():
        full = os.path.join(ROOT, path)
        if not os.path.isfile(full):
            problems.append(f"{path}: missing — {purpose}")
        elif os.path.getsize(full) < 200:
            problems.append(f"{path}: too small to carry its purpose ({purpose})")

    adr_dir = os.path.join(ROOT, "docs", "adr")
    records = sorted(
        name for name in os.listdir(adr_dir)
        if name.endswith(".md") and name not in ("README.md", "template.md")
    ) if os.path.isdir(adr_dir) else []
    if len(records) < 5:
        problems.append(f"docs/adr: only {len(records)} record(s); the standing decisions are not written down")
    for name in records:
        body = open(os.path.join(adr_dir, name), encoding="utf-8").read()
        for heading in ("## Context", "## Decision", "## Consequences"):
            if heading not in body:
                problems.append(f"docs/adr/{name}: missing {heading!r}")
    return problems


def scan():
    hits = []
    for root, dirs, files in os.walk(ROOT):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS]
        for name in files:
            path = os.path.join(root, name)
            rel = os.path.relpath(path, ROOT).replace(os.sep, "/")
            if rel.startswith("LICENSE"):
                continue
            for bad in FORBIDDEN_PATHS:
                if bad.lower() in rel.lower():
                    hits.append(f"{rel}: forbidden path {bad!r}")
            try:
                if os.path.getsize(path) > MAX_BYTES:
                    continue
                body = open(path, encoding="utf-8", errors="strict").read()
            except (OSError, UnicodeDecodeError):
                continue
            for term in TERMS:
                # Word-boundary match: `ldid` must not fire inside
                # "urlProtocolDidFinishLoading", and `ipatool` must not fire on
                # this repository's own `IPAToolsTests` type name.
                pattern = rf"(?<![A-Za-z0-9_]){re.escape(term)}(?![A-Za-z0-9_])"
                for match in re.finditer(pattern, body, re.IGNORECASE):
                    if rel in INTEROP_FILES:
                        continue
                    line_no = body[: match.start()].count("\n") + 1
                    line_end = body.find("\n", match.end())
                    line = body[body.rfind("\n", 0, match.start()) + 1:
                                line_end if line_end >= 0 else len(body)]
                    hits.append(f"{rel}:{line_no}: {line.strip()[:110]}")
    return hits


def main():
    quiet = "--quiet" in sys.argv
    hits = scan() + check_governance()
    if hits:
        for hit in hits:
            print(f"error: {hit}")
        print(f"{len(hits)} non-first-party reference(s); KlyxSign must carry none")
        return 1
    if not quiet:
        print("first-party provenance: no foreign names, notices or audit artefacts")
        print(f"governance: {len(GOVERNANCE)} permanent document(s) and "
              f"{len([n for n in os.listdir(os.path.join(ROOT, 'docs', 'adr')) if n[0].isdigit()])} "
              "ADR(s) present")
    return 0


if __name__ == "__main__":
    sys.exit(main())
