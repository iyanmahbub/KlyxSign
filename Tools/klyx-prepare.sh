#!/usr/bin/env bash
#
# klyx-prepare.sh — deterministic pre-generation staging for KlyxSign.
#
# Stages the single first-party asset catalog (`KlyxSign/Resources/Assets.xcassets`)
# from `KlyxSign/Resources/Brand/` and verifies that exactly one `@main` entry
# point exists in `KlyxSign/`. Leaves a clean `git status` on every run.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

python3 "$ROOT/Tools/stage-assets.py"

MAIN_COUNT=$(grep -rl '^@main' "$ROOT/KlyxSign" --include='*.swift' | wc -l | tr -d ' ')
if [[ "$MAIN_COUNT" != "1" ]]; then
  echo "error: expected exactly 1 @main in KlyxSign/, found $MAIN_COUNT" >&2
  exit 1
fi

echo "ok: assets staged and single @main verified"
