# Design

The KlyxSign icon system, its appearance modes, and the pipeline that keeps
every surface on one mark.

## The mark

The brand is a single letterform: an overlapping rounded-pill **K** built
from three capsules with a deliberate stacking order.

- the **stem** is a vertical pill on the left third;
- the **upper-right diagonal** crosses cleanly *over* the stem;
- the **lower-right leg** tucks *beneath* the diagonal's tail.

Depth comes from two restrained treatments, never plastic gloss: a soft
ambient-occlusion seam where an upper bar crosses a lower one, and a thin
specular rim along the upper-left of every stroke -- the surface a Liquid
Glass specular would catch. The canvas is full bleed with generous optical
margins. No squircle, no corner radius, no frame and no watermark is ever
baked into the art: iOS and Icon Composer apply the system enclosure.

## The appearances

iOS asks an app icon for four appearances. Each one keeps the mark identical
and carries its own field and ink.

| Appearance | Field | Mark | Where it lives |
|---|---|---|---|
| **Light** | sky-to-royal blue `#18B4FF -> #0A66F5` | pure white `#FFFFFF` | `Brand/AppIcon.png` |
| **Dark** | midnight-obsidian `#131722 -> #0A0D14` | electric cyan-to-blue `#4CC9FF -> #1D8CFF` | `Brand/AppIconDark.png` |
| **Tinted** | neutral charcoal `#141416` | silver `#F2F4F8 -> #D4D8E0` | `Brand/AppIconTinted.png` |
| **Clear** | transparent (RGBA) | frosted white, translucent | `Brand/AppIconClear.png` |

- **Dark** is a full-bleed opaque field: the system owns the dock and the
  home-screen backdrop, so the art brings its own midnight surface rather
  than leaving the mark floating on whatever is behind it.
- **Tinted** stays deliberately hue-free -- silver on charcoal -- so the
  system's user tint maps onto the luminance cleanly instead of fighting a
  colour of its own.
- **Clear** is the frosted-glass appearance: the translucent mark carries a
  dark glass contour and a soft contact shadow so it stays legible composited
  over bright *and* dark wallpapers. It is RGBA brand source; the system
  renders its own clear mode from the icon art.

Two transparent assets support everything that is not an app icon:

- `Brand/Brandmark.png` -- the K emblem with no field, Dark ink, for the
  README, the in-app logo and the favicon, wherever art is shown unmasked;
- `Brand/Brand.png` -- the master artwork, the Light appearance at master
  resolution. It is the reference canvas the system derives from.

## The pipeline

```
Tools/render-icon.py     geometry + palette -> every raster and SVG deliverable
Tools/stage-assets.py    Brand/ -> KlyxSign/Resources/Assets.xcassets (build input)
Tools/render-hero.py     App Store screenshots; hero art, not brand
```

Everything in `Brand/` is generated. `Tools/render-icon.py` holds the glyph
geometry (three capsule strokes in a unit square), the appearance palettes
and the layer pipeline (field, occlusion, mark, rim), so the PNGs and the
SVG masters in `docs/brand/` cannot drift from each other:

```bash
python3 Tools/render-icon.py              # regenerate every deliverable
python3 Tools/render-icon.py --check      # verify without rewriting
python3 Tools/render-icon.py --check --strict   # + contrast legibility gates
```

`--strict` gates the two legibility properties the design promises: the
Light mark must pop off its field, and the Clear mark must separate from both
bright and dark wallpaper (measured on the glass edge, where the signal
actually lives). `make verify` runs the `--check` gate.

### Staging

`Tools/stage-assets.py` copies `Brand/` into `KlyxSign/Resources/Assets.xcassets`
and writes the `Contents.json` for the icon set (default, Dark and Tinted
slots) and the logo set. The brand folder is excluded from the app target
(`project.yml`), so the catalog is always a staged copy and the source of
truth stays in `Brand/`. The pipeline copies only what its manifest names and
names only what it copies: a stale catalog cannot survive `stage-assets
--check`, and the consistency tests pin the brand files.

## SVG masters

`docs/brand/` holds the vector master for each appearance -- `icon-light.svg`,
`icon-dark.svg`, `icon-tinted.svg`, `icon-clear.svg`. They share the exact
capsule geometry of the raster pipeline, on a clean unit viewBox, and are the
right source for anything that needs to scale further than a raster ever
should.

## Notes on the system enclosure

- The raster pipeline emits full-bleed squares. iOS applies its own mask;
  nothing here pre-bakes a squircle or corners.
- The default icon is opaque RGB -- an alpha channel there is ITMS-90717.
- The system slices the icon set for in-app needs (the engine's
  `AppIcon60x60@2x` lookup), which is why the marketing art is the one true
  source for every size.
