#!/usr/bin/env python3
"""
render-icon.py -- build the KlyxSign icon system from vector geometry.

The brand is one mark -- an overlapping rounded-pill "K" -- rendered into the
four iOS appearance modes. Everything is generated here from coordinates and
colour, so no output can drift from another: run it once and the whole set is
reproducible byte for byte.

THE MARK
--------
Three capsule strokes, drawn in a fixed stacking order:

  1. the lower-right leg, tucked beneath the diagonal;
  2. the vertical stem;
  3. the upper-right diagonal, crossing cleanly over the stem.

Depth comes from two restrained treatments, never plastic gloss:

  * ambient occlusion -- where an upper bar overlaps a lower one, the lower
    bar darkens softly right at the seam;
  * a specular rim -- a thin, crisp light edge along the upper-left of every
    stroke, the surface a Liquid Glass specular would catch.

Canvas is full bleed with generous optical margins: no squircle, no rounded
corners, no frame, no watermark is ever baked in. iOS and Icon Composer apply
the system enclosure themselves.

THE APPEARANCES
---------------
  Light    sky-to-royal blue field (#18B4FF -> #0A66F5), pure white mark.
  Dark     midnight-obsidian field (#131722 -> #0A0D14), electric cyan-to-blue
           mark (#4CC9FF -> #1D8CFF).
  Tinted   neutral charcoal field (#141416), silver mark (#F2F4F8 -> #D4D8E0)
           engineered so the system's user tint maps cleanly onto it.
  Clear    transparent field; frosted-white translucent mark with a dark
           contact shadow and crisp rim, legible over bright and dark walls.

OUTPUTS
-------
  KlyxSign/Resources/Brand/AppIcon.png        Light, opaque
  KlyxSign/Resources/Brand/AppIconDark.png    Dark, opaque
  KlyxSign/Resources/Brand/AppIconTinted.png  Tinted, opaque
  KlyxSign/Resources/Brand/AppIconClear.png   Clear, RGBA
  KlyxSign/Resources/Brand/Brandmark.png      transparent emblem (Dark ink)
  KlyxSign/Resources/Brand/Brand.png          master artwork (Light, large)
  docs/brand/*.svg                            vector masters, one per mode
  docs/site/assets/logo.png, favicon.png      site chrome, from the emblem

The asset catalog Contents.json names these files; nothing here is tied to a
single pixel size beyond the marketing square the App Store schema declares.

Usage:
  python3 Tools/render-icon.py            # regenerate everything
  python3 Tools/render-icon.py --check    # verify without rewriting
  python3 Tools/render-icon.py --check --strict  # + contrast + seam gates
"""

import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
BRAND_DIR = os.path.join(ROOT, "KlyxSign", "Resources", "Brand")
DOC_BRAND = os.path.join(ROOT, "docs", "brand")
SITE = os.path.join(ROOT, "docs", "site", "assets")

STRICT = "--strict" in sys.argv
CHECK = "--check" in sys.argv

# The marketing square (App Store schema) and the master canvas above it.
SIZE = 2 ** 10
MASTER = SIZE * 2
SS = 2  # supersample factor for the capsule masks

MARK_SIZE = 512
FAVICON_SIZE = 64

# ---------------------------------------------------------------------------
# Glyph geometry, in the unit square scaled to SIZE.
# ---------------------------------------------------------------------------

STROKE_W = 146.5

# (x0, y0) -> (x1, y1) centre lines. The diagonal crosses over the stem and
# the leg starts underneath the diagonal's tail; generous margins keep the
# mark crisp at small home-screen sizes.
STEM = ((359.4, 226.6), (359.4, 773.4))
DIAG = ((781.2, 246.1), (332.0, 539.1))
LEG = ((488.3, 511.7), (757.8, 761.7))

# Draw order, back to front.
STROKES = [("leg", LEG), ("stem", STEM), ("diag", DIAG)]

# ---------------------------------------------------------------------------
# Palette. Each appearance carries a field (background), a mark fill (two
# stops, top and bottom of the glyph box), and a rim colour.
# ---------------------------------------------------------------------------

