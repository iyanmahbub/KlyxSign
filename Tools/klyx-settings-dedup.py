#!/usr/bin/env python3
"""
klyx-settings-dedup.py — remove the settings surfaces from the vendored
SayoSign signer that the host's unified Settings now own, so the app presents
one consistent UI instead of two competing ones.

Section 1 (appearance / Anisette / strip defaults) removes from
Engines/KlyxSignerUI/Sources/SignerSettingsView.swift:

  1a. The Appearance panel's System / Light / Dark option row. The host's
      "Appearance & Experience" section (Features/Settings) owns the 7 curated
      themes and the accent presets, so a second light/dark picker would drift
      out of sync with the theme that is actually applied at the root.
      The Language row in the same panel stays: language switching is a signer
      feature with no host equivalent.

  1b. The whole "Anisette server" panel. The host's "Anisette Source" screen
      (Features/Settings/AnisetteSettingsView) exposes the same presets, the
      custom URL field, reachability checks and client-profile details, and is
      the one the KlyxWorkspace deep link opens.

  1c. The two strip toggles in the Signing panel ("Remove app extensions by
      default", "Remove Watch apps by default"). The host's
      "IPA & Signing Rules" seeds the per-attempt working-copy overrides from
      `KlyxSigningRules` (strip extensions / Watch / App Groups) and applies
      them through the same routing sheet, one storage location per setting.

Section 2 (dead Anisette state) removes the now-unreferenced declarations the
panel consumed: the Anisette @State fields, the serverChoice/showCustomServer
computed bindings, the checkAnisette() probe, and the serverName helper.
Without this the vendored file compiles with "never used" warnings.

Anchored, idempotent and comment-preserving: re-running is a no-op, and the
engine trees stay diff-clean for review.
"""

import os
import re
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
TARGET = os.path.join(ROOT, "Engines/KlyxSignerUI/Sources/SignerSettingsView.swift")

MARK = "KlyxSign: deduplicated against host settings"


def fail(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    sys.exit(1)


def apply_once(src: str, marker: str, transform) -> tuple[str, bool]:
    """Apply `transform` only while `marker` is absent. Returns (src, changed)."""
    if marker in src:
        return src, False
    return transform(src), True


def section1(src: str) -> str:
    # 1a. Appearance option row (System / Light / Dark) + trailing divider.
    pattern = re.compile(
        r"[ \t]*HStack\(spacing: 8\) \{\n[ \t]*AppearanceOption\(.*?"
        r"DividerSoft\(\)\.padding\(\.vertical, 4\)\n",
        re.S,
    )
    src, count = pattern.subn(
        " " * 28 + "// " + MARK + " — appearance options live in the host's Appearance & Experience section.\n",
        src,
        count=1,
    )
    if count == 0:
        fail("could not locate the AppearanceOption row — the vendored file shape changed")

    # 1b. Anisette server panel, from its opening SettingsPanel to the line
    #     immediately before the Apple ID panel.
    start_marker = 'SettingsPanel(title: L("Anisette server"'
    end_marker = 'SettingsPanel(title: L("Apple ID"'
    start = src.find(start_marker)
    end = src.find(end_marker)
    if start == -1 or end == -1 or end < start:
        fail("could not locate the Anisette server / Apple ID panel boundaries")
    src = (src[:start]
           + " " * 24 + "// " + MARK + " — Anisette lives in the host's Anisette Source settings.\n                        "
           + src[end:])

    # 1c. The two strip toggles inside the Signing panel.
    strip_pattern = re.compile(
        r"[ \t]*DividerSoft\(\)\n"
        r"[ \t]*ToggleRow\(title: L\(\"Remove app extensions by default\"\),.*?"
        r"isOn: \$state\.settings\.removeWatchApps\)\n",
        re.S,
    )
    src, count = strip_pattern.subn(
        " " * 28 + "// " + MARK + " — strip defaults live in the host's IPA & Signing Rules.\n",
        src,
        count=1,
    )
    if count == 0:
        fail("could not locate the strip toggles — the vendored file shape changed")
    return src


def section2(src: str) -> str:
    # 2a. The Anisette-only @State fields (anchored as a block; the unrelated
    #     `checking` field in the pairing sheet is outside this anchor).
    block_pattern = re.compile(
        r"[ \t]*@State private var checking = false\n"
        r"[ \t]*@State private var anisetteInfo: \[\(String, String\)\]\?\n"
        r"[ \t]*@State private var anisetteError: String\?\n"
        r"[ \t]*@State private var customServer = false\n"
    )
    src, count = block_pattern.subn(
        " " * 4 + "// " + MARK + " — Anisette state lives in the host's Anisette Source settings.\n",
        src,
        count=1,
    )
    if count == 0:
        fail("could not locate the Anisette @State block")

    # 2b. serverChoice + showCustomServer computed properties.
    choice_pattern = re.compile(
        r"([ \t]*var serverChoice: Binding<String> \{\n.*?\n[ \t]*\}\n"
        r"\n[ \t]*var showCustomServer: Bool \{\n.*?\n[ \t]*\}\n)",
        re.S,
    )
    src, count = choice_pattern.subn(
        " " * 4 + "// " + MARK + " — server selection happens in the host's Anisette Source settings.\n",
        src,
        count=1,
    )
    if count == 0:
        fail("could not locate the serverChoice / showCustomServer block")

    # 2c. checkAnisette() probe. Inner braces are indented deeper than the
    #     closing brace of the func, so a 4-space closing brace ends the match.
    probe_pattern = re.compile(
        r"([ \t]*func checkAnisette\(\) async \{\n(?:[ \t]{8,}.*\n|\n)*?[ \t]{4}\}\n)"
    )
    src, count = probe_pattern.subn(
        " " * 4 + "// " + MARK + " — the reachability check lives in the host's Anisette Source settings.\n",
        src,
        count=1,
    )
    if count == 0:
        fail("could not locate the checkAnisette() probe")

    # 2d. serverName helper (was used only by the removed panel).
    name_pattern = re.compile(
        r"[ \t]*private var serverName: String \{\n.*?\n[ \t]*\}\n",
        re.S,
    )
    src, count = name_pattern.subn(
        " " * 4 + "// " + MARK + " — the server label is derived by the host's Anisette Source settings.\n",
        src,
        count=1,
    )
    if count == 0:
        fail("could not locate the serverName helper")
    return src


def main() -> None:
    if not os.path.isfile(TARGET):
        fail(f"expected {TARGET} — run from a checkout with Engines/ populated")

    src = open(TARGET, encoding="utf-8").read()

    src, changed1 = apply_once(src, f"{MARK} — appearance options", section1)
    src, changed2 = apply_once(src, f"{MARK} — Anisette state", section2)

    if not changed1 and not changed2:
        print("ok: SignerSettingsView.swift already deduplicated")
        return

    with open(TARGET, "w", encoding="utf-8") as handle:
        handle.write(src)
    applied = []
    if changed1:
        applied.append("appearance/anisette-panel/strip-toggles")
    if changed2:
        applied.append("dead Anisette state")
    print(f"patched: SignerSettingsView.swift deduplicated ({', '.join(applied)})")


if __name__ == "__main__":
    main()
