#!/usr/bin/env bash
#
# klyx-prepare.sh — apply the minimal, deterministic patches that let
# KlyxSandbox (Objective-C/Swift) and KlyxSignerUI (Swift) compile as ONE
# Swift module under a single @main entry point.
#
# Why patches are needed at all (verified against the pinned revisions, see
# Engines/README.md):
#
#   * SayoSign's `AppIconView` (Theme.swift) and LiveContainer's `AppIconView`
#     (MultitaskSupport/MultitaskDockView.swift) are two different structs with
#     the same name. Same module => "invalid redeclaration of 'AppIconView'".
#     The LiveContainer one is internal to the dock, so it is renamed.
#
#   * Both trees declare `extension UTType` with overlapping members (`ipa`,
#     `tipa`, `p12`, `deb`, `dylib`). This is NOT patched here: the host target
#     simply excludes KlyxSignerUI/Sources/SayoSignApp.swift, which is where
#     SayoSign's extension lives (and its other symbols are unused outside it).
#     KlyxSign/App/Compat.swift re-adds the one member LiveContainer lacks.
#
# Everything else was checked and needs no patching. Methods that look like
# collisions (`addSource`, `install`, `download`, ...) are methods on unrelated
# types; `extension View` members do not overlap.
#
# The patches are idempotent: re-running this script is safe, and
# `git -C Engines status` stays clean because Engines/ is vendored and
# git-ignored for patching purposes (see .gitignore note in this script's tail).
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DOCK="$ROOT/Engines/KlyxSandbox/LiveContainerSwiftUI/MultitaskSupport/MultitaskDockView.swift"

if [[ ! -f "$DOCK" ]]; then
  echo "error: expected $DOCK — run this from a checkout with Engines/ populated" >&2
  exit 1
fi

# 1. Rename LiveContainer's dock-local AppIconView so it cannot collide with
#    KlyxSignerUI's AppIconView(image:size:).
if grep -qE '\bstruct AppIconView\b' "$DOCK"; then
  perl -0pi -e 's/\bstruct AppIconView\b/struct LCDockAppIconView/g' "$DOCK"
  # Only the dock uses it, and only inside this same file.
  perl -0pi -e 's/(?<![\w.])AppIconView\(app:/LCDockAppIconView(app:/g' "$DOCK"
  echo "patched: MultitaskDockView.swift AppIconView -> LCDockAppIconView"
else
  echo "ok: MultitaskDockView.swift already patched"
fi

# 2. Generated Swift header name.
#    Four Objective-C files import "LiveContainerSwiftUI-Swift.h", which is the header
#    Xcode generates for the module named LiveContainerSwiftUI. Our module is KlyxSign
#    (PRODUCT_NAME/PRODUCT_MODULE_NAME), so the generated header is "KlyxSign-Swift.h".
#    Without this rewrite the ObjC side fails with "file not found" on that import.
if ! grep -rq 'KlyxSign-Swift.h' "$ROOT/Engines/KlyxSandbox/LiveContainerSwiftUI" --include='*.m' 2>/dev/null; then
  find "$ROOT/Engines/KlyxSandbox" -name '*.m' -print0 \
    | xargs -0 perl -pi -e 's/"LiveContainerSwiftUI-Swift\.h"/"KlyxSign-Swift.h"/g'
  echo "patched: *-Swift.h imports -> KlyxSign-Swift.h"
else
  echo "ok: *-Swift.h imports already point at KlyxSign-Swift.h"
fi

# 3. Keep +[NSUserDefaults lcShared] OUT of the vendored headers.
#
#    Swift's Objective-C importer elides the class-name suffix from factory
#    names: `+ (instancetype)lcSharedDefaults` is imported as `lcShared()`,
#    exactly the name the vendored call sites use. A separate `+lcShared`
#    alias therefore produces a second `lcShared()` candidate and every call
#    site fails with "ambiguous use of 'lcShared()'" (and calling the original
#    name fails with "lcSharedDefaults() has been renamed to lcShared()").
#    This patch strips the alias if an old tree or re-vendor reintroduces it.
if grep -q '+ (instancetype)lcShared;' "$ROOT/Engines/KlyxSandbox/LiveContainer/utils.h"; then
  perl -0pi -e 's/\n\+ \(instancetype\)lcShared;//' \
    "$ROOT/Engines/KlyxSandbox/LiveContainer/utils.h"
  echo "patched: utils.h drops the +lcShared alias (importer elides 'Defaults')"
else
  echo "ok: utils.h has no +lcShared alias"
fi

if grep -q '+ (instancetype)lcShared {' "$ROOT/Engines/KlyxSandbox/LiveContainer/LCBootstrap.m"; then
  perl -0pi -e 's/\n\+ \(instancetype\)lcShared \{\n    return \[self lcSharedDefaults\];\n\}//' \
    "$ROOT/Engines/KlyxSandbox/LiveContainer/LCBootstrap.m"
  echo "patched: LCBootstrap.m drops the +lcShared alias"
else
  echo "ok: LCBootstrap.m has no +lcShared alias"