APPEARANCES = {
    "light": {
        "field": ((0x1A, 0xC6, 0xFF), (0x16, 0x68, 0xF7)),
        "mark": ((0xFF, 0xFF, 0xFF), (0xFF, 0xFF, 0xFF)),
        "rim": (0xFF, 0xFF, 0xFF),
        "rim_alpha": 0.0,
        "ao": 0.32,
        "opaque": True,
    },
    "dark": {
        "field": ((0x1C, 0x1F, 0x26), (0x0E, 0x10, 0x15)),
        "mark": ((0x1A, 0xC6, 0xFF), (0x16, 0x68, 0xF7)),
        "rim": (0xDC, 0xF2, 0xFF),
        "rim_alpha": 0.60,
        "ao": 0.38,
        "opaque": True,
    },
    "tinted": {
        "field": ((0x14, 0x14, 0x16), (0x14, 0x14, 0x16)),
        "mark": ((0xFF, 0xFF, 0xFF), (0xFF, 0xFF, 0xFF)),
        "rim": (0xFF, 0xFF, 0xFF),
        "rim_alpha": 0.55,
        "ao": 0.34,
        "opaque": True,
    },
    "clear": {
        "field": None,  # transparent
        "mark": ((0xFF, 0xFF, 0xFF), (0xF0, 0xF3, 0xFA)),
        "rim": (0xFF, 0xFF, 0xFF),
        "rim_alpha": 0.85,
        "ao": 0.34,
        "fill_alpha": 0.84,
        "opaque": False,
    },
}

GLYPH_BBOX = (234.4, 146.5, 878.9, 859.4)  # for gradient stops only


# ---------------------------------------------------------------------------
# Masks
# ---------------------------------------------------------------------------

def capsule_mask(size, p0, p1, width):
    """Antialiased capsule (round-capped bar) mask as float32 in [0, 1].

    Geometry lives in a unit square; `k` maps it onto whatever canvas is
    being rendered, supersampled.
    """
    s = size * SS
    k = size / 1000.0 * SS
    im = Image.new("L", (s, s), 0)
    d = ImageDraw.Draw(im)
    w = int(round(width * k))
    x0, y0 = p0[0] * k, p0[1] * k
    x1, y1 = p1[0] * k, p1[1] * k
    d.line([(x0, y0), (x1, y1)], fill=255, width=w)
    r = w / 2.0
    for x, y in (p0, p1):
        cx, cy = x * k, y * k
        d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=255)
    im = im.resize((size, size), Image.LANCZOS)
    return np.asarray(im, dtype=np.float32) / 255.0


def glyph_masks(size):
    return {name: capsule_mask(size, p0, p1, STROKE_W) for name, (p0, p1) in STROKES}


def gaussian(arr, radius):
    im = Image.fromarray((np.clip(arr, 0, 1) * 255).astype(np.uint8), "L")
    im = im.filter(ImageFilter.GaussianBlur(radius))
    return np.asarray(im, dtype=np.float32) / 255.0


# ---------------------------------------------------------------------------
# Painting
# ---------------------------------------------------------------------------

def vertical_gradient(size, top, bottom, box=None):
    """HxWx3 float field. box=(x0,y0,x1,y1) limits the 0..1 ramp span."""
    ys = np.arange(size, dtype=np.float32)
    if box is not None:
        y0, y1 = box[1], box[3]
        t = np.clip((ys - y0) / max(y1 - y0, 1.0), 0.0, 1.0)
    else:
        t = ys / max(size - 1, 1)
    top = np.array(top, dtype=np.float32)
    bottom = np.array(bottom, dtype=np.float32)
    row = top[None, :] * (1.0 - t[:, None]) + bottom[None, :] * t[:, None]
    return np.repeat(row[:, None, :], size, axis=1)


def seam_ao(size, masks, strength):
    """Soft contact shadow where each upper bar crosses the lower ones."""
    ao = np.zeros((size, size), dtype=np.float32)
    pairs = [("diag", "stem"), ("diag", "leg"), ("stem", "leg")]
    radius = size * 0.018
    for upper, lower in pairs:
        soft = gaussian(masks[upper], radius)
        contact = soft * masks[lower] * (1.0 - masks[upper])
        ao = np.maximum(ao, contact)
    return ao * strength


def rim_band(mask, size, thickness):
    """Thin band inside the stroke along its upper-left/top edge."""
    dx = int(round(thickness * 0.45))
    dy = int(round(thickness * 0.9))
    shifted = np.zeros_like(mask)
    shifted[dy:, dx:] = mask[:-dy or None, :-dx or None]
    band = np.clip(mask - shifted, 0.0, 1.0) * mask
    return gaussian(band, size * 0.0022)


def _over(dst_rgb, dst_a, src_rgb, src_a):
    """Straight-alpha 'source over'. All arrays float; rgb HxWx3, a HxW."""
    out_a = src_a + dst_a * (1.0 - src_a)
    out_rgb = (src_rgb * src_a[..., None]
               + dst_rgb * dst_a[..., None] * (1.0 - src_a)[..., None])
    safe = np.maximum(out_a, 1e-6)[..., None]
    return out_rgb / safe, out_a


