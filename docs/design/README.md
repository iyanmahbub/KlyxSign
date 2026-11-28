# Brand artwork

The mark is a **geometric K**: a rounded stem with two diagonal legs. Thin stem,
upper arm from the shoulder, lower arm from the foot, arms never crossing the stem.

## Folder structure

Artwork lives in one place — the app's own resource tree. `docs/` holds the
documentation for it and nothing else, so the brand has a single home instead of
being split between the docs and the source.

```
KlyxSign/Resources/Brand/          ← every image the brand owns
├── Brandmaster.png                the master: artist's original, not shipped
├── AppIcon1024.png                generated · 1024 · square, full bleed, opaque
└── Brandmark.png                  generated · 512 · plate baked in

docs/site/assets/                  ← the site's copy
└── favicon.png                    generated · 64 · the brandmark, scaled

docs/design/                       ← documentation only, no images except history
├── README.md                      this file
└── archive/key-artwork.png        retired artwork, kept for provenance
```

The rule: **an image the build or the site serves lives under a `Resources/` or
`assets/` directory; `docs/design/` holds prose and retired files.** The master used
to sit in `docs/design/archive/`, which meant the source of the brand lived in the
documentation tree and the documentation described a file it did not own.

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

## What the master does not satisfy

The master is a *picture* of a mark, not a *mask* of one, and both properties that
make it attractive make it unusable as an app icon:

**1. It cannot be separated from its background.** Its glyph is a dark red solid on a
dark red bloom. Measured, the interior and the background differ by only a few levels
of luminance; what separates them is the rim highlight along each edge. Every
threshold that keeps the silhouette keeps only that rim — the extracted shape comes
out as **outlines**, and an icon cannot be built from outlines.

**2. Its legs are detached.** The stem is split by a gap and the lower arm floats
clear of both halves: **four disconnected pieces**. At 120 px that reads as a broken
letter; at 32 px it reads as noise.

Both are properties of the artwork, and shipping it means shipping them. They are
therefore **measured and reported, not asserted** — `--strict` is what turns them into
build failures, and that is the flag to run before adopting new artwork:

```
python3 Tools/render-icon.py --check           # hard gates only
python3 Tools/render-icon.py --check --strict  # also contrast + connectivity
```

Hard gates (always fail): 1024×1024, colour type 2, full bleed, safe margins, master
present.
Measured (reported every run): worst in-glyph contrast, number of separate pieces.

## What the generator asserts

**Hard** — always fail the build:

- 1024×1024 and PNG colour type 2 — **iOS rejects an app icon with an alpha channel**
- no bright pixel on the canvas border — catches a plate or corner baked in
- safe margins on all four sides — a mark that runs to the edge is a crop error
- the master exists and is a PNG

**Measured** — reported every run, fail only under `--strict`:

- worst in-glyph contrast against the background it sits on
- how many separate pieces the mark has

The split is deliberate. The shipped artwork is the master, which sits on its own
bloom and has detached legs; asserting thresholds it was never built to meet would
train people to ignore the gate. Measuring the shipped file — rather than a reference
drawing — matters too: the previous version reported the old drawing's margins for a
file that was no longer shipped.

Each of those failed for real at some point, which is why they are assertions rather
than a style guide.

## Archive

`archive/key-artwork.png` is the coral key on obsidian, retired because its lower half
fell to 1.69:1 contrast against its own glow and it dissolved at small sizes. It is a
record, not an asset.
