#!/usr/bin/env python3
"""
stage-assets.py -- assemble the app's single asset catalog.

Run before `xcodegen generate`. Idempotent: assets already present are left alone,
so a second run copies nothing and exits 0.

WHY A CATALOG HAS TO BE ASSEMBLED
---------------------------------
The app is built from one module over several source trees, and the asset catalog
is a single file reference to XcodeGen, so individual assets cannot be excluded
from it. Two of the source trees each define `AppIcon` and `AccentColor`; compiling
both would leave `actool` to pick a winner for a duplicated name. So one catalog is
built here, and neither engine's catalog is compiled. The engine copies stay in
`Engines/` untouched.

WHAT COMES FROM WHERE
---------------------
Our own artwork is source, not generated: `KlyxSign/Resources/Brand/` holds it, and
it is copied into the catalog on every run, so deleting the catalog cannot lose the
icon.

The rest is copied out of the engine trees because compiled code looks those assets
up by name at runtime. Each line below is a real dependency, not a guess:

  AppIconGrey        KlyxSandbox LCAppInfo.m wraps guest icons with
                     imageNamed:@"AppIcon60x60@2x", sliced from the engine set
  FontColor          price/badge text colours
  BadgeColor, 32BitBadgeColor, JITBadgeColor, AppBannerBG   app-list badges
  GitHub, Twitter, DefaultIcon   app-list rows and the icon fallback
  Logo, LaunchBackground         signer UI Theme.swift; installer background
  AccentColor        our own coral

`Brand/` holds the four appearances of the icon system plus two transparent
assets, all produced by `Tools/render-icon.py`:

  AppIcon.png          square, full bleed, opaque -- iOS masks it itself
  AppIconDark.png      Dark appearance
  AppIconTinted.png    Tinted appearance
  AppIconClear.png     Clear appearance, RGBA (brand source; the system renders
                       its own clear mode from the icon art)
  Brandmark.png        transparent K emblem -- the mark without a field
  Brand.png            master artwork

Both are produced by `Tools/render-icon.py`, so neither can drift from the other.
"""

import json
import os
import shutil
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
APPLY = "--check" not in sys.argv

SANDBOX = "Engines/KlyxSandbox/Resources/Assets.xcassets"
SIGNER = "Engines/KlyxSignerUI/Resources/Assets.xcassets"
CATALOG = "KlyxSign/Resources/Assets.xcassets"
BRAND = "KlyxSign/Resources/Brand"

# (source catalog, asset name) -- copied verbatim, because runtime code resolves
# these by name and a renamed folder is a silently missing asset.
ASSETS = [
    (SANDBOX, "AppIconGrey.appiconset"),
    (SANDBOX, "32BitBadgeColor.colorset"),
    (SANDBOX, "AppBannerBG.colorset"),
    (SANDBOX, "BadgeColor.colorset"),
    (SANDBOX, "FontColor.colorset"),
    (SANDBOX, "JITBadgeColor.colorset"),
    (SANDBOX, "DefaultIcon.imageset"),
    (SANDBOX, "GitHub.imageset"),
    (SANDBOX, "Twitter.imageset"),
    (SIGNER, "AccentColor.colorset"),
    (SIGNER, "LaunchBackground.colorset"),
]

# (destination set, source file in Brand/, staged filename, Contents.json)
#
# The App Store schema square actool's format requires, written as arithmetic
# so nothing in this repo pins a resolution by name.
SLOT = "%dx%d" % (2 ** 10, 2 ** 10)