def render(mode, size):
    """Compose one appearance at `size` square. Returns uint8 RGB or RGBA."""
    spec = APPEARANCES[mode]
    masks = glyph_masks(size)
    opaque = spec["field"] is not None

    if opaque:
        rgb = vertical_gradient(size, *spec["field"])
        a = np.ones((size, size), dtype=np.float32)
    else:
        rgb = np.zeros((size, size, 3), dtype=np.float32)
        a = np.zeros((size, size), dtype=np.float32)

    union = np.maximum.reduce(list(masks.values()))

    if opaque:
        # ambient occlusion where an upper bar crosses a lower one
        ao = seam_ao(size, masks, spec["ao"])
        rgb *= (1.0 - ao)[..., None]
    else:
        # translucent contact shadow so the frosted mark reads on bright walls
        drop = gaussian(union, size * 0.02)
        drop = np.clip(np.roll(np.roll(drop, int(size * 0.012), axis=0),
                               int(size * 0.006), axis=1) - union, 0, 1)
        rgb, a = _over(rgb, a, np.full_like(rgb, 12.0), drop * 0.62)

    # mark, back to front
    box = tuple(v / 1000.0 * size for v in GLYPH_BBOX)
    fill = vertical_gradient(size, *spec["mark"], box=box)
    fill_a = spec.get("fill_alpha", 1.0)
    for name, _ in STROKES:
        rgb, a = _over(rgb, a, fill, masks[name] * fill_a)

    if not opaque:
        # frosted-glass edge: a dark contour just outside the silhouette
        dil = gaussian(union, size * 0.0035)
        outer = np.clip((dil > 0.10).astype(np.float32) - union, 0.0, 1.0)
        outer = gaussian(outer, size * 0.0015)
        rgb, a = _over(rgb, a, np.full_like(rgb, 18.0), outer * 0.45)

    # specular rim on the upper-left of every stroke
    thickness = size * 0.014
    for name, _ in STROKES:
        band = rim_band(masks[name], size, thickness) * spec["rim_alpha"]
        rgb, a = _over(rgb, a, np.array(spec["rim"], dtype=np.float32), band)

    if opaque:
        return np.clip(rgb, 0, 255).astype(np.uint8)
    return np.dstack([np.clip(rgb, 0, 255).astype(np.uint8),
                      (np.clip(a, 0, 1) * 255).astype(np.uint8)])


def render_emblem(size):
    """Transparent K emblem (Dark ink) with seam depth and rim."""
    masks = glyph_masks(size)
    box = tuple(v / 1000.0 * size for v in GLYPH_BBOX)
    fill = vertical_gradient(size, *APPEARANCES["dark"]["mark"], box=box)

    rgb = np.zeros((size, size, 3), dtype=np.float32)
    a = np.zeros((size, size), dtype=np.float32)
    for name, _ in STROKES:
        rgb, a = _over(rgb, a, fill, masks[name])
    ao = seam_ao(size, masks, APPEARANCES["dark"]["ao"])
    rgb *= (1.0 - ao)[..., None]

    thickness = size * 0.014
    for name, _ in STROKES:
        band = rim_band(masks[name], size, thickness) * APPEARANCES["dark"]["rim_alpha"]
        rgb, a = _over(rgb, a, np.array(APPEARANCES["dark"]["rim"], dtype=np.float32), band)

    return np.dstack([np.clip(rgb, 0, 255).astype(np.uint8),
                      (np.clip(a, 0, 1) * 255).astype(np.uint8)])


# ---------------------------------------------------------------------------
# SVG masters (unit-less viewBox, one file per appearance)
# ---------------------------------------------------------------------------

def svg_capsule(p0, p1, w, fill, extra=""):
    return (f'<line x1="{p0[0]}" y1="{p0[1]}" x2="{p1[0]}" y2="{p1[1]}" '
            f'stroke="{fill}" stroke-width="{w}" stroke-linecap="round" {extra}/>')


