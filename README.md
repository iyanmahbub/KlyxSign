<div align="center">

<img src="KlyxSign/Resources/Brand/AppIcon1024.png" width="120" alt="KlyxSign">

# KlyxSign

**Sign, install and run IPAs on your iPhone — no Mac, no Xcode, no developer account.**

[![iOS 16.0+](https://img.shields.io/badge/iOS-16.0%2B-000?logo=apple&logoColor=white)](#requirements)
[![Swift 5](https://img.shields.io/badge/Swift-5-orange?logo=swift&logoColor=white)](#architecture)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-f43f5e)](#license)
[![CI](https://github.com/raynmahbub/KlyxSign/actions/workflows/ci.yml/badge.svg)](https://github.com/raynmahbub/KlyxSign/actions/workflows/ci.yml)
[![Changelog](https://img.shields.io/badge/changelog-view-a0a0ad)](CHANGELOG.md)

[**⬇︎ Stable**](https://github.com/raynmahbub/KlyxSign/releases) &nbsp;·&nbsp;
[**⚡ Nightly**](https://github.com/raynmahbub/KlyxSign/actions/workflows/ci.yml) &nbsp;·&nbsp;
[**📖 Docs**](docs/getting-started.md)

<sub>Nightly builds are CI artifacts — a GitHub sign-in is required to download them.</sub>

![KlyxSign demo](docs/site/assets/hero-demo.gif)

</div>

---

## What it is

KlyxSign is a complete iOS signing and runtime stack in one app. It reads each IPA's own
manifest, routes it to the cheapest path that will actually work, and tells you when a
path is closed instead of failing quietly.

Two open-source engines do the heavy lifting — a signing core and a guest sandbox. They
are vendored verbatim under `Engines/` and unified behind a host layer of 9 protocol
ports, so the UI never touches an engine type or the filesystem directly.

> **It cannot install itself.** Signing requires a signer that is already running. Use
> AltStore, SideStore, ESign or a paid certificate once, then KlyxSign does the rest.
> [Why this is structural, not a bug →](docs/signing-limits.md#why-klyxsign-cannot-install-itself)

---

## Features

**🧭 Smart routing** — `SmartInstallRouter` picks a mode per IPA from its `Info.plist`:

| Mode | Chosen when | Result |
|:--|:--|:--|
| 🟢 **Container** | no push, no extensions | runs in-process — no install, no expiry |
| 🔵 **Free Apple ID** | you have a 7-day certificate | signs with it, auto-renews at 2 days left |
| 🟣 **Paid `.p12`** | you have a full identity | signs in place, keeps the app's entitlements |

Push and extensions force a real install — rewriting them away would silently break a
feature you asked for, so the router installs and explains why.

**🪄 Tweaks & customisation** — `.dylib` and `.deb` injection with gzip, **xz** and
**zstd** support (zstd is a freestanding decoder, no external library). Per-guest
injection toggles, `Info.plist` and icon editing, and a FairPlay check that reads
`cryptid` from the Mach-O `encryption_info_command`.

**🤖 Automation & recovery** — 7-day auto-renewal via `BGAppRefreshTask`, an OCSP
re-check before every renewal so a revoked certificate is never reused, Siri Shortcuts
(*Refresh Certificates*, *Check App Updates*) built on `AppIntents`, and `SafeModeGuard`,
which starts a guest with tweaks bypassed when its last launch never reported healthy.

**🔐 Storage & transfer** — `.klyxbackup` vault (PBKDF2-HMAC-SHA256, 310 000 rounds,
AES-GCM; metadata only, **never private keys**), a LAN uploader on
`http://klyxsign.local:8080` with a per-session QR token, `klyxsign://` deep links, and
repository browsing with genuine newer-version detection.

**📺 Live Activities** — download, sign and renewal progress on the Lock Screen and
Dynamic Island (iOS 16.1+).

**🌐 Web portal** (`docs/site/`) — a static, offline inspector that parses `.ipa`, `.p12`
and `.mobileprovision` entirely in the browser with `FileReader` + JSZip (nothing is
uploaded; a `.p12` is read as a structure only), an `itms-services://` OTA manifest
builder, and one-tap source links for AltStore, SideStore and LiveContainer.

---

## Architecture

Six host layers, one dependency arrow, enforced by `Tools/klyx-arch-check.py` and by
`KlyxSignTests`:

```
Features/ · DesignSystem/    SwiftUI only — no engine symbol, no FileManager
        │                    Shared/Ports.swift — 9 protocols + DTOs
App/                         DependencyContainer · ScreenFactory · SafeModeGuard
Services/ · Storage/         adapters — the only layer touching engines & disk
Engines/                     vendored upstream, verbatim
```

**4 targets:** the app, the Live Activity extension, the test bundle, and
`KlyxSubstrate` — the hooking engine, which is embedded but never linked, because it
exports `MSHookFunction` for the *guest* process.

The five vendored screens are handed to `Features/` as `AnyView` by `ScreenFactory`.
That single type-erased seam is what keeps the arrow one-way while still letting
vendored screens keep their `@EnvironmentObject` design.

<details>
<summary><b>Why one module instead of frameworks?</b></summary>

<br>

SayoSign's `AppState` and LiveContainer's `DataManager` are plain internal types with no
module boundary; splitting them into frameworks would mean marking some 270 types
`public`. One target, one `@main`, one bridging header — which is why the excluded-file
lists in `project.yml` are not optional.

</details>

---

## Add as a source

KlyxSign publishes a repository feed, so AltStore, SideStore and LiveContainer can pick
up new builds without downloading each IPA by hand.

**Feed:** `https://raynmahbub.github.io/KlyxSign/source.json`

| App | One tap | Feed |
|:--|:--|:--|
| AltStore | `altstore://source?url=<feed>` | ✅ |
| SideStore | `sidestore://source?url=<feed>` | ✅ |
| LiveContainer | `livecontainer://source?url=<feed>` | ✅ |

The `<feed>` value must be percent-encoded, which is what the buttons on the
[portal](https://raynmahbub.github.io/KlyxSign/) and these snippets do for you:

```markdown
[Add to AltStore](altstore://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json)
[Add to SideStore](sidestore://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json)
[Add to LiveContainer](livecontainer://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json)
```

The scheme handlers only exist on a device with that app installed; from a desktop
browser, paste the feed URL into the app's own "add source" field instead.

---

## Requirements

- **iOS 16.0+** (Live Activities 16.1+)
- **A signer to install it once** — AltStore, SideStore, ESign, Sideloadly, or a paid
  certificate
- **macOS + Xcode 15+** to build from source

---

## Quick start

1. **Install KlyxSign** — sideload the unsigned IPA from
   [Releases](https://github.com/raynmahbub/KlyxSign/releases) with your usual signer.
2. **Add an identity** — *Certificates* → import a `.p12`, or sign in with an Apple ID
   for a 7-day certificate. Press **Sync** so the engines can see it.
3. **Install something** — import an IPA into *Library*. The routing sheet names the
   mode it picked and why.

A signed copy is never shipped on purpose: it would be tied to someone else's
certificate and die with it.

📘 **[Getting started →](docs/getting-started.md)** &nbsp;·&nbsp;
🧭 **[Using KlyxSign →](docs/usage.md)** &nbsp;·&nbsp;
⚖️ **[Signing & routing limits →](docs/signing-limits.md)**

---

## Build from source

```bash
git clone https://github.com/raynmahbub/KlyxSign.git
cd KlyxSign

./Tools/klyx-prepare.sh      # deterministic patch + asset pipeline (idempotent)
xcodegen generate            # brew install xcodegen

xcodebuild -project KlyxSign.xcodeproj -scheme KlyxSign \
           -configuration Release -sdk iphoneos \
           -destination 'generic/platform=iOS' \
           CODE_SIGNING_ALLOWED=NO build
```

Package `Payload/KlyxSign.app` into an `.ipa` and sign it out of band.

**Verify without Xcode** — both run on any OS, including Linux:

```bash
python3 Tools/klyx-arch-check.py     # hexagonal boundaries, plists, ATS policy
python3 Tools/klyx-vault-vector.py   # .klyxbackup format vectors
```

---

## Documentation

| Guide | Covers |
|:--|:--|
| [Getting started](docs/getting-started.md) | Bootstrapping the app, first certificate, first install, failure modes |
| [Using KlyxSign](docs/usage.md) | All five tabs, the routing sheet, importing, automation, backup, storage layout |
| [Signing & routing limits](docs/signing-limits.md) | Why it cannot self-install, how routing decides, cleartext policy, Safe Mode's blind spot |

---

## Known limits

Real, and reported in-app rather than hidden.

- **No release has been tagged yet.** The build workflow exists and has not run, so treat
  the first green build as the milestone.
- **`libsayoidev.a` is absent**, so the Apple ID / Anisette path does not link yet:
  `cargo build --release --target aarch64-apple-ios` in `Engines/KlyxIdev`, then add
  `-lsayoidev`.
- **No `.mobileprovision` picker** — signing keeps the app's existing entitlements; a
  profile-driven flow is not wired.
- **`SafeModeGuard` cannot see a guest crash.** It catches a failed hand-off, not a guest
  that starts and then dies on its own.
- **Guests cannot be killed from the host.** They are separate processes; use the app
  switcher.
- **iOS decides when background renewal runs.** Best-effort by platform design — use a
  Shortcut automation for a guaranteed run.

Deeper list in [Engines/README.md](Engines/README.md).

---

## License

**AGPL-3.0** — see [LICENSE](LICENSE) and [NOTICE](NOTICE).

KlyxSign embeds AGPL-3.0 and GPL-3.0 code, so any binary you distribute must ship with
the complete corresponding source. Upstream copies, attribution and license headers are
preserved verbatim under `Engines/`.

<div align="center">

<br>

**Made with ❤️ for people who just want to run their own apps.**

<sub>Not affiliated with Apple. Sideload responsibly.</sub>

</div>
