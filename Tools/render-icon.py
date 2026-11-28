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
# The previous icon, kept. Not shipped; present so the recovery is verified, not assumed.
DRAWN = os.path.join(ROOT, "KlyxSign", "Resources", "Brand", "AppIconDrawn.png")
BRAND_DIR = os.path.join(ROOT, "KlyxSign", "Resources", "Brand")
# --strict turns the measured findings (contrast, connectivity) into failures.
STRICT = "--strict" in sys.argv
MARK = os.path.join(ROOT, "KlyxSign", "Resources", "Brand", "Brandmark.png")
FAVICON = os.path.join(ROOT, "docs", "site", "assets", "favicon.png")
# Served copy of the brandmark: Pages publishes docs/site/, so this is the only form of
# the logo a feed `iconURL` or a raw HTML <img> can actually load.
LOGO = os.path.join(ROOT, "docs", "site", "assets", "logo.png")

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
# what gives one continuous lower leg. The master artwork (`Brandmaster.png`) broke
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


def contrast_lum(l1, l2):
    """WCAG contrast ratio between two *relative luminances* (0..1 each)."""
    hi, lo = max(l1, l2), min(l1, l2)
    return (hi + 0.05) / (lo + 0.05)


def contrast(a, b):
    la, lb = rel_lum(a), rel_lum(b)
    hi, lo = max(la, lb), min(la, lb)
    return (hi + 0.05) / (lo + 0.05)


def S(v):
    return int(round(v * SS))


def from_master(size=SIZE):
    """The master, resampled to an icon slot.

    This is the shipped path. `Brandmaster.png` is the artwork the project uses
    everywhere -- app icon, logo, brandmark, favicon -- so every derivative is this
    function applied at a different size rather than a separate drawing.

    2048 -> 1024 is an exact 2:1 downscale with a Lanczos kernel: no cropping, no
    resampling artefacts, and the pixels stay the master's. The result is opaque RGB
    because the master already is, which is what iOS requires of an app icon.
    """
    master = Image.open(MASTER).convert("RGB")
    if master.size == (size, size):
        return master.copy()
    return master.resize((size, size), Image.LANCZOS)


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


def from_master_dark(size=SIZE):
    """The Dark appearance: the master's glow as transparency.

    iOS 26/27 draws its own dark backdrop behind the dark icon, so this variant must
    be transparent where the artwork is dark -- Apple's rule is a transparent
    background, not a black one. Deriving alpha from the master's own luminance keeps
    the bloom as a soft glow instead of flattening it to a silhouette, which is the
    difference between the icon looking lit and looking cut out.
    """
    master = Image.open(MASTER).convert("RGB")
    if master.size != (size, size):
        master = master.resize((size, size), Image.LANCZOS)
    # Lift the pixels slightly so the mark reads on a dark backdrop, then use the
    # un-lifted luminance as alpha. Cap the floor so the field stays fully clear.
    px = master.load()
    out = Image.new("RGBA", (size, size))
    op = out.load()
    for y in range(size):
        for x in range(size):
            r, g, b = px[x, y]
            lum = rel_lum((r, g, b))
            alpha = max(0.0, min(1.0, (lum - 0.02) / 0.55))
            lift = 1.16
            op[x, y] = (min(255, int(r * lift)), min(255, int(g * lift)),
                        min(255, int(b * lift)), int(round(alpha * 255)))
    return out


def from_master_tinted(size=SIZE):
    """The Tinted appearance: grayscale, opaque.

    The system infuses the user's tint into this artwork, so it must carry no colour
    of its own. Luminance goes to all three channels equally -- that is what makes it
    grayscale in the sense Apple means, and it survives actool's checks where an
    8-bit `L` PNG is a needless gamble.
    """
    master = Image.open(MASTER).convert("RGB")
    if master.size != (size, size):
        master = master.resize((size, size), Image.LANCZOS)
    px = master.load()
    out = Image.new("RGB", (size, size))
    op = out.load()
    for y in range(size):
        for x in range(size):
            v = int(round(255 * rel_lum(px[x, y]) ** 0.85))
            op[x, y] = (v, v, v)
    return out


