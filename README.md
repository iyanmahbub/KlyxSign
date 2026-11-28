<div align="center">

# KlyxSign

**On-device iOS signer and guest sandbox.**
Sign, install and run IPAs without a Mac, a developer account, or Xcode.

[![iOS 16.0+](https://img.shields.io/badge/iOS-16.0%2B-000?logo=apple&logoColor=fff)](#)
[![AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-f43f5e)](LICENSE)
[![Build](https://github.com/raynmahbub/KlyxSign/actions/workflows/ci.yml/badge.svg)](https://github.com/raynmahbub/KlyxSign/actions/workflows/ci.yml)
[![Changelog](https://img.shields.io/badge/changelog-view-a0a0ad)](CHANGELOG.md)

![KlyxSign Demo](docs/assets/hero-demo.gif)

**New here?** [Getting started](docs/getting-started.md) ·
[Using KlyxSign](docs/usage.md) ·
[Signing & routing limits](docs/signing-limits.md)

</div>

---

## What it is

KlyxSign hosts two open-source engines as one app: a signing core and a guest
sandbox. It routes each IPA to the cheapest path that will actually work, and
says so when it can't.

Built on [LiveContainer](https://github.com/LiveContainer/LiveContainer)
(AGPL-3.0) and [SayoSign](https://github.com/murk-sus/SayoSign) (GPL-3.0).
Their source is vendored verbatim in `Engines/` — see [NOTICE](NOTICE).

---

## Features

### 1 · 3-way smart install

`SmartInstallRouter` reads the IPA's own `Info.plist` and picks a mode:

| Path | When it's chosen | What happens |
|---|---|---|
| **Container** | no `remote-notification`, no extensions | Runs inside KlyxSign. No install, no profile expiry. |
| **Free Apple ID** | you have a 7-day certificate | Signs with it; sweep runs at 2 days left. |
| **Paid `.p12`** | you have a full identity | Signs in place, keeps the app's own entitlements. |

Push and extensions force SpringBoard mode — rewriting an app strips them, so
the router refuses to pretend otherwise.

### 2 · Tweaks & customization

- `.dylib` and `.deb` tweaks — gzip, **xz** and **zstd** all decode without
  external libraries (`KlyxCoreC/src/zstd.c` is a freestanding decoder).
- Per-guest `.dylib`/`.deb` injection toggles, plus a global tweak folder.
- `Info.plist` and icon editing per guest, and a FairPlay check that reads
  `cryptid` from the Mach-O `encryption_info_command`.

### 3 · Automation & recovery

- **7-day auto-renewal** via `BGAppRefreshTask`, sweeping at 2 days left.
  Best-effort by platform design — for a guaranteed run, use a Shortcut.
- **OCSP re-check** before renewal, so a revoked certificate is never reused.
- **Siri Shortcuts** — *Refresh KlyxSign Certificates*, *Check KlyxSign App
  Updates* (`AppIntents`, iOS 16+).
- **`SafeModeGuard`** — if a launch never reports healthy, the next session
  starts with tweak injection bypassed, and a banner lets you re-enable it.

### 4 · Storage, transfer & Live Activities

- **Encrypted vault** — `.klyxbackup` with PBKDF2-HMAC-SHA256 (310 000 rounds)
  + AES-GCM. Metadata only: repository lists, tweak names, certificate details.
  **Private keys are never included.**
- **Wi-Fi uploader** — the app advertises `_http._tcp` as `klyxsign`, so
  `http://kylxsign.local:8080` accepts drag-and-drop from any browser on the
  network.
- **Live Activities** — download, sign and renewal progress on the Lock Screen
  and Dynamic Island (iOS 16.1+).

### 5 · Web portal (`docs/`)

Static, no backend, works offline:

- **Inspector** — drop an `.ipa`, `.p12` or `.mobileprovision`; parsed entirely
  in the tab with `FileReader` + JSZip. Nothing is uploaded. A `.p12` is read as
  a *structure* only, and the page says plainly that the key was not decrypted.
- **Installer** — builds an `itms-services://` OTA manifest for an IPA you host.

---

## Quick start

1. **Install KlyxSign** — sideload the unsigned IPA from
   [Releases](https://github.com/raynmahbub/KlyxSign/releases) with your usual
   signer (AltStore, SideStore, ESign…). It cannot sign itself into existence —
   [here is why](docs/signing-limits.md#why-klyxsign-cannot-install-itself).
2. **Add an identity** — *Certificates →* import a `.p12`, or sign in with an
   Apple ID for a 7-day certificate.
3. **Install something** — import an IPA into *Containers*. The router picks
   Container / Free Apple ID / Paid and shows why.

---

## Build from source

```bash
git clone https://github.com/raynmahbub/KlyxSign.git
cd KlyxSign

./Tools/klyx-prepare.sh     # vendor patch pipeline (idempotent)
xcodegen generate           # needs: brew install xcodegen

xcodebuild -project KlyxSign.xcodeproj \
           -scheme KlyxSign \
           -configuration Release \
           -sdk iphoneos \
           -destination 'generic/platform=iOS' \
           CODE_SIGNING_ALLOWED=NO \
           build
```

Then package `Payload/KlyxSign.app` into an `.ipa` and sign it out-of-band.

Verify the architecture without Xcode at all:

```bash
python3 Tools/klyx-arch-check.py     # hexagonal boundary rules
python3 Tools/klyx-vault-vector.py   # .klyxbackup format vectors
```

---

## Architecture

One-way dependency arrow, enforced by `Tools/klyx-arch-check.py`:

```
Features/ · DesignSystem/     SwiftUI only — no engine symbol, no FileManager
        │  Shared/Ports.swift   9 protocols + DTOs (inert)
App/                          DependencyContainer · ScreenFactory · SafeModeGuard
Services/ · Storage/          adapters — the only layer touching engines & disk
Engines/                      vendored upstream, verbatim
```

The five vendored screens are handed to `Features/` as `AnyView` by
`ScreenFactory`, because they are `@EnvironmentObject` consumers and cannot be
expressed as data. That single type-erased seam is what keeps the arrow
one-way.

---

## Documentation

| Guide | Covers |
|---|---|
| [Getting started](docs/getting-started.md) | Requirements, bootstrapping the app, first certificate, first install |
| [Using KlyxSign](docs/usage.md) | The five tabs, the routing sheet, importing, automation, backup, storage layout |
| [Signing & routing limits](docs/signing-limits.md) | Why it cannot self-install, how `remote-notification` and extensions force SpringBoard, certificate failures, Safe Mode's blind spot |

`docs/` also holds the [web portal](#5--web-portal-docs) — the inspector and OTA
installer are static pages, not guides.

---

## Known limits

These are real; the UI reports them rather than hiding them.

- **Nothing here has been compiled by CI yet.** `xcodebuild` has never run on
  this tree. Treat the first green build as the milestone, not this file.
- **`libsayoidev.a` is absent**, so the Apple ID / Anisette path does not link.
  Build it with `cargo build --release --target aarch64-apple-ios` in
  `Engines/KlyxIdev`, then add `-lsayoidev` to `project.yml`.
- **No `.mobileprovision` picker.** Signing keeps the app's existing
  entitlements; a profile-based flow is not wired.
- **`SafeModeGuard` cannot see a guest crash.** It catches a failed hand-off,
  not a guest that starts and then dies on its own.
- **Guests can't be killed from the host.** They are separate processes; use the
  app switcher.
- **Repository sources must be HTTPS.** ATS allows local networking only — enough for
  the Wi-Fi uploader and the on-device install server — so a public `http://` source
  is refused by iOS. Add it under `NSExceptionDomains` if one has to be supported.

Full list in [Engines/README.md](Engines/README.md).

---

## Licence

**AGPL-3.0** — see [LICENSE](LICENSE) and [NOTICE](NOTICE).

KlyxSign embeds AGPL-3.0 and GPL-3.0 code, so any binary you distribute must
come with the complete corresponding source. Upstream copies, attribution and
licence headers are preserved under `Engines/`; renaming the app changed none
of that.
