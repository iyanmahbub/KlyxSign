<div align="center">

<img src="KlyxSign/Resources/Brand/Brandmark.png" width="120" alt="KlyxSign">

# KlyxSign

**An original standalone iOS product by Rayn Mahbub (@raynmahbub).** Sign, install and run IPAs on your iPhone.

Stable releases: [`source.json`](https://raynmahbub.github.io/KlyxSign/source.json) · Beta/Nightly: [`nightly.json`](https://raynmahbub.github.io/KlyxSign/nightly.json) · Bundle ID: `com.klyxsign.app`

[![iOS 16.0+](https://img.shields.io/badge/iOS-16.0%2B-000?logo=apple&logoColor=white)](#-requirements)
[![Swift 5](https://img.shields.io/badge/Swift-5-orange?logo=swift&logoColor=white)](#-architecture)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-f43f5e)](#-license)
[![CI](https://github.com/raynmahbub/KlyxSign/actions/workflows/ci.yml/badge.svg)](https://github.com/raynmahbub/KlyxSign/actions/workflows/ci.yml)
[![Changelog](https://img.shields.io/badge/changelog-view-a0a0ad)](CHANGELOG.md)

[**📖 Docs**](docs/getting-started.md) &nbsp;·&nbsp;
[**Stable feed**](https://raynmahbub.github.io/KlyxSign/source.json) &nbsp;·&nbsp;
[**Beta / Nightly feed**](https://raynmahbub.github.io/KlyxSign/nightly.json) &nbsp;·&nbsp;
[**Bootstrap**](#-bootstrap--add-as-a-source)

<sub>Nightly builds are CI artifacts — a GitHub sign-in is required to download them.</sub>

![KlyxSign demo](docs/site/assets/hero-demo.gif)

</div>

---

## ⬇️ Download

<p align="center">
  <a href="https://github.com/raynmahbub/KlyxSign/releases/latest">
    <img src="https://img.shields.io/badge/Download-.ipa-f43f5e?style=for-the-badge&logo=apple&logoColor=white" alt="Download .ipa" height="52">
  </a>
  &nbsp;
  <a href="#-bootstrap--add-as-a-source">
    <img src="https://img.shields.io/badge/Add%20as%20a-Source-14141a?style=for-the-badge&logo=rss&logoColor=f43f5e" alt="Add as a Source" height="52">
  </a>
</p>

<p align="center">
  <a href="https://github.com/raynmahbub/KlyxSign/releases/latest"><strong>⬇︎ Download the latest .ipa</strong></a>
  &nbsp;·&nbsp;
  <a href="https://raynmahbub.github.io/KlyxSign/"><strong>🌐 Web portal</strong></a>
  &nbsp;·&nbsp;
  <a href="#-bootstrap--add-as-a-source"><strong>🧩 Add as a Source</strong></a>
</p>

<sub>The IPA is **unsigned on purpose** — a signed copy would be bound to someone
else's certificate and die with it. You sign it once with your own identity; see
[Bootstrap](#-bootstrap--add-as-a-source).</sub>

---

## ✨ What it is

KlyxSign is an original standalone iOS product for signing, installing and running compatible apps in a guest runtime. Its SwiftUI features use Foundation-only ports, first-party Swift services adapt those contracts, and the app is backed by first-party C11 / Objective-C modules under `Core/`. All IPA entry points converge on one review sheet; no import silently signs or installs an archive. The [architecture notes](docs/architecture/layout.md) document the implementation and the [device-validation checklist](docs/device-validation.md) separates implementation claims from physical-device evidence.

---

## 🚀 Features

### 🧭 Smart routing

Import from **Files**, the **Share Sheet**, an HTTPS install URL, **LAN Upload**, or **Discover** and KlyxSign opens the same **IPA X-Ray, Preflight & OneView Pipeline** sheet. It shows archive metadata, Mach-O encryption, nested targets, entitlements, privacy signals, and profile compatibility before choosing guest registration or Home Screen delivery. Suggested one-tap working-copy pills are **Sign Without Watch App**, **Sign Without Extensions**, and **Strip App Groups**; the original IPA is never modified. The sheet also supports side-by-side bundle-ID clones, verified single-architecture copies (not decryption), and targeted failure guidance. A `remote-notification` background mode or bundled extension is a routing hint, not a compatibility guarantee. Registering a guest is not a successful launch.

### 🔏 Signing identities and profiles

- **Imported identity:** select a `.p12`, its password and a matching `.mobileprovision`. Import alone doesn't establish trust, entitlements or duration.
- **Apple account:** interactive enrollment creates a certificate/key and requests a profile for the target app. Trusted-device verification is the default; SMS fallback, resend/recovery diagnostics, six-digit validation and iOS one-time-code autofill are available. Free and paid profiles have different restrictions; check the actual dates and device list.
- **Signing:** the route checks the selected key, certificate, profile and bundle ID. It works on a private copy, signs supported nested code before the app, and reopens the IPA before publishing it. Profile-derived entitlements may differ from the input app's.
- **Certificate sync** is for the guest runtime's legacy mirror. The host's routed signer uses the selected identity directly. See [security notes](docs/security.md) before importing sensitive material.

### 🪄 Tweaks & customisation

- **`.dylib` and `.deb` injection** with **gzip**, **xz** and **zstd** — zstd via a
  freestanding decoder, no external library
- **Per-guest injection toggles** — turn tweaks off for one app, not all of them
- **`Info.plist` editing** and **icon replacement** per guest
- **Tweak browser** — pick a package from Files; libraries are taken out and loaded
  at launch, nothing is written to the system

### 🤖 Automation & recovery

- **Official release check** in About reads the stable or nightly feed and opens the GitHub release/IPA; KlyxSign never self-installs or replaces its running app
- **Expiry checks** via an opportunistic `BGAppRefreshTask`; it does not renew credentials or reinstall apps
- **Siri Shortcuts** — *Refresh Certificates*, *Check App Updates* — built on
  `AppIntents`
- **Safe mode** — `SafeModeGuard` starts a guest with tweaks bypassed when its last
  launch never reported healthy
- **Delivery recovery** — keeps a non-secret attempt record and asks you to check the
  Home Screen after an uncertain install; it cannot query device inventory or verify automatically
- **Deep links** — `klyxsign://` routes to a tab, source, IPA review or transfer session

### 🔐 Storage & transfer

- **`.klyxbackup` vault** — PBKDF2-HMAC-SHA256, 310 000 rounds, AES-GCM; metadata
  only; **no signing keys or passwords are included in the backup**
- **LAN uploader** on `http://klyxsign.local:8080` with a per-session token in the upload URL
- **Repository browsing** with real newer-version detection, not just a version string
- **Remote IPA downloads** — HTTP(S)-only links without embedded credentials; checks final redirect, a 2 GiB size ceiling and ZIP signature before adding the file to Inbox
- **Device setup & pairing** — on compatible iOS 27+ devices, KlyxSign probes LocalDevVPN's `10.7.0.1:49152` endpoint, starts Apple's on-device pairing flow, and stores the resulting record with complete file protection. Developer Mode can only be enabled by you in iOS Settings; tunnel reachability is not proof of pairing or installation.
- **Device transport** — the phone build uses the first-party C11 `Core/KlyxDeviceLink` implementation and Swift adapters; pairing, reachability and actual delivery still require a compatible phone

### 📺 Live Activities

Download, signing, transfer and transport-reported installation progress on the **Lock Screen** and **Dynamic
Island** (iOS 16.1+); the six-digit PIN appears during pairing. The final state still asks you to verify on the Home Screen and is not an OS installation receipt. Isolated in its own extension target under
`Platform/`, with an enforced import allowlist.

### 🌐 KlyxSign source feed

KlyxSign publishes its own `docs/site/source.json` feed for optional compatible
catalogs; the feed is branded and maintained by this project.

### 🖥️ Web portal — [`docs/site/`](docs/site/)

Static, offline, and it uploads nothing:

- **Inspector** — parses `.ipa`, `.p12` and `.mobileprovision` entirely in the
  browser with `FileReader` and the portal's own ZIP reader; a `.p12` is read as a structure only
- **OTA generator** — builds the `itms-services://` link and the `manifest.plist`
  iOS needs
- **KlyxSign `source.json`** — the project-owned release feed; optional source-client compatibility is documented below
- **Tunnel install URI support** — requests inspection and foreground confirmation; not advertised as a validated install
- **Terminal setup endpoint** — [KlyxSign's read-only shell helper](https://raynmahbub.github.io/KlyxSign/terminal.html) checks tunnel reachability and prints HTTPS-only source/IPA handoffs; it never installs silently or handles credentials
- **QR hand-off** — move a feed or the OTA installer link to the phone without typing

### 🧱 Engineering

- **Hexagonal split** enforced at compile time via local Swift packages
  (`Packages/KlyxShared`, `Packages/KlyxDesignSystem`) and checked by
  `Tools/klyx-arch-check.py` *and* `KlyxSignTests` — `Features/` and
  `KlyxDesignSystem` depend on ports, not concrete `Services/` adapters or `Core/` modules
- **Native and script tests** cover repository integrity, vault vectors, routing, pairing/tunnel readiness, Apple ID 2FA diagnostics, shell syntax and URL validation
- **Deterministic prepare pipeline** — `Tools/klyx-prepare.sh` is idempotent and
  leaves 0 dirty files from a clean clone
- **Brand artwork is generated** from geometry, with its own assertions — no alpha,
  full bleed, one connected glyph, contrast ≥ 3:1
- **First-party Core** — native C11 and Objective-C modules under `Core/`, owned and maintained in this repository

---

## 🏗️ Architecture

One four-tab workspace, one dependency arrow, enforced at module boundaries and in static/unit checks:

```text
Discover · Containers · Sources · Settings
        │
KlyxSign/Features/                     SwiftUI; all screens use KlyxShared ports
        │
Packages/KlyxShared/                   Foundation-only DTOs and capability ports
  SigningPorts.swift · CatalogPorts.swift · ContainerPorts.swift · TransferPorts.swift · SettingsPorts.swift
        │
KlyxSign/App/                           composition, navigation, routing, and import handoff
        │
KlyxSign/Services/ · KlyxSign/Storage/ first-party Swift adapters and persistence
        │
Core/                                   first-party C11 / Objective-C runtime and package modules
  KlyxMachO (includes KlyxZip.c/.h) · KlyxDeviceLink · KlyxGuestRuntime · KlyxHook
```

The archive ZIP implementation (`KlyxZip.c` and `KlyxZip.h`) lives inside
`Core/KlyxMachO/`. That module inspects and mutates Mach-O slices and provides the
bounded ZIP/IPA routines. `Core/KlyxDeviceLink` implements the native device-link
codecs; `Core/KlyxGuestRuntime` and `Core/KlyxHook` provide guest loading and ARM64
hooking. These are first-party modules compiled from this repository’s C11 and
Objective-C sources.

**4 targets:** the app, the Live Activity extension, the test bundle, and
`KlyxSubstrate` — the first-party hooking framework, embedded but never linked,
because it exports `MSHookFunction` for the *guest* process.

`ScreenFactory` supplies picker and capability-screen seams to `Features/`; it does
not expose concrete storage, signing, or transport implementations. The four tabs
are `Discover`, `Containers`, `Sources`, and `Settings`. Settings is one searchable
index with six sections: Signing & Apple Account; IPA & Signing Rules; Delivery,
Pairing & LAN; Appearance & Experience; Vault, Storage & Diagnostics; and About
KlyxSign. Files, Share Sheet, HTTPS URLs, LAN Upload, and Discover IPA handoffs all
enter the same review sheet, which embeds the shared OneView pipeline dashboard; the
signing mini-player and clipboard banner share a bottom safe-area inset above the tab
bar.

<details>
<summary><b>Why one module instead of frameworks?</b></summary>

<br>

The host app compiles its first-party Swift adapters and native Core modules in one
target. Splitting those internal contracts into frameworks would require widening
access across a large set of implementation types. One target, one `@main`, one
bridging header — which is why the excluded-file lists in `project.yml` are not optional.

</details>

---

<a id="bootstrap-add-as-a-source"></a>
## 🚀 Bootstrap / Add as a Source

KlyxSign is the product and publishes its own catalog feed. Compatible source clients are optional ways to discover **KlyxSign**; none is required to use the app or changes its brand, artwork, or release feed.

<p align="center">
  <img src="docs/site/assets/logo.png" width="84" alt="KlyxSign logo">
  <br>
  <strong>KlyxSign · source.json</strong>
  <br>
  <code>https://raynmahbub.github.io/KlyxSign/source.json</code>
</p>

### Release feeds

KlyxSign publishes two first-party feeds:

- **Stable:** [`https://raynmahbub.github.io/KlyxSign/source.json`](https://raynmahbub.github.io/KlyxSign/source.json)
- **Beta / Nightly:** [`https://raynmahbub.github.io/KlyxSign/nightly.json`](https://raynmahbub.github.io/KlyxSign/nightly.json)

Use the feed that matches the release channel you intend to test. Beta builds are unsigned prereleases and may be less reliable than Stable. The feed URLs are independent of any app brand or installation tool.

### First install and credential import

KlyxSign cannot sign or install itself. For a first install, use a signing route you already trust; that choice does not change KlyxSign's identity or its `source.json` feed. Source-client links above only add KlyxSign's catalog and are not claims of a device-validated KlyxSign install flow.

For certificate interoperability, if an external source offers a user-facing export, save an authorized matching `.p12` and `.mobileprovision` to Files and select them in KlyxSign. KlyxSign never reads another app's private container. The neutral `klyxsign://import-cert` route opens the same Files-based importer. Pairing-record import is optional. Apple certificate conflicts reuse a matching local key or present non-destructive options; revocation requires an explicit selection and warning.

### 🔌 Pairing-tunnel install (requires a compatible device)

The iPhone target builds the first-party C11 device-link implementation. A successful build is **not** proof of a valid pairing record, reachable device, compatible signed IPA, install or launch. See the [device-validation checklist](docs/device-validation.md) before treating any route as validated. Bootstrap KlyxSign with a separate supported signer. OTA prompts are not a fallback for profiles requiring paired installation.

### 🧰 The classic route

Install the unsigned IPA from [Releases](https://github.com/raynmahbub/KlyxSign/releases) with a signing workflow you already trust. Initial setup requirements vary by workflow; afterward, KlyxSign performs its on-device work only while its own profile, identity and required transport remain usable.

Either way, finish with:

1. **Add an identity** in *Certificates*. Select the matching certificate/profile or complete Apple-account setup. A successful guest mirror sync isn't profile validation.
2. **Inspect an owned IPA** from *Containers → +* or Files. Confirm the route. A tunnel report or OTA prompt is not proof of launch; follow the [device checklist](docs/device-validation.md).

A signed copy is never shipped on purpose: it would be tied to someone else's certificate and die with it.

📘 **[Getting started →](docs/getting-started.md)** &nbsp;·&nbsp;
🧭 **[Using KlyxSign →](docs/usage.md)** &nbsp;·&nbsp;
⚖️ **[Signing & routing →](docs/signing-limits.md)**

---

## Requirements

- **iOS 16.0+** — Live Activities 16.1+, on-device pairing 27+
- **An identity** — a `.p12` or an Apple ID
- **macOS + Xcode 26.3 and XcodeGen** only if you are building from source

---

## Build from source

```bash
git clone https://github.com/raynmahbub/KlyxSign.git
cd KlyxSign

./Tools/klyx-prepare.sh      # deterministic asset staging (idempotent)
xcodegen generate            # brew install xcodegen

xcodebuild -project KlyxSign.xcodeproj -scheme KlyxSign \
           -configuration Release -sdk iphoneos \
           -destination 'generic/platform=iOS' \
           CODE_SIGNING_ALLOWED=NO build
```

Package `Payload/KlyxSign.app` into an `.ipa` and sign it out of band.

**Verify without Xcode** — every one of these runs on any OS, including Linux:

```bash
python3 Tools/klyx-arch-check.py     # boundaries, plists, ATS policy, Live Activity isolation
python3 Tools/verify-provenance.py   # 100% first-party tree: no foreign names, notices or audit artefacts
python3 Tools/test-signing-core.py   # Core/KlyxMachO (`KlyxMachO.c` + `KlyxZip.c`) C11 signing & CMS verification
python3 Tools/test-idev-link.py      # Core/KlyxDeviceLink C11 ABI & link-map verification
python3 Tools/test-archive-safety.py # traversal, symlink, collision, bomb & CRC bounds
python3 Tools/klyx-vault-vector.py   # .klyxbackup format vectors
python3 Tools/test-bootstrap.py      # every generated install link round-trips
python3 Tools/render-icon.py --check # icon: size, alpha, full bleed, contrast
```

---

## 📚 Documentation

| Guide | Covers |
|:--|:--|
| [Architecture](docs/architecture/layout.md) | Layer boundaries, target layout, and the ports each layer may reach |
| [Decisions](docs/adr/README.md) | Architecture Decision Records — why each boundary, floor, format and gate exists |
| [Release standards](docs/release.md) | Semantic Versioning rules, what a release publishes, how to withdraw one |
| [Security policy](SECURITY.md) | Supported versions, private reporting, scope, and what CI enforces |
| [Device validation](docs/device-validation.md) | Physical-device run sheet, acceptance gates and evidence record template |
| 📘 [Getting started](docs/getting-started.md) | Bootstrapping the app, first certificate, first install, failure modes |
| 🧭 [Using KlyxSign](docs/usage.md) | The four tabs, the unified IPA review sheet, importing, automation, backup, storage layout |
| ⚖️ [Signing & routing limits](docs/signing-limits.md) | Why it cannot self-install, how routing decides, cleartext policy, Safe Mode's blind spot |
| 🎨 [Brand artwork](docs/design/README.md) | Where the brand lives, which files are generated, how the master reads at small sizes, and the iOS 26/27 icon appearances |
| 🗂️ [Repository layout](docs/architecture/layout.md) | Every directory and why it sits there |

---

## 🧑‍💻 Contributing

`Tools/klyx-prepare.sh` must leave a clean tree and every gate above must pass.
Commits and pull-request titles follow **Conventional Commits** with a mandatory
scope (`type(scope): imperative summary`); `main` is linear and squash-merged.
Releases follow **Semantic Versioning**, derived from the commits since the last
tag. Material decisions are recorded as ADRs under [`docs/adr/`](docs/adr/README.md).

- [Contributing](CONTRIBUTING.md) — commit grammar, gates, release rules, ADR process
- [Security policy](SECURITY.md) — private reporting and what is in scope
- [Pull request template](.github/pull_request_template.md) — what a review expects

---

## 📄 License

**AGPL-3.0** — see [LICENSE](LICENSE).

KlyxSign is a 100% first-party Swift, Objective-C, and C11 codebase distributed
under the GNU Affero General Public License v3.0.

<div align="center">

<br>

**Made with ❤️ for people who just want to run their own apps.**

<sub>Not affiliated with Apple. Sideload responsibly.</sub>

</div>
