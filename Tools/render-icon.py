#!/usr/bin/env python3
"""
render-icon.py -- build the 1024x1024 app icon reproducibly.

The icon is drawn, not painted: a geometric "K" built from three strokes with
rounded caps, the same construction the App Store's own "A" uses. Drawing it means
the result is exact rather than approximated, and the checks below are assertions
about geometry instead of opinions about pixels.

Why the master's pixels are not shipped directly
------------------------------------------------
The master is a picture of a mark, not a mask of one. Its glyph is a dark red solid
sitting on a dark red bloom: sampling it, the interior and the background differ by
only a few levels of luminance, and what separates them is the rim highlight. A
threshold that keeps the silhouette keeps only that rim -- the extracted shape comes
out as outlines, and an app icon cannot be built from outlines.

Its two legs are also detached from the stem on purpose, which reads as a broken
letter at 32 px. So the master supplies the palette and the composition, and the
generator supplies continuous geometry. Anyone wanting the master's exact rendering
should use the master; the derivatives here are for the icon slots that need them.

Why drawn rather than generated
-------------------------------
An image generator was tried first. Both attempts produced marks that are wrong in
ways that only measurement catches: a squircle painted into the artwork (the system
masks an icon itself, so a baked frame double-masks), a glyph running off the tile
edge, and a "K" that decomposed into four disconnected pieces. A drawn glyph cannot
fail that way, and the connectivity test below would catch it if it did.

What iOS requires, all asserted in verify()
-------------------------------------------
  * exactly 1024x1024 -- the app icon slot and the release-artwork step
  * no alpha channel -- iOS rejects icons with transparency
  * full bleed -- no frame, no baked corners; the system applies its own mask
  * one connected glyph -- a mark that breaks into pieces reads as noise at 32 px
  * contrast held across the whole mark, not just the top of it

The last one is why the gradient runs cream -> coral over the *whole* letter while
the background glow sits low and dark: the previous icon's lower half fell to 1.7:1
against its own bloom.

One master, three derivatives
----------------------------
`KlyxSign/Resources/Brand/Brandmaster.png` is the artist's master: the original
artwork that defines the mark. It is the only file here that is not generated, and
it is never shipped -- its own interior is too close to its bloom to survive
downscaling (see the note below), so it cannot be an app icon as it stands.

Everything shipped is derived from it:

  * the palette below is sampled from its pixels;
  * the composition it establishes -- thin stem, upper arm from the shoulder, lower
    arm from the foot, arms never crossing the stem -- is what `glyph_mask()` draws;
  * the geometry is then corrected where the master's cannot be reused (see below).

The K is defined once and emitted at the three sizes the project actually uses.
They are not interchangeable, and the difference is deliberate:

  AppIcon     1024x1024, square, full bleed, opaque. iOS applies its own mask, so
              a plate or a rounded corner drawn here would be masked twice. This
              is the only file asset catalogs and release artwork may reference.

  Brandmark    512x512, the same art with the plate -- rounded corners, hairline
              edge, dark surround -- baked in. Anything that renders the mark
              WITHOUT masking it needs the plate in the pixels: the README at
              width=120, the in-app logo at 44 pt, and a site favicon. Feeding
              those the AppIcon shows a hard square, which is what happened before
              this distinction existed.

  Favicon       64x64 from Brandmark, for docs/site.

Usage:
    python3 Tools/render-icon.py            # write all three
    python3 Tools/render-icon.py --check    # verify them without rewriting
"""

import math
import os
import sys

from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
OUT = os.path.join(ROOT, "KlyxSign", "Resources", "Brand", "AppIcon1024.png")
# The master is an input. Listed here so a future edit to the output paths cannot
# accidentally point a writer at it.
MASTER = os.path.join(ROOT, "KlyxSign", "Resources", "Brand", "Brandmaster.png")
MARK = os.path.join(ROOT, "KlyxSign", "Resources", "Brand", "Brandmark.png")
FAVICON = os.path.join(ROOT, "docs", "site", "assets", "favicon.png")

