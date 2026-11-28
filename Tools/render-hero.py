#!/usr/bin/env python3
"""
render-hero.py -- build docs/site/assets/hero-demo.gif.

60 frames, 800x420, 15 fps (4 s loop), dark glassmorphism matching docs/site/style.css.

Layout is written in *logical* 800x420 units. Everything is drawn through a small
`Scaled` wrapper that multiplies coordinates by S and creates fonts at
size*S, so the whole frame renders at 2x and is downsampled once at the end.
(Doing it the other way round -- enlarging only the canvas -- leaves the content
stuck in the top-left quarter at quarter size.)

The four stages are the app's real routing states, and each card says only what
the code actually decides:

  1. Container mode   -- no push, no extensions -> runs inside KlyxSign
  2. Free Apple ID    -- 7-day certificate -> renews at the 2-day threshold
  3. Paid .p12        -- what SigningEngineService can verify (checkCert)
  4. Live Activity    -- progress off-app, Lock Screen / Dynamic Island

Palette is parsed from docs/site/style.css so the GIF cannot drift from the portal.

Run: python3 Tools/render-hero.py
"""

from __future__ import annotations

import math
import os
import re
import sys

from PIL import Image, ImageDraw, ImageFilter, ImageFont

LOGICAL = (800, 420)
S = 2                      # supersample factor
FRAMES = 60
FPS = 15
HERE = os.path.dirname(os.path.abspath(__file__))
SITE = os.path.join(HERE, "..", "docs", "site")
OUT = os.path.join(SITE, "assets", "hero-demo.gif")
CSS = os.path.join(SITE, "style.css")

FONT_DIR = "/usr/share/fonts/truetype/dejavu"
SANS = os.path.join(FONT_DIR, "DejaVuSans.ttf")
SANS_B = os.path.join(FONT_DIR, "DejaVuSans-Bold.ttf")
MONO = os.path.join(FONT_DIR, "DejaVuSansMono.ttf")


# --------------------------------------------------------------------------
# palette, straight from the portal stylesheet
# --------------------------------------------------------------------------

def load_palette() -> dict[str, tuple[int, int, int]]:
    css = open(CSS, encoding="utf-8").read()
    dark = css.split("prefers-color-scheme: light")[0]
    found = dict(re.findall(r"--([a-z-]+):\s*#([0-9a-fA-F]{6})", dark))
    wanted = ["bg", "bg-raised", "bg-sunken", "border", "border-strong", "text",
              "text-dim", "text-faint", "rose", "rose-deep", "green", "amber", "blue"]
    return {name: tuple(int(found.get(name, "ff00ff")[i:i + 2], 16) for i in (0, 2, 4))
            for name in wanted}


P = load_palette()


