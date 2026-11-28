# Brand artwork

The mark is a **geometric K**: a rounded stem with two diagonal legs. Thin stem,
upper arm from the shoulder, lower arm from the foot, arms never crossing the stem.

## Folder structure

Artwork lives in one place — the app's own resource tree. `docs/` holds the
documentation for it and nothing else, so the brand has a single home instead of
being split between the docs and the source.

```
KlyxSign/Resources/Brand/          ← every image the brand owns
├── Brandmaster.png                the master · 2048 · the source of truth
├── AppIcon1024.png                generated · 1024 · Light appearance, opaque RGB
├── AppIcon1024Dark.png            generated · 1024 · Dark appearance, transparent
├── AppIcon1024Tinted.png          generated · 1024 · Tinted appearance, grayscale
├── AppIconDrawn.png               recovered · 1024 · the previous icon, kept
└── Brandmark.png                  generated · 512 · the master, plate baked in

docs/site/assets/                  ← the site's copy (Pages serves this, not Brand/)
├── favicon.png                    generated · 64 · the brandmark, scaled
└── logo.png                       generated · 512 · the brandmark, byte-identical

docs/design/                       ← documentation only, no images except history
├── README.md                      this file
└── archive/key-artwork.png        retired artwork, kept for provenance
```

The rule: **an image the build or the site serves lives under a `Resources/` or
`assets/` directory; `docs/design/` holds prose and retired files.** The master used
to sit in `docs/design/archive/`, which meant the source of the brand lived in the
documentation tree and the documentation described a file it did not own.

## iOS 26/27: three appearances, one artwork

The Home Screen can render an app icon six ways, and the asset catalog expresses
three of them as files: **Light** (the default), **Dark** and **Tinted**. All three
here are derived from `Brandmaster.png`, so the mark cannot drift between them.

| Variant | Encoding | Why it is what it is |
|:--|:--|:--|
| `AppIcon1024.png` | RGB, opaque | An alpha channel is ITMS-90717. Also full bleed — iOS applies its own mask. |
| `AppIcon1024Dark.png` | RGBA, transparent | Apple requires a transparent background so the system draws its own backdrop. Alpha comes from the master's own luminance, so the bloom stays a soft glow instead of flattening to a silhouette. |
| `AppIcon1024Tinted.png` | RGB, R=G=B | The system infuses the user's tint, so the artwork must carry no hue of its own. |

Omitting Dark and Tinted is legal — Xcode synthesises both. But the synthesised Dark
flattens the bloom, which is the one thing this artwork is actually doing, so all
three are supplied explicitly.

Every rule in that table is asserted by `Tools/render-icon.py`, not assumed: a
flattened dark icon and a colourised tinted icon both fail the build, verified by
breaking each one deliberately.

## The previous icon, kept

`AppIconDrawn.png` is the icon the project shipped before the master was adopted: a
single continuous K drawn from geometry. It is not wired into the app and not staged
into any asset catalog — it is kept because the artwork existed and the code that
produced it is what makes the file reproducible.

That code lives in `Tools/brand/render-drawn.py`, recovered from commit `c38d92b`.
Regenerating from it reproduces `AppIconDrawn.png` **pixel for pixel** (verified by
hashing the rendered pixels against the historical blob), so the old icon is not a
frozen binary of unknown provenance. It is also the only artwork in the repository
that passes `--strict`: one connected piece, and contrast well above threshold.

Two icons, one shipped, one archived, both reproducible:

```
python3 Tools/render-icon.py        # all three appearances, from the master
python3 Tools/brand/render-drawn.py # the archived icon, from geometry
```

## The master

`Brandmaster.png` is the artwork. It is the only file here that is not generated, and
it is what ships:

- the app icon is `Brandmaster.png` resampled 2048 → 1024 (exact 2:1, Lanczos)
- the brandmark is the same file at 512 with the plate applied
- the favicon is the brandmark at 64
- the README, the in-app logo and the site header all read one of those

One image, four sizes. Nothing is redrawn.

## The generated files

| File | Size | Used by |
|---|---|---|
| `Brand/AppIcon1024.png` | 1024 | App icon, release artwork |
| `Brand/Brandmark.png` | 512 | README, in-app logo |
| `docs/site/assets/favicon.png` | 64 | Site favicon and header mark |

```
python3 Tools/render-icon.py           # regenerate all three
python3 Tools/render-icon.py --check   # verify without rewriting
```

