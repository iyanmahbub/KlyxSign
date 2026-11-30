# Repository layout

Where everything lives, and why.

## The tree

```
.
├── KlyxSign/                 the host application target
│   ├── App/                  composition: DependencyContainer, ScreenFactory, deep links, Safe Mode
│   ├── Features/             SwiftUI views — imports Foundation, SwiftUI, KlyxShared, KlyxDesignSystem only
│   ├── Services/             first-party signing, Apple ID, Lockdown/AFC transport, guest runtime, OCSP, vault
│   ├── Storage/              library, kept originals, and guest sandbox backup stores
│   ├── Shared/               KlyxSign-Bridging-Header.h
│   └── Resources/
│       └── Brand/            master artwork and appearance derivatives
│           ├── Brand.png            master artwork — Light appearance at master size
│           ├── AppIcon.png          generated · Light · full-bleed opaque
│           ├── AppIconDark.png      generated · Dark · full-bleed opaque
│           ├── AppIconTinted.png    generated · Tinted · silver on charcoal
│           ├── AppIconClear.png     generated · Clear · RGBA frosted glass
│           └── Brandmark.png        generated · transparent K emblem
│
├── Core/                     first-party C11 and Objective-C engines
│   ├── KlyxDeviceLink/       Lockdown big-endian plist framing, 40-byte AFC codec, cancellation tokens
│   ├── KlyxMachO/            64-bit/FAT Mach-O parser/mutator/signer and hardened ZIP/IPA engine
│   ├── KlyxHook/             ARM64 inline hooker, prologue relocator, GOT rebinder, ObjC swizzler
│   └── KlyxGuestRuntime/     in-process dlopen guest loader and sandbox/Keychain/NSBundle hooks
│
├── Packages/                 local Swift packages enforcing physical module boundaries
│   ├── KlyxShared/           Foundation-only ports, DTOs, errors, and environment constants
│   └── KlyxDesignSystem/     SwiftUI + KlyxShared design tokens, cards, pills, and ScreenFactoryPort
│
├── Platform/                 WidgetKit Live Activity extension target
│   ├── KlyxSignLiveActivity.swift
│   ├── KlyxJobAttributes.swift      shared contract (compiled into both targets)
│   ├── Info.plist · KlyxSignLiveActivity.entitlements
│   └── README.md
│
├── KlyxSignTests/            XCTest unit and source-tree contract suites
├── Config/                   Info.plist · KlyxSign.entitlements
├── Tools/                    asset staging, signing/transport/archive harnesses, architecture gates
│   ├── klyx-prepare.sh       deterministic asset staging; idempotent
│   ├── check-paths.py        structure and case-exact path gate
│   └── klyx-arch-check.py    hexagonal boundaries, plists, ATS, deployment floor
│
├── docs/                     documentation and GitHub Pages portal (`docs/site/`)
├── .github/workflows/        ci.yml · pages.yml · release.yml · nightly.yml
├── project.yml               XcodeGen spec — the source of truth for the build
└── README.md · CHANGELOG.md · CONTRIBUTING.md · LICENSE
```

## Layout rules

**Artwork lives with the app, not with the docs.** `KlyxSign/Resources/Brand/` holds the
source PNGs verified by `Tools/render-icon.py --check`. `Assets.xcassets` is staged by
`Tools/stage-assets.py` and gitignored so derived copies never drift.

**`Features/` is physically isolated from concrete services and C/ObjC engines.** Every
screen in `KlyxSign/Features/` talks exclusively through protocols in `Packages/KlyxShared`
and `Packages/KlyxDesignSystem`, enforced both by Swift module boundaries and by
`Tools/klyx-arch-check.py`.

**`Platform/` is a target root, like `KlyxSign/` is the app's.** Every `.swift` file under
`Platform/` is compiled by `KlyxSignLiveActivity`, and `Platform/KlyxJobAttributes.swift`
is compiled into both targets so ActivityKit sees identical `ActivityAttributes` types.

## Checking it

```bash
python3 Tools/check-paths.py        # checkout consistent? every path exists, exact case?
python3 Tools/klyx-arch-check.py    # layer boundaries, plists, ATS policy
```
