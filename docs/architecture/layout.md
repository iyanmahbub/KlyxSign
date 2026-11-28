# Repository layout

Where everything lives, and why. If a path looks wrong, read the first section
before moving anything.

## Read this first: `main` contains only `README.md`

This repository's source lives on the branch under active development, not on
`main`. At the time of writing:

| | `main` | this branch |
|---|---|---|
| Files | **1** (`README.md`) | 450 |
| Commits ahead | — | 39 |

So a comparison against `main` reports **every** directory as "missing", and no
folder can look like it is in the right place. That is not a path defect and
rearranging directories cannot fix it: `main` is simply an initial commit that
predates the project being imported.

**The correction is a merge, not a `git mv`** — and that is the repository owner's
call, not a structural edit:

```bash
git checkout main
git merge --ff-only arena/afb2f538-klyxsign   # 39 commits, README already present
```

`git merge --ff-only` works because `main` is an ancestor of the branch: nothing
diverges, so no content is merged and nothing is lost. Afterwards `main` has the
same 450 files and the "mismatch" is gone for good.

`Tools/check-paths.py` fails the build if the checkout is inconsistent with its own
`HEAD`. It cannot detect this case, because nothing is inconsistent — `main` really
does contain one file.

## The tree

```
.
├── KlyxSign/                 the app target
│   ├── App/                  composition: container, screens, deep links, safe mode
│   ├── Features/             SwiftUI only — no engine symbol, no FileManager
│   ├── DesignSystem/         shared views and tokens
│   ├── Services/             adapters — the only layer that touches engines and disk
│   ├── Storage/
│   ├── Shared/               Ports.swift (10 protocols) + constants; inert
│   ├── System/
│   └── Resources/
│       └── Brand/            every image the brand owns
│           ├── Brandmaster.png       master artwork — the only non-generated image
│           ├── AppIcon1024.png       generated · Light · opaque RGB
│           ├── AppIcon1024Dark.png   generated · Dark · transparent background
│           ├── AppIcon1024Tinted.png generated · Tinted · grayscale
│           ├── AppIconDrawn.png      recovered · the previous icon, not staged
│           └── Brandmark.png         generated · plate baked in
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
│   ├── KlyxIdev/             on-device pairing bridge
│   ├── KlyxCoreC/
│   └── KlyxHook/
│
├── KlyxSignTests/            unit tests
├── Config/                   Info.plist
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