`Tools/klyx-prepare.sh` runs it on every pass, so the committed files cannot drift.
Rendering is deterministic: repeated runs are byte-identical. `--check` also fails
if `Brandmaster.png` is missing, so the derivatives cannot quietly detach from the
master they claim to come from.

## Why the icon and the brandmark differ

These are not stale duplicates, and neither should replace the other.

iOS applies **its own** mask to the app icon. If the artwork also contains a plate
and rounded corners, those corners are masked a second time — a frame inside a
frame. So the icon is square, full bleed and opaque.

Everything else — a Markdown `<img>`, a SwiftUI `Image`, a browser tab — draws the
raw pixels with no mask at all. Handing those the full-bleed square produces a
hard-edged tile. So the brandmark carries the plate in its pixels.

One artwork, two renderings, one source.

## How the master measures at small sizes

The master ships as the icon, so its numbers are worth knowing — and worth checking
before believing. Measured on `Brandmaster.png` (2048 px) and on the shipped 1024 px
derivative:

| Property | Value | Reading |
|---|---|---|
| Mark vs far-field background | **5.94:1** | comfortably above the 3:1 floor, and above the 4.5:1 body-text level |
| Brightest vs darkest pixel | **19.2:1** | wide dynamic range |
| Substantial pieces | **3** | the three capsules, by design |
| Bright coverage | **~10%** of canvas | small mark, large dark field |
| Lit pixels at 60 px | **345** | still a recognisable K, shown below |

At 60 px and 40 px the three capsules still read as one letter, because the gaps
between them are narrower than their bodies. The earlier claim that it "reads as
noise at 32 px" was not measured — it was assumed from the piece count. The piece
count does not predict legibility; the *size* of each piece does.

Two numbers that used to appear here were artefacts of the measurement, not
properties of the artwork, and are recorded so nobody re-derives them:

- **`1.03:1` contrast.** The metric compared each mark pixel to a 32 px Gaussian blur
  of the whole image. That blur contains the mark's own bloom, so the comparison
  target brightens exactly where the mark is bright and the ratio collapses toward
  1:1. Measured against the background the mark actually sits on, it is **5.94:1**.
- **`17` pieces** (and `114` at full resolution). Raw connected components counts a
  single stray highlight pixel as a piece. Only pieces above 1% of the lit area
  matter, and there are **3**.

The lesson is general: a metric that scores good artwork as failing is a broken
metric, not a finding. Both are now measured correctly, and `--strict` still enforces
them so a genuinely fragmented mark cannot slip through:

```
python3 Tools/render-icon.py --check           # hard gates only
python3 Tools/render-icon.py --check --strict  # also contrast + connectivity
```

Non-destructive improvements, if small-size clarity ever needs tightening — none of
these touch `Brandmaster.png`, which stays the source of truth:

1. **Bake the plate, not the mark** — the brandmark already bakes a plate for
   non-masked surfaces; the icon must not, because iOS masks it again.
2. **Raise the mark's size within the canvas** by ~8% — the current margins are
   symmetric (332/331/290/287 at 1024 px), so there is room, and a larger mark reads
   better at 40-60 px without changing a single colour.
3. **If separation ever becomes a problem**, thicken the bloom-side rim highlight
   rather than deleting the bloom; the bloom is what makes the mark feel lit, and
   the rim is what carries the silhouette.

Any of these can be applied as a post-process to a *copy*; resampling the master
whole, unchanged, is what ships today.

## What the generator asserts

**Hard** — always fail the build:

- 1024×1024 and PNG colour type 2 — **iOS rejects an app icon with an alpha channel**
- no bright pixel on the canvas border — catches a plate or corner baked in
- safe margins on all four sides — a mark that runs to the edge is a crop error
- the master exists and is a PNG

**Measured** — reported every run, fail only under `--strict`:

- contrast of the mark against the far-field background
- how many *substantial* pieces (≥1% of lit area) the mark has

The split is deliberate. The shipped artwork is the master, whose mark is three
capsules rather than one stroke; asserting single-piece connectivity would fail the
build for a design choice rather than a defect. Measuring the shipped file — rather
than a reference drawing — matters too: the previous version reported the old
drawing's margins for a file that was no longer shipped, and its contrast metric
scored the master's own bloom as the background.

Each of those failed for real at some point, which is why they are assertions rather
than a style guide.

## Archive

`archive/key-artwork.png` is the coral key on obsidian, retired because its lower half
fell to 1.69:1 contrast against its own glow and it dissolved at small sizes. It is a
record, not an asset.