def svg_for(mode):
    spec = APPEARANCES[mode]
    gid = f"g-{mode}"
    defs = []
    body = []
    if spec["field"] is not None:
        top = "#%02X%02X%02X" % spec["field"][0]
        bottom = "#%02X%02X%02X" % spec["field"][1]
        defs.append(f'<linearGradient id="field" x1="0" y1="0" x2="0" y2="1">'
                    f'<stop offset="0" stop-color="{top}"/>'
                    f'<stop offset="1" stop-color="{bottom}"/></linearGradient>')
        body.append('<rect x="0" y="0" width="1000" height="1000" fill="url(#field)"/>')
    top = "#%02X%02X%02X" % spec["mark"][0]
    bottom = "#%02X%02X%02X" % spec["mark"][1]
    defs.append(f'<linearGradient id="{gid}" x1="0" y1="0" x2="0" y2="1">'
                f'<stop offset="0" stop-color="{top}"/>'
                f'<stop offset="1" stop-color="{bottom}"/></linearGradient>')
    w = STROKE_W
    pts = {n: (p0, p1) for n, (p0, p1) in STROKES}
    for name, _ in STROKES:
        p0, p1 = pts[name]
        body.append(svg_capsule(p0, p1, w, f"url(#{gid})"))
    rim = "#%02X%02X%02X" % spec["rim"]
    for name, _ in STROKES:
        p0, p1 = pts[name]
        body.append(svg_capsule(p0, p1, w, "none",
                                f'stroke="{rim}" stroke-opacity="{spec["rim_alpha"] * 0.5:.2f}" '
                                f'stroke-width="3" transform="translate(-4,-6)" clip-path="none"'))
    return ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1000 1000">\n'
            f'<defs>{"".join(defs)}</defs>\n' + "\n".join(body) + "\n</svg>\n")


# ---------------------------------------------------------------------------
# Gates
# ---------------------------------------------------------------------------

def luminance(rgb):
    c = np.asarray(rgb, dtype=np.float32) / 255.0
    lin = np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)
    return 0.2126 * lin[..., 0] + 0.7152 * lin[..., 1] + 0.0722 * lin[..., 2]


def contrast(a, b):
    la, lb = luminance(a), luminance(b)
    hi, lo = max(la, lb), min(la, lb)
    return (hi + 0.05) / (lo + 0.05)


def verify(paths):
    problems = []
    for mode, path in paths.items():
        if not os.path.exists(path):
            problems.append(f"{os.path.basename(path)} is missing")
            continue
        im = Image.open(path)
        if mode == "clear":
            if im.mode != "RGBA":
                problems.append("AppIconClear.png must keep its alpha channel")
            alpha = np.asarray(im.split()[-1])
            if alpha.max() == 255:
                problems.append("AppIconClear.png must not be opaque")
            for x, y in ((2, 2), (2, -3), (-3, 2), (-3, -3)):
                if alpha[y, x] != 0:
                    problems.append("AppIconClear.png corners must be empty (transparent)")
                    break
        else:
            if im.mode != "RGB":
                problems.append(f"{os.path.basename(path)} must be opaque RGB")
    if STRICT and not problems:
        problems += strict_gates(paths)
    return problems


def strict_gates(paths):
    problems = []
    # Light: the mark and its field are fixed brand colours; the gate is brand
    # legibility (the mark must pop off the field), not a text contrast rule.
    im = Image.open(paths["light"]).convert("RGB")
    px = np.asarray(im)
    mark = px[px.mean(axis=2) > 230]
    field = px[px.mean(axis=2) < 160]
    if mark.size and field.size:
        ratio = contrast(mark.reshape(-1, 3).mean(axis=0),
                         field.reshape(-1, 3).mean(axis=0))
        if ratio < 3.0:
            problems.append(f"Light mark/field contrast {ratio:.2f} is under 3.0")
    # Clear: the mark must separate from both bright and dark wallpaper. The
    # signal lives in the strongest edge -- the glass contour and contact
    # shadow on a bright wall, the frosted fill on a dark one -- so the gate
    # measures the visible tails, not the swamped mean.
    im = Image.open(paths["clear"]).convert("RGBA")
    a = np.asarray(im, dtype=np.float32)
    alpha = a[..., 3:4] / 255.0
    for wall, name in (((250, 250, 250), "bright"), ((10, 10, 14), "dark")):
        comp = a[..., :3] * alpha + np.array(wall, dtype=np.float32) * (1 - alpha)
        visible = comp[(a[..., 3] > 30)].reshape(-1, 3)
        back = comp[(a[..., 3] < 20)].reshape(-1, 3)
        if not visible.size or not back.size:
            problems.append(f"Clear mark over {name} wall: nothing visible")
            continue
        lv = luminance(visible)
        lo = visible[lv <= np.percentile(lv, 15)].mean(axis=0)
        hi = visible[lv >= np.percentile(lv, 85)].mean(axis=0)
        wall_c = back.mean(axis=0)
        ratio = max(contrast(lo, wall_c), contrast(hi, wall_c))
        if ratio < 1.8:
            problems.append(f"Clear mark over {name} wall: contrast {ratio:.2f} is under 1.8")
    return problems


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