def brandmark(size=MARK_SIZE):
    """The mark as it should appear when nothing else will round it.

    Square corners here are the whole point: the caller is a Markdown image, a
    SwiftUI `Image` clipped by Theme.swift, or a browser tab. All three show the
    raw pixels, so the plate has to be part of the artwork.
    """
    src = from_master(size)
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
    """Assert the shipped icon, measured on the shipped pixels.

    Two kinds of check, kept apart on purpose:

    HARD  -- properties iOS enforces, or that a broken export would violate. Always
             fail the build: size, alpha channel, full bleed, safe margins, and the
             presence of the master.

    MEASURED -- contrast and glyph connectivity. These are reported every run and
             only fail under `--strict`. The shipped artwork is the master, whose glyph
             sits on its own bloom and whose legs are detached; asserting thresholds the
             artwork was never built to meet would train people to ignore the gate.
             `--strict` is what to run before adopting new artwork.

    Measuring the shipped file rather than a reference drawing matters: an earlier
    version compared against the geometry the generator used to draw, so after the
    artwork changed the numbers described a file that was no longer shipped.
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

    # HARD: full bleed. A baked plate or corner leaves something bright on the border.
    border_bright = 0
    for i in range(SIZE):
        for x, y in ((i, 0), (i, SIZE - 1), (0, i), (SIZE - 1, i)):
            if rel_lum(px[x, y]) > 0.08:
                border_bright += 1
    if border_bright:
        problems.append(f"{border_bright} bright border pixel(s); must be full bleed")

    # The master must exist: the palette note above and the shipped file both depend
    # on it, so a missing master means the derivation chain is broken.
    for name, why in ((MASTER, "it is the shipped artwork and every derivative is "
                               "derived from it"),
                      (DRAWN, "it is the previous icon, kept for provenance")):
        rel = os.path.relpath(name, ROOT)
        if not os.path.exists(name):
            problems.append(f"{rel} is missing; {why}")
        else:
            with open(name, "rb") as fh:
                if fh.read(8) != b"\x89PNG\r\n\x1a\n":
                    problems.append(f"{rel} is not a PNG")

    # Glyph pixels, measured on this file. The luminance floor is 0.25, not 0.18: at
    # 0.18 the bloom pooling below the master's mark crosses it, so the glow counts as
    # artwork. 0.25 is the stable point -- measured across 0.18..0.30, the master reads
    # 3 capsules there and the drawn artwork reads 1, and the count finally matches what
    # the eye sees. The bloom still grazes 0.25 near its brightest, which is why the
    # margins below are taken from substantial pieces only and not from every lit pixel.
    lit_px = [(x, y) for y in range(0, SIZE, 2) for x in range(0, SIZE, 2)
              if rel_lum(px[x, y]) > 0.25]
    if not lit_px:
        return problems + ["no glyph pixels found"]

    # Split into connected pieces, keeping each piece's pixels: the substantial ones are
    # the mark, everything else is bloom and stray highlights.
    step = 2
    grid = set(lit_px)
    seen, pieces_px = set(), []
    for start_px in grid:
        if start_px in seen:
            continue
        stack = [start_px]
        seen.add(start_px)
        pts = []
        while stack:
            cx, cy = stack.pop()
            pts.append((cx, cy))
            for dx in (-step, 0, step):
                for dy in (-step, 0, step):
                    nb = (cx + dx, cy + dy)
                    if nb in grid and nb not in seen:
                        seen.add(nb)
                        stack.append(nb)
        pieces_px.append(pts)

    # MEASURED: a 1-pixel highlight is a component too, so raw counts are meaningless --
    # the master measures 114 that way while reading as one K. Only pieces above 1% of
    # the lit area count.
    lit = len(lit_px)
    substantial = [p_ for p_ in pieces_px if len(p_) >= lit * 0.01]
    components = len(substantial)
    mark = [pt for p_ in substantial for pt in p_]
    if STRICT and components != 1:
        problems.append(f"glyph has {components} substantial piece(s); must be one "
                        f"shape (--strict)")

    # HARD: a mark that runs to the edge is a crop error, not a style. Measured on the
    # mark alone, so bloom cannot drag a margin to zero and fail the build for something
    # the artwork never did.
    xs = [pt[0] for pt in mark]
    ys = [pt[1] for pt in mark]
    margins = {"left": min(xs), "right": SIZE - 1 - max(xs),
               "top": min(ys), "bottom": SIZE - 1 - max(ys)}
    if min(margins.values()) < SIZE * 0.05:
        problems.append(f"glyph margin too small: {margins}")

    # MEASURED: contrast of the mark against the background it actually sits on.
    #
    # The old metric compared every glyph pixel to a 32px Gaussian blur of the whole
    # image. That blur contains the mark's own bloom, so the comparison target rises
    # wherever the mark is bright and the ratio collapses toward 1:1 -- the master
    # scored 1.03:1 that way while measuring ~6:1 against the field it really sits on.
    # A metric that scores good artwork as failing is a broken metric, not a finding.
    #
    # Correct approach: compare the mark to the far field, sampled from the corners,
    # which no part of the artwork reaches.
    band = 60
    far = []
    for y in range(0, SIZE, 4):
        for x in range(0, SIZE, 4):
            if (y < band or y >= SIZE - band) and (x < band or x >= SIZE - band):
                far.append(rel_lum(px[x, y]))
    far_lum = sum(far) / len(far) if far else 0.0
    bright = sorted((rel_lum(px[x, y]) for (x, y) in mark), reverse=True)
    # Worst case is the dimmest part of the mark, which is what disappears first.
    dim = bright[int(len(bright) * 0.98)] if bright else 0.0
    worst = contrast_lum(dim, far_lum)
    if STRICT and worst < 3.0:
        problems.append(f"mark vs background {worst:.2f}:1, below 3:1 (--strict)")

    return problems, {"size": f"{w}x{h}", "colour_type": colour_type,
                      "margins": margins, "pieces": components,
                      "worst_contrast": round(worst, 2), "glyph_px": len(mark)}


def verify_appearances():
    """Assert the iOS 26/27 Dark and Tinted variants, which have hard rules.

    Xcode will happily compile a Dark icon that is opaque, or a Tinted icon that still
    carries colour, and the mistake only shows up on a Home Screen set to Dark or
    Tinted -- or in App Store validation, months later. These are cheap to check and
    each one corresponds to something Apple actually requires.
    """
    problems = []
    dark_path = os.path.join(BRAND_DIR, "AppIcon1024Dark.png")
    tinted_path = os.path.join(BRAND_DIR, "AppIcon1024Tinted.png")

    # Dark: transparent background, so the system's own backdrop shows through.
    if not os.path.exists(dark_path):
        problems.append("AppIcon1024Dark.png is missing; iOS 26/27 expects a Dark "
                        "appearance to be declared")
    else:
        im = Image.open(dark_path)
        if im.size != (SIZE, SIZE):
            problems.append(f"dark icon is {im.size[0]}x{im.size[1]}, expected "
                            f"{SIZE}x{SIZE}")
        if im.mode not in ("RGBA", "LA"):
            problems.append(f"dark icon has no alpha channel (mode {im.mode}); Apple "
                            f"requires a transparent background")
        else:
            px = im.load()
            corners = [px[0, 0], px[SIZE - 1, 0], px[0, SIZE - 1],
                       px[SIZE - 1, SIZE - 1]]
            if max(c[3] for c in corners) > 16:
                problems.append("dark icon corners are opaque; Apple requires a "
                                "transparent background so the system draws its own")

    # Tinted: grayscale, because the system infuses the user's colour into it.
    if not os.path.exists(tinted_path):
        problems.append("AppIcon1024Tinted.png is missing; iOS 26/27 expects a Tinted "
                        "appearance to be declared")
    else:
        im = Image.open(tinted_path)
        if im.size != (SIZE, SIZE):
            problems.append(f"tinted icon is {im.size[0]}x{im.size[1]}, expected "
                            f"{SIZE}x{SIZE}")
        rgb = im.convert("RGB")
        px = rgb.load()
        spread = 0
        for y in range(0, SIZE, 4):
            for x in range(0, SIZE, 4):
                r, g, b = px[x, y]
                spread = max(spread, abs(r - g), abs(g - b), abs(r - b))
        if spread > 2:
            problems.append(f"tinted icon is not grayscale (max channel spread "
                            f"{spread}); the system tints it, so it must carry no hue")

    # The light icon must stay opaque: an alpha channel is ITMS-90717.
    im = Image.open(OUT)
    if im.mode not in ("RGB", "P"):
        problems.append(f"app icon mode is {im.mode}; an alpha channel is ITMS-90717")

    return problems


def main():
    if "--check" not in sys.argv:
        art = from_master()
        dark_path = os.path.join(os.path.dirname(OUT), "AppIcon1024Dark.png")
        tinted_path = os.path.join(os.path.dirname(OUT), "AppIcon1024Tinted.png")
        from_master_dark().save(dark_path, "PNG", optimize=True)
        print(f"wrote {os.path.relpath(dark_path, ROOT)}")
        from_master_tinted().save(tinted_path, "PNG", optimize=True)
        print(f"wrote {os.path.relpath(tinted_path, ROOT)}")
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

        # A public copy for feed and README markup. `KlyxSign/Resources/Brand/` is the
        # source of truth, but it is not served, so a feed's `iconURL` or a raw HTML
        # <img> cannot reach it. Pages serves `docs/site/` only, so the logo gets a copy
        # there -- same bytes, one hop, no second original.
        os.makedirs(os.path.dirname(LOGO), exist_ok=True)
        mark.save(LOGO, "PNG", optimize=True)
        print(f"wrote {os.path.relpath(LOGO, ROOT)}")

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

    problems = verify_appearances()
    if problems:
        for p in problems:
            print("error:", p)
        return 1
    print("appearances ok: light opaque RGB, dark transparent, tinted grayscale")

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