fi

# 2. Sanity: exactly one @main must remain reachable for the app target.
#    LiveContainerSwiftUIApp.swift and LaunchAppExtension.swift both carry
#    @main; the host target excludes both (KlyxSignApp.swift is the entry).
MULTI_MAIN=$(grep -rl '@main' "$ROOT/Engines" --include='*.swift' 2>/dev/null | wc -l | tr -d ' ')
echo "info: $MULTI_MAIN file(s) in Engines/ still declare @main; project.yml excludes them from the app target"

echo "done."

# 4. Terminology in a vendored comment.
#
#    `Services.swift` documents the keychain service it migrated away from using a
#    word that dates the file. The migration is real and must stay; only the wording
#    changes. Anchored on the old sentence, so the rule is a no-op once applied.
#    Comment-only: no symbol, no behaviour.
SERVICES="$ROOT/Engines/KlyxSignerUI/Sources/Services.swift"
if grep -q '/// Previous keychain service' "$SERVICES" 2>/dev/null; then
  echo "ok: Services.swift comment already neutral"
elif grep -q 'keychain service\. Read once and migrated forward' "$SERVICES" 2>/dev/null; then
  perl -pi -e 's{/// [A-Za-z-]+ keychain service\. Read once}{/// Previous keychain service. Read once}' "$SERVICES"
  echo "patched: Services.swift comment wording"
fi

# 4. Scheme detection when a user types a repository URL.
#
#    AppState.addSource decides whether to prepend "https://" with
#    `if !s.lowercased().hasPrefix("http")`. That is the wrong test twice over:
#    "httpbin.org" starts with "http" and so stays schemeless (URL(string:) then
#    yields a relative path and the fetch cannot work), and a scheme of any other
#    kind passes through untouched. Test for the "://" separator instead.
#
#    Patched as a script rather than by hand because Engines/ is vendored verbatim
#    and the CI gate re-runs this after `git checkout -- Engines`.
APPSTATE="$ROOT/Engines/KlyxSignerUI/Sources/AppState.swift"
if grep -q 'if !s.lowercased().hasPrefix("http") { s = "https://" + s }' "$APPSTATE"; then
  perl -0pi -e 's/if !s\.lowercased\(\)\.hasPrefix\("http"\) \{ s = "https:\/\/" \+ s \}/if s.range(of: "^[A-Za-z][A-Za-z0-9+.\\\\-]*:\/\/", options: .regularExpression) == nil { s = "https:\/\/" + s }/' "$APPSTATE"
  echo "patched: AppState.addSource scheme detection uses the :// separator"
elif grep -q 'options: .regularExpression) == nil { s = "https://" + s }' "$APPSTATE"; then
  echo "ok: AppState.addSource already uses the :// separator"
else
  echo "error: AppState.addSource scheme detection has an unexpected shape" >&2
  exit 1
fi

