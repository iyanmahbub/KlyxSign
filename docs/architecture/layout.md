# Repository layout

Where everything lives, and why. If a path looks wrong, read the first section
before moving anything.

## Read this first: `main` carries the tree

At one point `main` contained only `README.md` and the sources lived solely on a
development branch, so a comparison against `main` reported every directory as
"missing". That merge has since happened: `main` now carries the full tree, and a
branch cut from it compares clean. `Tools/check-paths.py` still guards the
property that matters here — the checkout must be consistent with its own `HEAD`,
paths present and in exact case.

## The tree

```
.
├── KlyxSign/                 the app target
│   ├── App/                  composition: container, screens, deep links, safe mode
│   ├── Features/             SwiftUI views — imports Foundation, SwiftUI, KlyxShared, KlyxDesignSystem only
│   ├── Services/             adapters & isolated actors — the only layer touching engines, network, and disk
│   │   └── DeviceTransport/  first-party pairing tunnel: lockdown framing, TLS pinning, pairing, AFC install, and the sayo_idev_* C ABI
│   ├── Storage/
│   ├── Shared/               KlyxSign-Bridging-Header.h
│   ├── System/
│   └── Resources/
│       └── Brand/            every image the brand owns
│           ├── Brand.png            master artwork — the Light appearance at master size
│           ├── AppIcon.png          generated · Light · full-bleed opaque
│           ├── AppIconDark.png      generated · Dark · full-bleed opaque
│           ├── AppIconTinted.png    generated · Tinted · silver on charcoal
│           ├── AppIconClear.png     generated · Clear · RGBA frosted glass
│           └── Brandmark.png        generated · transparent K emblem
│
├── Packages/                 local Swift packages enforcing physical module boundaries
│   ├── KlyxShared/           Foundation-only ports, DTOs, errors, and environment constants
│   └── KlyxDesignSystem/     SwiftUI + KlyxShared design tokens, cards, pills, and ScreenFactoryPort
│
├── Platform/                 the Live Activity extension target's root
│   ├── KlyxSignLiveActivity.swift   WidgetKit extension
│   ├── KlyxJobAttributes.swift      shared contract (compiled into both targets)
│   ├── Info.plist · KlyxSignLiveActivity.entitlements
│   └── README.md
│
├── Engines/                  vendored upstream, verbatim — do not reorganise
│   ├── KlyxSandbox/          guest sandbox (LiveContainer)
│   ├── KlyxSignerUI/         signing UI and engine glue
│   ├── KlyxCoreC/
│   └── KlyxHook/
│
├── KlyxSignTests/            unit tests
├── Config/                   Info.plist · KlyxSign.entitlements
├── Tools/                    build, verification and generation scripts
│   ├── klyx-prepare.sh       the one entry point; idempotent
│   ├── check-paths.py        structure gate (see below)
│   ├── klyx-arch-check.py    hexagonal boundaries, plists, ATS
│   └── ci/                   vendored CI scripts that must never look runnable
│
├── docs/                     documentation
│   ├── getting-started.md · usage.md · signing-limits.md
│   ├── design/               brand documentation and retired artwork
│   └── site/                 the published portal (GitHub Pages)
│
├── .github/workflows/        ci.yml · pages.yml · release.yml — the only live ones
├── project.yml               XcodeGen spec — the source of truth for the build
└── README.md · CHANGELOG.md · CONTRIBUTING.md · LICENSE · NOTICE
```

## The rules this layout follows

**Artwork lives with the app, not with the docs.** An image the build or the site
serves is under a `Resources/` or `assets/` directory. `docs/design/` holds prose and
retired files only. The master used to sit under `docs/design/archive/`, which meant
the source of the brand lived in the documentation tree.

**Generated files are never committed when they can be derived.** `Assets.xcassets`
is staged by `Tools/stage-assets.py` and gitignored; the three brand images are
rendered by `Tools/render-icon.py`. `Tools/klyx-prepare.sh` rebuilds all of them, and
running it twice changes nothing.

**Only the root `.github/workflows/` is live.** GitHub reads no other directory. Two
upstream workflows were moved to `Tools/ci/` because a `.github/workflows/` inside a
subfolder is a hazard: it never runs, but it looks runnable to anyone scanning the
tree.

**`Engines/` is vendored verbatim.** Its internal layout is upstream's. Reorganising
it would break the "re-vendored trees must be reproducible" check in CI and detach the
code from the attribution in `NOTICE`.

**`Platform/` is a target root, like `KlyxSign/` is the app's.** The extension's
sources, `Info.plist` and entitlements sit directly in it — there is no
per-extension subfolder. `project.yml` declares `path: Platform`
for that target, and `Tools/klyx-arch-check.py` asserts both directions: everything
the target compiles lives under `Platform/`, and every `.swift` under `Platform/` is
compiled by it. That second assertion is the important one, because a file that drifts
out of a target's source path is not a build warning — it is silently not compiled.

## Checking it

```bash
python3 Tools/check-paths.py        # checkout consistent? every path exists, exact case?
python3 Tools/klyx-arch-check.py    # layer boundaries, plists, ATS policy
```

`check-paths.py` compares against the **tracked** path list rather than the
filesystem, so a case-insensitive laptop cannot hide a `Brandmark.png` /
`brandmark.png` split that a Linux runner would fail on.