def mix(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


# --------------------------------------------------------------------------
# scaled drawing surface
# --------------------------------------------------------------------------

class Scaled:
    """ImageDraw proxy: coordinates are logical, output is supersampled.

    Every method that takes a coordinate (or a box, or a length) multiplies by S.
    Font objects are built at size*S by `font()` below, so text scales with the
    geometry instead of staying at its logical size.
    """

    def __init__(self, draw: ImageDraw.ImageDraw, scale: int):
        self._d = draw
        self._s = scale

    # -- helpers ----------------------------------------------------------
    def _xy(self, xy):
        s = self._s
        if isinstance(xy[0], (list, tuple)):
            return [tuple(v * s for v in pt) for pt in xy]
        return tuple(v * s for v in xy)

    def _box(self, box):
        return [v * self._s for v in box]

    # -- the drawing calls this script uses -------------------------------
    def text(self, xy, text, *, font, fill, anchor=None):
        self._d.text(self._xy(xy), text, font=font, fill=fill, anchor=anchor)

    def textlength(self, text, *, font):
        return self._d.textlength(text, font=font) / self._s

    def rounded_rectangle(self, box, *, radius, fill=None, outline=None, width=1):
        self._d.rounded_rectangle(self._box(box), radius=radius * self._s, fill=fill,
                                  outline=outline, width=max(1, width * self._s))

    def ellipse(self, box, *, fill=None, outline=None, width=1):
        self._d.ellipse(self._box(box), fill=fill, outline=outline,
                        width=max(1, width * self._s))

    def line(self, xy, *, fill, width=1):
        self._d.line(self._xy(xy), fill=fill, width=max(1, width * self._s))


def font(path: str, size: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(path, size * S)


F_TITLE = font(SANS_B, 25)
F_SUB = font(SANS, 13)
F_CARD = font(SANS_B, 17)
F_BODY = font(SANS, 12)
F_MONO = font(MONO, 11)
F_BADGE = font(SANS_B, 11)
F_TINY = font(SANS, 10)


# --------------------------------------------------------------------------
# painting
# --------------------------------------------------------------------------

def glass_panel(img, box, radius=18, alpha=32, outline_alpha=42):
    """A glass card: translucent white over the dark backdrop plus a soft border."""
    layer = Image.new("RGBA", img.size, (0, 0, 0, 0))
    d = Scaled(ImageDraw.Draw(layer), S)
    d.rounded_rectangle(box, radius=radius, fill=(255, 255, 255, alpha))
    d.rounded_rectangle(box, radius=radius, outline=(255, 255, 255, outline_alpha), width=1)
    img.alpha_composite(layer)


def background(t):
    """Vertical gradient plus two slow-moving rose/blue glows."""
    aw, ah = LOGICAL[0] * S, LOGICAL[1] * S
    img = Image.new("RGBA", (aw, ah), P["bg"] + (255,))
    d = ImageDraw.Draw(img)
    # gradient: cheap and band-free enough at 420 logical rows
    for y in range(ah):
        d.line([(0, y), (aw, y)],
               fill=mix(P["bg-sunken"], P["bg-raised"], y / ah) + (255,))

    glow = Image.new("RGBA", (aw, ah), (0, 0, 0, 0))
    gd = Scaled(ImageDraw.Draw(glow), S)
    phase = math.sin(2 * math.pi * t)          # full cycle over the loop, seams cleanly
    gd.ellipse([-140 + 28 * phase, -180, 330 + 28 * phase, 250], fill=P["rose"] + (46,))
    gd.ellipse([LOGICAL[0] - 300 - 22 * phase, LOGICAL[1] - 190,
                LOGICAL[0] + 120 - 22 * phase, LOGICAL[1] + 170], fill=P["blue"] + (30,))
    img.alpha_composite(glow.filter(ImageFilter.GaussianBlur(70 * S)))
    return img


STAGES = [
    ("Container mode", "no push · no extensions", P["green"],
     "Runs inside KlyxSign", "No install, no profile expiry"),
    ("Free Apple ID", "7-day certificate", P["amber"],
     "Renews before expiry", "Sweeps at 2 days left"),
    ("Paid .p12", "unlockable identity", P["rose"],
     "Signed in place", "Engine unlocks the mirrored .p12"),
    ("Live Activity", "Lock Screen · Island", P["blue"],
     "Progress, off-app", "Download · sign · renewal"),
]


def stage_index(t: float) -> int:
    return min(len(STAGES) - 1, int(t * len(STAGES)))


def draw_header(d: Scaled, idx: int):
    d.text((40, 34), "KlyxSign", font=F_TITLE, fill=P["text"])
    d.text((41, 66), "on-device iOS signer · guest sandbox",
           font=F_SUB, fill=P["text-dim"])

    x = 40
    for i, (name, _, tint, _, _) in enumerate(STAGES):
        w = d.textlength(name, font=F_BADGE) + 26
        active, done = i == idx, i < idx
        fill = (tint + (46,)) if active else ((tint + (22,)) if done else (255, 255, 255, 10))
        border = (tint + (190,)) if active else (P["border"] + (255,))
        d.rounded_rectangle([x, 104, x + w, 130], radius=13, fill=fill, outline=border)
        colour = P["text"] if active else (tint if done else P["text-faint"])
        d.text((x + 13, 109), name, font=F_BADGE, fill=colour)
        x += w + 8

    d.line([(40, 148), (LOGICAL[0] - 40, 148)], fill=P["border"], width=1)


def draw_card(img, d: Scaled, t: float, idx: int):
    name, tag, tint, headline, detail = STAGES[idx]
    box = [40, 172, LOGICAL[0] - 40, 372]
    glass_panel(img, box)

    rounded = lambda b, r, **kw: d.rounded_rectangle(b, radius=r, **kw)

    # left accent bar
    rounded([box[0] + 1, box[1] + 14, box[0] + 5, box[3] - 14], 2, fill=tint + (210,))

    pad = 34
    d.text((box[0] + pad, box[1] + 26), name, font=F_CARD, fill=P["text"])

    tw = d.textlength(tag, font=F_TINY)
    rounded([box[0] + pad, box[1] + 54, box[0] + pad + tw + 20, box[1] + 74], 10,
            fill=tint + (34,), outline=tint + (150,))
    d.text((box[0] + pad + 10, box[1] + 58), tag, font=F_TINY, fill=tint)

    d.text((box[0] + pad, box[1] + 94), headline, font=F_BODY, fill=P["text-dim"])
    d.text((box[0] + pad, box[1] + 114), detail, font=F_TINY, fill=P["text-faint"])

    # right side: a mock device panel that animates within the stage
    dev = [LOGICAL[0] - 40 - 250, box[1] + 20, LOGICAL[0] - 40 - 34, box[3] - 20]
    rounded(dev, 14, fill=P["bg-sunken"] + (255,), outline=P["border"])
    d.text((dev[0] + 14, dev[1] + 12), "Live Activity", font=F_TINY, fill=P["text-faint"])

    local = (t * len(STAGES)) - idx
    eased = 1 - (1 - min(1.0, local * 1.6)) ** 2
    # Cumulative, not per-stage: the bar tracks the whole 4-stage flow, so it holds at
    # 25/50/75% across a boundary instead of snapping back to empty and reading as a
    # stutter. `eased` still adds a little motion inside each stage.
    overall = (idx + eased) / len(STAGES)
    bar = [dev[0] + 14, dev[1] + 44, dev[2] - 14, dev[1] + 52]
    rounded(bar, 4, fill=(255, 255, 255, 18))
    filled = bar[0] + int((bar[2] - bar[0]) * overall)
    if filled > bar[0] + 4:
        rounded([bar[0], bar[1], filled, bar[3]], 4, fill=tint + (235,))

    d.text((dev[0] + 14, dev[1] + 62), f"{int(overall * 100)}%", font=F_MONO,
           fill=P["text-dim"])

    lines = ["routing IPA…", "reading entitlements", "unlocking identity",
             "writing signature", "activity published"]
    for i, line in enumerate(lines[idx:idx + 3]):
        if local * 3 > i:
            d.text((dev[0] + 14, dev[1] + 86 + i * 16), "› " + line,
                   font=F_TINY, fill=P["text-faint"])


def draw_footer(d: Scaled, idx: int):
    dots_y = 392
    total = len(STAGES)
    for i in range(total):
        cx = LOGICAL[0] // 2 - (total * 18) // 2 + i * 18
        active = i == idx
        colour = STAGES[i][2] if active else P["border-strong"]
        r = 4 if active else 3
        d.ellipse([cx - r, dots_y - r, cx + r, dots_y + r], fill=colour + (255,))

    label = "KlyxSign · AGPL-3.0"
    w = d.textlength(label, font=F_TINY)
    d.text((LOGICAL[0] - 40 - w, 386), label, font=F_TINY, fill=P["text-faint"])


def render_frame(i: int) -> Image.Image:
    t = i / FRAMES
    img = background(t)
    layer = Image.new("RGBA", img.size, (0, 0, 0, 0))
    d = Scaled(ImageDraw.Draw(layer), S)
    idx = stage_index(t)
    draw_header(d, idx)
    draw_card(img, d, t, idx)
    draw_footer(d, idx)
    img.alpha_composite(layer)
    return img.convert("RGB").resize(LOGICAL, Image.LANCZOS)


def main() -> int:
    os.makedirs(os.path.dirname(OUT), exist_ok=True)

    frames = [render_frame(i) for i in range(FRAMES)]

    # One shared palette for every frame: keeps the file small and avoids the
    # per-frame dithering shimmer that makes GIFs look noisy.
    base = frames[0].quantize(colors=160, method=Image.MEDIANCUT, dither=Image.NONE)
    quantised = [base] + [f.quantize(palette=base, dither=Image.NONE) for f in frames[1:]]

    quantised[0].save(
        OUT, save_all=True, append_images=quantised[1:],
        duration=int(1000 / FPS), loop=0, optimize=True, disposal=1,
    )

    im = Image.open(OUT)
    size = os.path.getsize(OUT)
    print(f"wrote {os.path.relpath(OUT)}")
    print(f"  frames on disk: {im.n_frames} (rendered {FRAMES})")
    print(f"  {im.size[0]}x{im.size[1]}  {size / 1024:.0f} KB  loop={im.info.get('loop')}  "
          f"{FPS} fps")
    if im.size != LOGICAL:
        print("ERROR: unexpected frame size", file=sys.stderr)
        return 1
    if size > 2_500_000:
        print("ERROR: larger than 2.5 MB; the README would load slowly", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
