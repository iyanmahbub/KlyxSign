#!/usr/bin/env bash
#
# vex-prepare.sh — deterministic pre-generation staging for VexSign.
#
# Stages the single first-party asset catalog (`VexSign/Resources/Assets.xcassets`)
# from `VexSign/Resources/Brand/` and verifies that exactly one `@main` entry
# point exists in `VexSign/`. Leaves a clean `git status` on every run.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

python3 "$ROOT/Tools/stage-assets.py"

MAIN_COUNT=$(grep -rl '^@main' "$ROOT/VexSign" --include='*.swift' | wc -l | tr -d ' ')
if [[ "$MAIN_COUNT" != "1" ]]; then
  echo "error: expected exactly 1 @main in VexSign/, found $MAIN_COUNT" >&2
  exit 1
fi

echo "ok: assets staged and single @main verified"