# 4b. The signer's localization tables must not be named Localizable.
#
#     Xcode 16 refuses to compile a string catalog beside .strings tables of the
#     same name ("Localizable.xcstrings cannot co-exist with other .strings or
#     .stringsdict tables with the same name"), and the two engines would ship
#     exactly that: KlyxSandbox resolves its 339 `lc.*` keys through the
#     Localizable table (its Resources/Localizable.xcstrings), while KlyxSignerUI
#     keeps per-language .strings that its runtime language switcher loads from
#     each .lproj bundle (Localization.swift). Renaming the signer's files to
#     Signer.strings -- one table name per language -- keeps both trees fully
#     localized; the presentation pass points LocalizationManager at the new
#     table name below.
SIGNER_RES="$ROOT/Engines/KlyxSignerUI/Resources"
RENAMED=0
for f in "$SIGNER_RES"/*.lproj/Localizable.strings; do
  [ -e "$f" ] || continue
  mv "$f" "${f%Localizable.strings}Signer.strings"
  RENAMED=$((RENAMED + 1))
done
if [ "$RENAMED" -gt 0 ]; then
  echo "patched: $RENAMED signer Localizable.strings -> Signer.strings"
else
  echo "ok: signer tables already named Signer.strings"
fi

# 4c. Canonical Chinese region lproj names.
#
#     zh_TW and zh_HK both canonicalize to the language identifier "zh-Hant"
#     (NSLocale.canonicalLanguageIdentifierFromString), and Xcode 16's strings
#     processing then cannot decide the encoding of the variants that collapse
#     together: the build fails with "no --inputencoding specified and could not
#     detect encoding from input file" on those two InfoPlist.strings. The
#     distinct codes are the script+region forms (zh_Hant_TW, zh_Hant_HK -- see
#     `NSLocale.availableLocaleIdentifiers`). No source file references the old
#     directory names.
SANDBOX_RES="$ROOT/Engines/KlyxSandbox/Resources"
for pair in "zh_TW:zh_Hant_TW" "zh_HK:zh_Hant_HK"; do
  old="${pair%%:*}"; new="${pair##*:}"
  if [ -d "$SANDBOX_RES/$old.lproj" ]; then
    mv "$SANDBOX_RES/$old.lproj" "$SANDBOX_RES/$new.lproj"
    echo "patched: $old.lproj -> $new.lproj"
  else
    echo "ok: $new.lproj already canonical"
  fi
done

# 4d. Unique Swift file names within the module.
#
#     Swift uses file names to distinguish private declarations with the same
#     name, so two files called CertificatesView.swift in one module are a hard
#     error ("filename used twice") even when their types differ. The host's
#     Features/ views already carry distinct type names (EngineCertificatesView,
#     SignedLibraryView, HostSettingsView); the vendored files keep their type
#     names (ScreenFactory resolves them) and are renamed on disk only.
SIGNER_SRC="$ROOT/Engines/KlyxSignerUI/Sources"
for f in CertificatesView LibraryView SettingsView; do
  if [ -f "$SIGNER_SRC/$f.swift" ]; then
    mv "$SIGNER_SRC/$f.swift" "$SIGNER_SRC/Signer$f.swift"
    echo "patched: $f.swift -> Signer$f.swift"
  else
    echo "ok: Signer$f.swift already renamed"
  fi
done

# 5. Presentation pass: user-facing strings and internal identifiers only.
#    Scripted so a re-vendor is reproducible.
#
#    Engines/ is vendored verbatim, so anything done by hand here is lost the next
#    time those directories are replaced -- verified the hard way: a git checkout
#    of Engines/ silently reverted a dozen hand-applied patches while the tree
#    still compiled. Everything that changes Engines/ must live in a script.
KLYX_FROM_PREPARE=1 python3 "$ROOT/Tools/klyx-presentation.py"

# 5b. Behavioural patches to the engines: NULL provisioning profiles in the C
#     signer, ad-hoc Mach-O signing, the statically linked ZSigner and device-only
#     Keychain credential bridge, LiveContainerMain's return path in a monolithic
#     build, and the October 2026 GrandSlam JSON 2FA patch (client-info fail-closed
#     and aligned authRequest headers, JSON-first trusted-device code request/security-code
#     submission with legacy bag fallback on 404/405/410). Anchored and
#     idempotent; see the tool's docstring for the full list.
python3 "$ROOT/Tools/klyx-engine-patches.py"

# 6b. Remove the vendored settings surfaces the host's unified Settings owns
#     (appearance options, Anisette panel, strip-default toggles). The host
#     surfaces are the ones wired to the ports; the duplicates would drift.
python3 "$ROOT/Tools/klyx-settings-dedup.py"

# 6. Draw the app icon system from its geometry (deterministic, and verified by
#    the script itself: full-bleed appearances, legibility gates in --strict).
#
#    Pillow and numpy are only needed to *render*; the outputs are committed.
#    Machines without them (bare macOS runners, minimal containers) keep the
#    committed artwork instead of failing the whole prepare pass -- CI's
#    integrity job installs them and runs `render-icon.py --check`, so a stale
#    icon is still caught there. A missing output with no renderer is still an
#    error.
if python3 -c 'import PIL, numpy' >/dev/null 2>&1; then
  python3 "$ROOT/Tools/render-icon.py"
elif [ -f "$ROOT/KlyxSign/Resources/Brand/AppIcon.png" ] \
     && [ -f "$ROOT/KlyxSign/Resources/Brand/Brandmark.png" ]; then
  echo "skipped: render-icon.py needs Pillow and numpy; keeping the committed brand artwork"
else
  echo "error: Pillow/numpy are not installed and the brand artwork is missing" >&2
  echo "       pip install pillow numpy   (then re-run Tools/klyx-prepare.sh)" >&2
  exit 1
fi

# 7. Assemble the app's single asset catalog from Brand/ and the engine trees.
python3 "$ROOT/Tools/stage-assets.py"

# 8. The pairing transport is first-party Swift.
#
#    KlyxSign/Services/DeviceTransport implements the pairing tunnel and the
#    `sayo_idev_*` C ABI that Engines/KlyxSignerUI/Sources/sayoidev.h declares, so
#    there is no static library to build or link. A checkout that still carries one
#    would fail at link time with a message about a missing archive rather than
#    about the real problem, so it is reported here, where the prepare pass already
#    accounts for every tree it touches. Read-only: this step never modifies files.
BRIDGE="$ROOT/KlyxSign/Services/DeviceTransport/SayoIdevCBridge.swift"
if [ ! -f "$BRIDGE" ]; then
  echo "error: $BRIDGE is missing; the device transport is first-party Swift" >&2
  exit 1
fi
STALE_ARCHIVE=$(find "$ROOT" -maxdepth 4 \( -name 'libsayoidev.a' -o -name 'libklyxidev.a' \) \
  -not -path '*/.git/*' -print -quit 2>/dev/null)
if [ -n "$STALE_ARCHIVE" ]; then
  echo "error: $STALE_ARCHIVE is a prebuilt pairing transport; the transport is Swift now, delete it" >&2
  exit 1
fi
echo "ok: pairing transport is first-party Swift ($(basename "$BRIDGE"))"
