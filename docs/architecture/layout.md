# Repository layout

Where everything lives, and why.

## The tree

```
.
├── VexSign/                 the host application target
│   ├── App/                  composition: DependencyContainer, ScreenFactory, deep links, Safe Mode
│   ├── Features/             SwiftUI: Discover, Containers, Sources, Settings, and the unified IPA review flow
│   ├── Services/             first-party signing, Apple ID, Lockdown/AFC transport, guest runtime, OCSP, vault
│   ├── Storage/              library, kept originals, and guest sandbox backup stores
│   ├── Shared/               VexSign-Bridging-Header.h
│   └── Resources/
│       └── Brand/            master artwork and appearance derivatives
│           ├── Brand.png            master artwork — Light appearance at master size
│           ├── AppIcon.png          generated · Light · full-bleed opaque
│           ├── AppIconDark.png      generated · Dark · full-bleed opaque
│           ├── AppIconTinted.png    generated · Tinted · silver on charcoal
│           ├── AppIconClear.png     generated · Clear · RGBA frosted glass
│           └── Brandmark.png        generated · transparent K emblem
│
├── Core/                     100% first-party C11 and Objective-C modules
│   ├── VexDeviceLink/       Lockdown plist framing, AFC codec, and native device-link helpers
│   ├── VexMachO/            Mach-O parser/mutator/signer plus VexZip.c/.h for bounded ZIP/IPA work
│   ├── VexHook/             ARM64 inline hooker, prologue relocator, GOT rebinder, ObjC swizzler
│   └── VexGuestRuntime/     in-process dlopen guest loader and sandbox/Keychain/NSBundle hooks
│
├── Packages/                 local Swift packages enforcing physical module boundaries
│   ├── VexShared/           Foundation-only DTOs and capability ports
│   │   └── SigningPorts.swift · CatalogPorts.swift · ContainerPorts.swift · TransferPorts.swift · SettingsPorts.swift
│   └── VexDesignSystem/     SwiftUI + VexShared design tokens, cards, pills, and ScreenFactoryPort
│
├── Platform/                 WidgetKit Live Activity extension target
│   ├── VexSignLiveActivity.swift
│   ├── VexJobAttributes.swift      shared contract (compiled into both targets)
│   ├── Info.plist · VexSignLiveActivity.entitlements
│   └── README.md
│
├── VexSignTests/            XCTest unit and source-tree contract suites
├── Config/                   Info.plist · VexSign.entitlements
├── Tools/                    asset staging, signing/transport/archive harnesses, architecture gates
│   ├── vex-prepare.sh       deterministic asset staging; idempotent
│   ├── check-paths.py        structure and case-exact path gate
│   └── vex-arch-check.py    hexagonal boundaries, plists, ATS, deployment floor
│
├── docs/                     documentation and GitHub Pages portal (`docs/site/`)
├── .github/workflows/        ci.yml · pages.yml · release.yml · nightly.yml
├── project.yml               XcodeGen spec — the source of truth for the build
└── README.md · CHANGELOG.md · CONTRIBUTING.md · LICENSE
```

The ZIP/IPA implementation is in `Core/VexMachO/VexZip.c` and
`Core/VexMachO/VexZip.h`, alongside the Mach-O parser in the same module. The
first-party C11 / Objective-C surface is `VexMachO` (including `VexZip`),
`VexDeviceLink`, `VexGuestRuntime`, and `VexHook`.

The app has one four-tab workspace: **Discover**, **Containers**, **Sources**, and
**Settings**. Settings is one searchable index with six sections: Signing & Apple
Account; IPA & Signing Rules; Delivery, Pairing & LAN; Appearance & Experience;
Vault, Storage & Diagnostics; and About VexSign. IPA imports from Files, the Share
Sheet, HTTPS URLs, LAN Upload, and Discover converge on one **IPA X-Ray, Preflight &
OneView Pipeline** sheet. The preflight card exposes one-tap working-copy fixes for
**Sign Without Watch App**, **Sign Without Extensions**, and **Strip App Groups**.
The shared pipeline dashboard is reused by the review sheet and the standalone
mini-player sheet. The app shell stacks `SigningMiniPlayer` and `ClipboardBanner` in
one `.safeAreaInset(edge: .bottom)` above the native tab bar so neither overlays tab
content.

## Layout rules

**Artwork lives with the app, not with the docs.** `VexSign/Resources/Brand/` holds the
source PNGs verified by `Tools/render-icon.py --check`. `Assets.xcassets` is staged by
`Tools/stage-assets.py` and gitignored so derived copies never drift.

**`Features/` is physically isolated from concrete services and C/ObjC engines.** Every
screen in `VexSign/Features/` talks exclusively through protocols in `Packages/VexShared`
and `Packages/VexDesignSystem`, enforced both by Swift module boundaries and by
`Tools/vex-arch-check.py`.

**`Platform/` is a target root, like `VexSign/` is the app's.** Every `.swift` file under
`Platform/` is compiled by `VexSignLiveActivity`, and `Platform/VexJobAttributes.swift`
is compiled into both targets so ActivityKit sees identical `ActivityAttributes` types.

## Checking it

```bash
python3 Tools/check-paths.py        # checkout consistent? every path exists, exact case?
python3 Tools/vex-arch-check.py    # layer boundaries, plists, ATS policy
```