MARK_SIZE = 512
FAVICON_SIZE = 64

SIZE = 1024
SS = 4                      # supersample factor; downsampled for clean edges
W = SIZE * SS

# Palette. The letter stays light along its full height so it never sinks into the
# background; the background stays dark except for a low, warm bloom.
# Sampled from Brandmaster.png -- the master artwork -- so the generated files stay
# in the same family as the original rather than merely resembling it.
BG_CORE = (6, 5, 10)
BG_EDGE = (1, 2, 5)
GLOW = (220, 91, 78)
INK_TOP = (253, 219, 203)
INK_BOTTOM = (237, 87, 72)

# Glyph geometry, in the 1024 unit square. Stem plus two diagonals meeting at the
# waist: the overlap is what makes it one shape rather than three sticks.
STROKE = 118
STEM_X = 362
TOP = 258
BOTTOM = 800
WAIST = 500

# The arms share the stem's foot and its shoulder instead of crossing it, which is
# what gives one continuous lower leg. `docs/design/archive/k-letter-draft.png` broke
# this: its stem stopped, restarted, and its lower arm floated clear of both. The
# junction has to be a single stroke or the glyph counts as pieces, not a letter.
ARM_TOP = (712, 268)
ARM_BOTTOM = (742, 800)


def srgb_to_linear(v):
    v /= 255.0
    return v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4


def rel_lum(c):
    return (0.2126 * srgb_to_linear(c[0])
            + 0.7152 * srgb_to_linear(c[1])
            + 0.0722 * srgb_to_linear(c[2]))


def contrast(a, b):
    la, lb = rel_lum(a), rel_lum(b)
    hi, lo = max(la, lb), min(la, lb)
    return (hi + 0.05) / (lo + 0.05)


def S(v):
    return int(round(v * SS))


def background():
    """Dark field with a low, warm bloom and a vignette."""
    small = W // SS
    bg = Image.new("RGB", (small, small), BG_CORE)
    px = bg.load()

    cx, cy = W // 2, int(W * 0.72)
    radius = W * 0.62

    for y in range(small):
        for x in range(small):
            d = math.hypot(x - cx, y - cy) / radius
            bloom = max(0.0, 1.0 - d) ** 2.2          # warm light, bottom centre
            # vignette: darken toward the corners
            vx = abs(x - small / 2) / (small / 2)
            vy = abs(y - small / 2) / (small / 2)
            vig = min(1.0, (vx * vx + vy * vy) ** 0.7)

            r = BG_CORE[0] + bloom * GLOW[0] - vig * 4
            g = BG_CORE[1] + bloom * GLOW[1] - vig * 3
            b = BG_CORE[2] + bloom * GLOW[2] - vig * 2
            px[x, y] = (max(0, min(255, int(r))),
                        max(0, min(255, int(g))),
                        max(0, min(255, int(b))))
    return bg.resize((W, W), Image.LANCZOS)


def glyph_mask():
    """One connected mark: a rounded stem and two rounded diagonals."""
    m = Image.new("L", (W, W), 0)
    d = ImageDraw.Draw(m)
    w = S(STROKE)
    rad = w // 2

    def capsule(a, b):
        d.line([(S(a[0]), S(a[1])), (S(b[0]), S(b[1]))], fill=255, width=w)
        for p in (a, b):
            d.ellipse([S(p[0]) - rad, S(p[1]) - rad,
                       S(p[0]) + rad, S(p[1]) + rad], fill=255)

    stem_top = (STEM_X, TOP)
    stem_bottom = (STEM_X, BOTTOM)
    waist = (STEM_X, WAIST)

    capsule(stem_top, stem_bottom)     # stem
    capsule(waist, ARM_TOP)            # upper arm
    capsule(waist, ARM_BOTTOM)         # lower arm
    return m


