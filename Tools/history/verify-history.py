#!/usr/bin/env python3
"""
verify-history.py -- audit a rebuilt history against the rules it claims to satisfy.

    python3 Tools/history/verify-history.py --branch main --expect <tree>

Checks, in order:
  * one root commit and no merges (linear)
  * every commit is `type(scope): subject` with a type and scope from CONTRIBUTING.md
  * no commit has an empty diff
  * committer timestamps strictly increase
  * `HEAD^{tree}` equals --expect when given
Exit status is non-zero if any check fails.
"""

from __future__ import annotations

import argparse
import re
import subprocess
import sys

TYPES = {"feat", "fix", "refactor", "perf", "test", "docs", "build", "ci", "chore"}
SCOPES = {"app", "signing", "certs", "containers", "discover", "sources", "settings",
          "transport", "core", "design", "docs", "ci", "release", "arch", "tools"}
SUBJECT = re.compile(r"^(feat|fix|refactor|perf|test|docs|build|ci|chore)"
                     r"\(([a-z0-9._/-]+)\)!?: (.+)$")


def git(*args: str) -> str:
    return subprocess.run(["git", *args], capture_output=True, text=True, check=True).stdout


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--branch", default="HEAD")
    parser.add_argument("--expect", default=None, help="expected tree id")
    parser.add_argument("--max-subject", type=int, default=72)
    args = parser.parse_args()

    failures: list[str] = []

    roots = git("rev-list", "--max-parents=0", args.branch).split()
    if len(roots) != 1:
        failures.append(f"{len(roots)} root commits; a linear history has one")
    merges = git("rev-list", "--merges", "--count", args.branch).strip()
    if merges != "0":
        failures.append(f"{merges} merge commits")

    rows = git("log", "--reverse", "--format=%H%x00%ct%x00%s", args.branch).strip().split("\n")
    previous = 0
    counts = {kind: 0 for kind in sorted(TYPES)}
    scopes: set[str] = set()

    for row in rows:
        sha, stamp, subject = row.split("\x00")
        match = SUBJECT.match(subject)
        if not match:
            failures.append(f"{sha[:8]} not conventional: {subject}")
        else:
            kind, scope, summary = match.groups()
            counts[kind] = counts.get(kind, 0) + 1
            scopes.add(scope)
            if scope not in SCOPES:
                failures.append(f"{sha[:8]} scope {scope!r} is not in CONTRIBUTING.md")
            if len(subject) > args.max_subject:
                failures.append(f"{sha[:8]} subject is {len(subject)} characters")
            if summary[:1].isupper():
                failures.append(f"{sha[:8]} subject is not lowercase: {subject}")
            if summary.endswith("."):
                failures.append(f"{sha[:8]} subject ends with a period")
        if int(stamp) <= previous:
            failures.append(f"{sha[:8]} does not advance in time")
        previous = int(stamp)
        changed = git("diff-tree", "--root", "--no-commit-id", "--name-only", "-r", sha).strip()
        if not changed:
            failures.append(f"{sha[:8]} is empty: {subject}")

    tree = git("rev-parse", f"{args.branch}^{{tree}}").strip()
    if args.expect and tree != args.expect:
        failures.append(f"tree {tree} != expected {args.expect}")

    print(f"commits:   {len(rows)}")
    print(f"types:     {', '.join(f'{k} {v}' for k, v in counts.items() if v)}")
    print(f"scopes:    {len(scopes)} distinct")
    print(f"first:     {git('log', '--reverse', '--format=%ad', '--date=short', args.branch).split()[0]}")
    print(f"last:      {git('log', '-1', '--format=%ad', '--date=short', args.branch).strip()}")
    print(f"tree:      {tree}")

    if failures:
        print(f"\n{len(failures)} problem(s):")
        for problem in failures[:20]:
            print(f"  - {problem}")
        return 1
    print("\nhistory verified")
    return 0


if __name__ == "__main__":
    sys.exit(main())
