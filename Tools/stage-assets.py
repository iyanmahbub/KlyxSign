#!/usr/bin/env python3
"""
stage-assets.py -- assemble KlyxSign's first-party asset catalog.

Run before `xcodegen generate`. Idempotent: assets already present are left alone,
so a second run copies nothing and exits 0.

`KlyxSign/Resources/Brand/` holds the master artwork and four appearance
derivatives produced by `Tools/render-icon.py`:

  AppIcon.png          square, full bleed, opaque RGB
  AppIconDark.png      Dark appearance
  AppIconTinted.png    Tinted appearance
  AppIconClear.png     Clear appearance, RGBA
  Brandmark.png        transparent K emblem
  Brand.png            master artwork

This script stages `AppIcon.appiconset` and `Logo.imageset` from `Brand/` plus
first-party `AccentColor.colorset` and `LaunchBackground.colorset` definitions.
"""

import json
import os
import shutil
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
APPLY = "--check" not in sys.argv

CATALOG = "KlyxSign/Resources/Assets.xcassets"
BRAND = "KlyxSign/Resources/Brand"
SLOT = "%dx%d" % (2 ** 10, 2 ** 10)

OWN = [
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
    ("Logo.imageset", "Brandmark.png", "logo.png", {
        "images": [{"filename": "logo.png", "idiom": "universal"}],
        "info": {"author": "xcode", "version": 1}}),
]

COLORSETS = [
    ("AccentColor.colorset", {
        "colors": [
            {
                "color": {
                    "color-space": "srgb",
                    "components": {
                        "alpha": "1.000",
                        "blue": "0.373",
                        "green": "0.216",
                        "red": "1.000",
                    },
                },
                "idiom": "universal",
            }
        ],
        "info": {"author": "xcode", "version": 1},
    }),
    ("LaunchBackground.colorset", {
        "colors": [
            {
                "color": {
                    "color-space": "srgb",
                    "components": {
                        "alpha": "1.000",
                        "blue": "1.000",
                        "green": "1.000",
                        "red": "1.000",
                    },
                },
                "idiom": "universal",
            },
            {
                "appearances": [{"appearance": "luminosity", "value": "dark"}],
                "color": {
                    "color-space": "srgb",
                    "components": {
                        "alpha": "1.000",
                        "blue": "0.063",
                        "green": "0.047",
                        "red": "0.043",
                    },
                },
                "idiom": "universal",
            },
        ],
        "info": {"author": "xcode", "version": 1},
    }),
]

CATALOG_CONTENTS = {"info": {"author": "xcode", "version": 1}}


def P(*parts):
    return os.path.join(ROOT, *parts)


def write_contents(path, payload, xcode_style=False):
    with open(path, "w", encoding="utf-8") as fh:
        if xcode_style:
            fh.write(json.dumps(payload, indent=2, separators=(",", " : ")))
        else:
            json.dump(payload, fh, indent=2)
        fh.write("\n")


def stage_own_art(dst_root):
    n = 0
    for folder, source, filename, contents in OWN:
        dst_dir = os.path.join(dst_root, folder)
        if APPLY:
            os.makedirs(dst_dir, exist_ok=True)
        for entry in contents.get("images", []):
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
        contents_path = os.path.join(dst_dir, "Contents.json")
        if APPLY and not os.path.exists(contents_path):
            write_contents(contents_path, contents)
    return n, True


def stage_colorsets(dst_root):
    n = 0
    for folder, contents in COLORSETS:
        dst_dir = os.path.join(dst_root, folder)
        contents_path = os.path.join(dst_dir, "Contents.json")
        if os.path.exists(contents_path):
            continue
        n += 1
        if APPLY:
            os.makedirs(dst_dir, exist_ok=True)
            write_contents(contents_path, contents)
    return n, True


def main():
    dst_root = P(CATALOG)
    if APPLY:
        os.makedirs(dst_root, exist_ok=True)
    contents = os.path.join(dst_root, "Contents.json")
    if APPLY and not os.path.exists(contents):
        write_contents(contents, CATALOG_CONTENTS, xcode_style=True)

    own_n, own_ok = stage_own_art(dst_root)
    color_n, color_ok = stage_colorsets(dst_root)
    total = own_n + color_n

    verb = "staged" if APPLY else "would stage"
    print(f"{verb} {total} asset set(s): {own_n} brand, {color_n} color")
    print(f"catalog: {CATALOG}")

    if not (own_ok and color_ok):
        print("error: one or more source assets are missing", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