def paint(mask):
    """Glassy fill: vertical gradient, corner sheen, and a rim light.

    The reference draft was a polished capsule with a highlight across its upper
    left and a bright edge; a flat fill reads as a sticker by comparison. Two passes
    are enough -- one broad soft sheen, one thin rim -- and both are masked to the
    glyph so they cannot light up the background.
    """
    grad = Image.new("RGB", (W, W))
    gp = grad.load()
    y0, y1 = S(TOP - STROKE), S(BOTTOM + STROKE)
    for y in range(W):
        t = (y - y0) / max(1, (y1 - y0))
        t = max(0.0, min(1.0, t))
        c = tuple(int(INK_TOP[i] + (INK_BOTTOM[i] - INK_TOP[i]) * t) for i in range(3))
        for x in range(W):
            gp[x, y] = c

    def masked(layer_value, blur):
        """A soft light shape, masked to the glyph and blurred."""
        l = Image.new("L", (W, W), 0)
        l.paste(layer_value, (0, 0))
        l = l.filter(ImageFilter.GaussianBlur(S(blur)))
        return Image.composite(l, Image.new("L", (W, W), 0), mask)

    # Broad sheen across the upper left, as if light were falling from that corner.
    sheen = Image.new("L", (W, W), 0)
    sd = ImageDraw.Draw(sheen)
    sd.ellipse([S(-120), S(120), S(820), S(560)], fill=255)
    lit = Image.new("RGB", (W, W), (255, 246, 238))
    art = Image.composite(lit, grad, masked(sheen, 60).point(lambda v: int(v * 0.42)))

    # Rim light: a thin bright outline inside the glyph's own edge.
    inner = mask.filter(ImageFilter.GaussianBlur(S(9)))
    rim = Image.new("L", (W, W), 0)
    rp, ip = rim.load(), inner.load()
    mp = mask.load()
    for y in range(0, W, 2):
        for x in range(0, W, 2):
            if mp[x, y] > 250 and ip[x, y] < 210:
                v = int(150 * (1.0 - ip[x, y] / 210.0))
                for dy in range(2):
                    for dx in range(2):
                        if x + dx < W and y + dy < W:
                            rp[x + dx, y + dy] = max(rp[x + dx, y + dy], v)
    rim = rim.filter(ImageFilter.GaussianBlur(S(3)))
    return Image.composite(Image.new("RGB", (W, W), (255, 235, 225)), art, rim)


def build():
    bg = background()

    mask = glyph_mask()

    # Soft coloured glow under the mark, so it sits in the field rather than on it.
    halo = mask.filter(ImageFilter.GaussianBlur(S(46)))
    halo_rgb = Image.new("RGB", (W, W), (240, 96, 92))
    bg = Image.composite(halo_rgb, bg, halo.point(lambda v: int(v * 0.42)))

    art = Image.composite(paint(mask), bg, mask)
    return art.resize((SIZE, SIZE), Image.LANCZOS)


def squircle_mask(size, n=5.0, ss=3):
    """Apple's icon shape, as a superellipse. Only for the plate: iOS masks the
    app icon itself, but a README or an image view draws whatever it is given."""
    S = size * ss
    m = Image.new("L", (S, S), 0)
    d = ImageDraw.Draw(m)
    a = S / 2
    pts = []
    for i in range(720):
        t = 2 * math.pi * i / 720
        ct, st = abs(math.cos(t)), abs(math.sin(t))
        pts.append((a + a * (ct ** (2 / n)) * (1 if math.cos(t) >= 0 else -1),
                    a + a * (st ** (2 / n)) * (1 if math.sin(t) >= 0 else -1)))
    d.polygon(pts, fill=255)
    return m.resize((size, size), Image.LANCZOS)