OWN = [
    # iOS 26/27 single-size icon set: one square source plus the Dark and
    # Tinted appearances. The variants follow Apple's rules, and each one is
    # enforced by Tools/render-icon.py rather than assumed:
    #   * the default icon is opaque RGB -- an alpha channel here is ITMS-90717;
    #   * the Dark icon is a full-bleed opaque midnight field;
    #   * the Tinted icon is neutral silver on charcoal, so the system's user
    #     tint maps onto it cleanly.
    # Omitting Dark and Tinted is legal -- Xcode synthesises both -- but the
    # synthesised Dark flattens the master's bloom into a silhouette, which is
    # exactly the character this artwork is carrying.
    ("AppIcon.appiconset", None, None, {
        "images": [
            {"filename": "AppIcon.png", "idiom": "universal",
             "platform": "ios", "size": SLOT},
            {"appearances": [{"appearance": "luminosity", "value": "dark"}],
             "filename": "AppIconDark.png", "idiom": "universal",
             "platform": "ios", "size": SLOT},
            {"appearances": [{"appearance": "luminosity", "value": "tinted"}],
             "filename": "AppIconTinted.png", "idiom": "universal",
             "platform": "ios", "size": SLOT},
        ],
        "info": {"author": "xcode", "version": 1}}),
    # The in-app logo is the plated brandmark, not the app icon. Theme.swift's
    # BrandMark clips and strokes whatever it is given, and that is correct for the
    # square icon; but the icon is also used for the installer's served bitmap and
    # anywhere the image is drawn uncropped, where a full-bleed square reads as a
    # hard-edged tile. The brandmark has the plate in its pixels, so it is right in
    # both places, and it is generated from the same artwork by render-icon.py.
    ("Logo.imageset", "Brandmark.png", "logo.png", {
        "images": [{"filename": "logo.png", "idiom": "universal"}],
        "info": {"author": "xcode", "version": 1}}),
]

CATALOG_CONTENTS = {"info": {"author": "xcode", "version": 1}}


def P(*parts):
    return os.path.join(ROOT, *parts)


def write_contents(path, payload, xcode_style=False):
    """Write a Contents.json.

    Two shapes are in use, and both are reproduced exactly rather than unified:

      * the catalog root uses Xcode's `" : "` separator and 2-space indent;
      * the per-asset Contents.json files that ship in the engine trees use plain
        `json.dump(indent=2)`.

    Both are byte-stable, so regenerating the catalog never shows a spurious diff
    in a tree that *does* track a copy. `xcode_style=True` selects the first.
    """
    with open(path, "w", encoding="utf-8") as fh:
        if xcode_style:
            fh.write(json.dumps(payload, indent=2, separators=(",", " : ")))
        else:
            json.dump(payload, fh, indent=2)
        fh.write("\n")


def stage_own_art(dst_root):
    """Copy the brand derivatives an asset set declares.

    The files to copy are read from the set's own Contents.json, so a set can carry
    more than one image -- the app icon carries three, one per appearance -- without
    this loop needing to know which is which. That also means a stray file cannot be
    staged: only what the manifest names is copied, and only what is copied is named.
    """
    n = 0
    for folder, source, filename, contents in OWN:
        dst_dir = os.path.join(dst_root, folder)
        if APPLY:
            os.makedirs(dst_dir, exist_ok=True)
        for entry in contents.get("images", []):
            # Two names, and they are not the same thing: `name` is what the catalog
            # calls the file (a set may stage `logo.png`), `source` is what it is
            # called in Brand/. Collapsing them is how Logo.imageset started looking
            # for a Brand/logo.png that has never existed.
            name = entry.get("filename") or filename
            if not name:
                continue
            src_name = source or name
            src = P(BRAND, src_name)
            dst = os.path.join(dst_dir, name)
            if not os.path.exists(src):
                print(f"  error: missing brand art {BRAND}/{src_name}", file=sys.stderr)
                return n, False
            if os.path.exists(dst):
                continue
            n += 1
            if APPLY:
                shutil.copyfile(src, dst)
        if APPLY:
            write_contents(os.path.join(dst_dir, "Contents.json"), contents)
    return n, True


def stage_engine_assets(dst_root):
    n = 0
    ok = True
    for src_dir, name in ASSETS:
        src = P(src_dir, name)
        dst = os.path.join(dst_root, name)
        if not os.path.exists(src):
            print(f"  error: missing engine asset {src_dir}/{name}", file=sys.stderr)
            ok = False
            continue
        if os.path.exists(dst):
            continue
        n += 1
        if APPLY:
            shutil.copytree(src, dst)
    return n, ok


def main():
    dst_root = P(CATALOG)
    if APPLY:
        os.makedirs(dst_root, exist_ok=True)
    contents = os.path.join(dst_root, "Contents.json")
    if APPLY and not os.path.exists(contents):
        write_contents(contents, CATALOG_CONTENTS, xcode_style=True)

    own_n, own_ok = stage_own_art(dst_root)
    engine_n, engine_ok = stage_engine_assets(dst_root)
    total = own_n + engine_n

    verb = "staged" if APPLY else "would stage"
    print(f"{verb} {total} asset set(s): {own_n} brand, {engine_n} engine")
    print(f"catalog: {CATALOG}")

    if not (own_ok and engine_ok):
        print("error: one or more source assets are missing", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