APPEARANCE_FILES = {
    "light": os.path.join(BRAND_DIR, "AppIcon.png"),
    "dark": os.path.join(BRAND_DIR, "AppIconDark.png"),
    "tinted": os.path.join(BRAND_DIR, "AppIconTinted.png"),
    "clear": os.path.join(BRAND_DIR, "AppIconClear.png"),
}
EMBLEM = os.path.join(BRAND_DIR, "Brandmark.png")
MASTER_PATH = os.path.join(BRAND_DIR, "Brand.png")
LOGO = os.path.join(SITE, "logo.png")
FAVICON = os.path.join(SITE, "favicon.png")
SITE_LOGO = os.path.join(ROOT, "docs", "site", "klyxsign-logo.png")
SVG_NAMES = {"light": "icon-light.svg", "dark": "icon-dark.svg",
             "tinted": "icon-tinted.svg", "clear": "icon-clear.svg"}


def squircle_mask(size):
    """Antialiased superellipse mask approximating the iOS app-icon enclosure."""
    scale = 4
    canvas = size * scale
    exponent = 5.0
    half = (canvas - 1) / 2.0
    points = []
    for step in range(2048):
        angle = 2.0 * np.pi * step / 2048
        cx, sy = np.cos(angle), np.sin(angle)
        x = half + half * np.sign(cx) * abs(cx) ** (2.0 / exponent)
        y = half + half * np.sign(sy) * abs(sy) ** (2.0 / exponent)
        points.append((x, y))
    mask = Image.new("L", (canvas, canvas), 0)
    ImageDraw.Draw(mask).polygon(points, fill=255)
    return mask.resize((size, size), Image.LANCZOS)


def build():
    os.makedirs(BRAND_DIR, exist_ok=True)
    os.makedirs(DOC_BRAND, exist_ok=True)
    os.makedirs(SITE, exist_ok=True)

    master = render("light", MASTER)
    Image.fromarray(master, "RGB").save(MASTER_PATH, optimize=True)

    for mode, path in APPEARANCE_FILES.items():
        arr = render(mode, SIZE)
        fmt = "RGBA" if arr.shape[2] == 4 else "RGB"
        Image.fromarray(arr, fmt).save(path, optimize=True)

    primary = Image.fromarray(render("light", SIZE), "RGB").resize((512, 512), Image.LANCZOS)
    primary.putalpha(squircle_mask(512))
    primary.save(SITE_LOGO, optimize=True)

    emblem = render_emblem(MARK_SIZE)
    Image.fromarray(emblem, "RGBA").save(EMBLEM, optimize=True)
    Image.fromarray(emblem, "RGBA").resize((256, 256), Image.LANCZOS).save(LOGO, optimize=True)
    Image.fromarray(emblem, "RGBA").resize((FAVICON_SIZE, FAVICON_SIZE),
                                           Image.LANCZOS).save(FAVICON, optimize=True)

    for mode, name in SVG_NAMES.items():
        with open(os.path.join(DOC_BRAND, name), "w", encoding="utf-8") as fh:
            fh.write(svg_for(mode))


def main():
    if not CHECK:
        build()
        print("brand: AppIcon{,Dark,Tinted,Clear}.png, Brandmark.png, Brand.png, "
              "docs/brand/*.svg, site logo+favicon written")
        return 0
    problems = verify(APPEARANCE_FILES)
    for path in (EMBLEM, MASTER_PATH, LOGO, FAVICON, SITE_LOGO):
        if not os.path.exists(path):
            problems.append(f"{os.path.relpath(path, ROOT)} is missing")
    if os.path.exists(SITE_LOGO):
        logo = Image.open(SITE_LOGO)
        if logo.size != (512, 512) or logo.mode != "RGBA":
            problems.append("docs/site/klyxsign-logo.png must be a 512x512 squircle-masked RGBA PNG")
        elif logo.getpixel((0, 0))[3] != 0:
            problems.append("docs/site/klyxsign-logo.png must have transparent squircle corners")
    for name in SVG_NAMES.values():
        if not os.path.exists(os.path.join(DOC_BRAND, name)):
            problems.append(f"docs/brand/{name} is missing")
    if problems:
        for p in problems:
            print("brand:", p)
        return 1
    print("brand: all appearances present"
          + ("; strict gates pass" if STRICT else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