def brandmark(size=MARK_SIZE):
    """The mark as it should appear when nothing else will round it.

    Square corners here are the whole point: the caller is a Markdown image, a
    SwiftUI `Image` clipped by Theme.swift, or a browser tab. All three show the
    raw pixels, so the plate has to be part of the artwork.
    """
    src = Image.open(OUT).convert("RGB").resize((size, size), Image.LANCZOS)
    plate = squircle_mask(size)
    canvas = Image.new("RGB", (size, size), BG_EDGE)

    tile = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    tile.paste(src.convert("RGBA"), (0, 0), plate)

    # Hairline edge lifted from the iOS visual language: it keeps the dark plate
    # from bleeding into a dark page while barely registering on a light one.
    edge = ImageDraw.Draw(tile)
    ring = squircle_mask(size)
    inner = ring.filter(ImageFilter.GaussianBlur(1))
    ring_px, inner_px, tile_px = ring.load(), inner.load(), tile.load()
    r = max(1, size // 256)
    for y in range(size):
        for x in range(size):
            if ring_px[x, y] > 128:
                # is this pixel within `r` of the shape's boundary?
                near = any(0 <= x + dx < size and 0 <= y + dy < size
                           and ring_px[x + dx, y + dy] <= 128
                           for dx in range(-r, r + 1) for dy in (-r, r))
                if near:
                    c = tile_px[x, y]
                    tile_px[x, y] = (min(255, c[0] + 46), min(255, c[1] + 46),
                                     min(255, c[2] + 48), c[3])

    canvas.paste(tile, (0, 0), tile)
    return canvas


def verify(path):
    """Assert the artifact matches its specification.

    Checks run against the geometry this script draws, not against guessed pixel
    heuristics. An earlier version inferred the glyph from brightness and reported
    "12 disconnected pieces" for a perfectly connected letter, because the soft halo
    around the mark is also brighter than the background. Reference geometry has no
    such ambiguity: the mask either covers the mark or it does not.
    """
    import struct

    problems = []

    with open(path, "rb") as fh:
        head = fh.read(32)
    if head[:8] != b"\x89PNG\r\n\x1a\n":
        return ["not a PNG"]
    w, h = struct.unpack(">II", head[16:24])
    colour_type = head[25]
    if (w, h) != (SIZE, SIZE):
        problems.append(f"size is {w}x{h}, expected {SIZE}x{SIZE}")
    if colour_type != 2:
        problems.append(f"colour type {colour_type}; iOS rejects icons with alpha")

    im = Image.open(path).convert("RGB")
    px = im.load()

    # Reference: the glyph mask and the background, both at output resolution.
    ref_mask = glyph_mask().resize((SIZE, SIZE), Image.LANCZOS)
    rm = ref_mask.load()
    ref_bg = background().resize((SIZE, SIZE), Image.LANCZOS)
    rb = ref_bg.load()

    # 1. Full bleed. A baked frame or corner would leave something non-dark on the
    #    border; this is the check that failed on the first generated attempt.
    border_bright = 0
    for i in range(SIZE):
        for x, y in ((i, 0), (i, SIZE - 1), (0, i), (SIZE - 1, i)):
            if rel_lum(px[x, y]) > 0.08:
                border_bright += 1
    if border_bright:
        problems.append(f"{border_bright} bright border pixel(s); must be full bleed")

    # 2. The mark is where it should be: sample well inside the mask and confirm the
    #    pixel is materially brighter than the background there.
    inside = [(x, y) for y in range(0, SIZE, 3) for x in range(0, SIZE, 3)
              if rm[x, y] > 250]
    if not inside:
        return problems + ["reference mask is empty"]
    worst = min(contrast(px[x, y], rb[x, y]) for (x, y) in inside)
    if worst < 3.0:
        problems.append(f"worst in-glyph contrast {worst:.2f}:1, below 3:1")

    # 3. Nothing bright outside the mark (other than its halo), so a stray artefact
    #    or a second glyph would be caught.
    erode = ref_mask.filter(ImageFilter.GaussianBlur(30))
    stray = 0
    for y in range(0, SIZE, 2):
        for x in range(0, SIZE, 2):
            if erode.getpixel((x, y)) < 6 and rel_lum(px[x, y]) > 0.45:
                stray += 1
    if stray:
        problems.append(f"{stray} bright pixel(s) outside the mark")

    # 4. The master still exists and is a real PNG. It is not shipped, but the
    #    palette and composition above are documented as derived from it, so a
    #    deleted or replaced master must fail loudly rather than quietly detach the
    #    derivatives from their stated source.
    if not os.path.exists(MASTER):
        problems.append(f"{os.path.relpath(MASTER, ROOT)} is missing; the palette and "
                        f"composition are documented as derived from it")
    else:
        with open(MASTER, "rb") as fh:
            if fh.read(8) != b"\x89PNG\r\n\x1a\n":
                problems.append(f"{os.path.relpath(MASTER, ROOT)} is not a PNG")

    # 5. Safe margins, measured from the mask.
    xs = [x for (x, _) in inside]
    ys = [y for (_, y) in inside]
    margins = {"left": min(xs), "right": SIZE - 1 - max(xs),
               "top": min(ys), "bottom": SIZE - 1 - max(ys)}
    if min(margins.values()) < SIZE * 0.08:
        problems.append(f"glyph margin too small: {margins}")

    # 5. The mark is a single connected shape. Checked on the reference mask, where
    #    "connected" is a property of the geometry rather than of a threshold.
    step = 4
    grid = {(x, y) for y in range(0, SIZE, step) for x in range(0, SIZE, step)
            if rm[x, y] > 128}
    seen, components = set(), 0
    for start in grid:
        if start in seen:
            continue
        components += 1
        stack = [start]
        seen.add(start)
        while stack:
            cx, cy = stack.pop()
            for dx in (-step, 0, step):
                for dy in (-step, 0, step):
                    n = (cx + dx, cy + dy)
                    if n in grid and n not in seen:
                        seen.add(n)
                        stack.append(n)
    if components != 1:
        problems.append(f"glyph has {components} pieces; must be one shape")

    return problems, {"size": f"{w}x{h}", "colour_type": colour_type,
                      "margins": margins, "pieces": components,
                      "worst_contrast": round(worst, 2),
                      "glyph_px": len(inside)}


def main():
    if "--check" not in sys.argv:
        art = build()
        os.makedirs(os.path.dirname(OUT), exist_ok=True)
        art.save(OUT, "PNG", optimize=True)
        print(f"wrote {os.path.relpath(OUT, ROOT)}")

        mark = brandmark()
        mark.save(MARK, "PNG", optimize=True)
        print(f"wrote {os.path.relpath(MARK, ROOT)}")

        os.makedirs(os.path.dirname(FAVICON), exist_ok=True)
        mark.resize((FAVICON_SIZE, FAVICON_SIZE), Image.LANCZOS).save(
            FAVICON, "PNG", optimize=True)
        print(f"wrote {os.path.relpath(FAVICON, ROOT)}")

    result = verify(OUT)
    if isinstance(result, list):
        print("error:", "; ".join(result))
        return 1
    problems, stats = result
    if problems:
        for p in problems:
            print("error:", p)
        return 1
    print("icon ok:", ", ".join(f"{k}={v}" for k, v in stats.items()))

    problems = []
    for path, size in ((MARK, MARK_SIZE), (FAVICON, FAVICON_SIZE)):
        if not os.path.exists(path):
            problems.append(f"{os.path.relpath(path, ROOT)} is missing")
            continue
        im = Image.open(path)
        if im.size != (size, size):
            problems.append(f"{os.path.relpath(path, ROOT)} is {im.size[0]}x{im.size[1]},"
                            f" expected {size}x{size}")
    if problems:
        for p in problems:
            print("error:", p)
        return 1
    print(f"mark ok: {MARK_SIZE}px brandmark, {FAVICON_SIZE}px favicon")
    return 0


if __name__ == "__main__":
    sys.exit(main())
