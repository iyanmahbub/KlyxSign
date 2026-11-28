# Brand artwork

The mark is a **geometric K**: a rounded stem with two rounded diagonal legs
meeting at the waist. Thick strokes, uniform round caps, one silhouette — the same
construction Apple uses for the App Store letterform.

## The shipped files are generated

Nothing here is hand-placed. `Tools/render-icon.py` draws the mark and emits every
file the project uses, and it verifies its own output before writing it.

| File | Size | Used by |
|---|---|---|
| `KlyxSign/Resources/Brand/AppIcon1024.png` | 1024 | App icon, release artwork |
| `KlyxSign/Resources/Brand/Brandmark.png` | 512 | README, in-app logo |
| `docs/site/assets/favicon.png` | 64 | Site favicon and header mark |

```
python3 Tools/render-icon.py           # regenerate all three
python3 Tools/render-icon.py --check   # verify without rewriting
```

`Tools/klyx-prepare.sh` runs it on every pass, so the committed files cannot drift
from the geometry. Rendering is deterministic: repeated runs are byte-identical.

## Why the icon and the brandmark differ

These are not stale duplicates, and neither should replace the other.

iOS applies **its own** mask to the app icon. If the artwork also contains a plate
and rounded corners, those corners are masked a second time — a frame inside a
frame. So the icon is square, full bleed and opaque.

Everything else — a Markdown `<img>`, a SwiftUI `Image`, a browser tab — draws the
raw pixels with no mask at all. Handing those the full-bleed square produces a
hard-edged tile. So the brandmark carries the plate in its pixels.

One artwork, two renderings, one source.

## What is checked, and why it is a script

`verify()` asserts, on the generated file:

- 1024×1024 and PNG colour type 2 — **iOS rejects an app icon with an alpha channel**
- no bright pixel on the canvas border — catches a plate or corner baked in by mistake
- the glyph is **one connected piece** — a mark that breaks apart reads as debris at 32 px
- worst in-glyph contrast ≥ 3:1 against the background it actually sits on
- safe margins on all four sides

Each of those failed for real at some point in this mark's development, which is why
they are assertions rather than a style guide.

Image generation was tried and rejected. Three takes produced, in order: a painted
squircle (double-masked), a glyph running off the tile edge, and a "K" that
decomposed into four disconnected pieces. Two of those are invisible until measured.

## Archive

`archive/` holds artwork that was considered and **not** adopted. These are records,
not assets — nothing in the build or the site references them, and none of them is
the current logo. If you are looking for the logo, it is `Brandmark.png` above.

| File | Was | Why it is not the mark |
|---|---|---|
| `key-artwork.png` | The earlier coral key on obsidian | Its lower half fell to 1.69:1 contrast against its own glow, and it dissolved at 32 px |
| `k-letter-draft.png` | The design the current mark came from | Kept as the reference, but not shippable as pixels: the stem was split by a gap and the lower arm floated clear, giving four disconnected pieces |

`k-letter-draft.png` is the **design of record**. Its composition — thin stem, upper
arm from the shoulder, lower arm from the foot, arms never crossing the stem — is
what `Tools/render-icon.py` now draws. What the generator does *not* reproduce is the
broken geometry: it joins the arms to one continuous lower leg, so the mark is a
single connected shape and stays legible at 32 px. The archive file remains the
reference for the look; the generator is the source of the shipped pixels.
