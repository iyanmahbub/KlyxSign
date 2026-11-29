<div align="center">

<img src="KlyxSign/Resources/Brand/Brandmark.png" width="120" alt="KlyxSign">

# KlyxSign

**Sign, install and run IPAs on your iPhone — no Mac, no Xcode, no developer account.**

[![iOS 16.0+](https://img.shields.io/badge/iOS-16.0%2B-000?logo=apple&logoColor=white)](#-requirements)
[![Swift 5](https://img.shields.io/badge/Swift-5-orange?logo=swift&logoColor=white)](#-architecture)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-f43f5e)](#-license)
[![CI](https://github.com/raynmahbub/KlyxSign/actions/workflows/ci.yml/badge.svg)](https://github.com/raynmahbub/KlyxSign/actions/workflows/ci.yml)
[![Changelog](https://img.shields.io/badge/changelog-view-a0a0ad)](CHANGELOG.md)

[**📖 Docs**](docs/getting-started.md) &nbsp;·&nbsp;
[**🧩 KlyxSign source.json**](https://raynmahbub.github.io/KlyxSign/source.json) &nbsp;·&nbsp;
[**Bootstrap / compatibility**](#-bootstrap--add-as-a-source) &nbsp;·&nbsp;
[**⚡ Nightly**](https://github.com/raynmahbub/KlyxSign/actions/workflows/ci.yml)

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

KlyxSign combines SayoSign's IPA signer and LiveContainer's guest runtime in an iOS host. The host uses ports for routing, storage and device delivery; some vendored screens call the engines directly. The [reference source library](docs/audit/source-feature-map.md) maps upstream projects to KlyxSign capabilities; the [device-validation checklist](docs/device-validation.md) separates implementation claims from physical-device evidence.

---

## 🚀 Features

### 🧭 Smart routing

Import an IPA with **Containers → +** or open it from Files. The sheet identifies the app and recommends guest registration or a Home Screen install. A `remote-notification` background mode or bundled extension suggests that the app needs an installed identity. This is a heuristic, not a compatibility guarantee. The routed signer currently refuses extension/Watch targets: they need separate provisioning. Registering a guest is not a successful launch.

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
- **Device transport** — device builds require the Rust library; pairing, reachability and actual delivery still require a compatible phone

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
  browser with `FileReader` + JSZip; a `.p12` is read as a structure only
- **OTA generator** — builds the `itms-services://` link and the `manifest.plist`
  iOS needs
- **KlyxSign `source.json`** — the project-owned release feed; optional source-client compatibility is documented below
- **Tunnel install URI support** — requests inspection and foreground confirmation; not advertised as a validated install
- **Terminal setup endpoint** — [KlyxSign's read-only shell helper](https://raynmahbub.github.io/KlyxSign/terminal.html) checks tunnel reachability and prints HTTPS-only source/IPA handoffs; it never installs silently or handles credentials
- **QR hand-off** — move a feed or the OTA installer link to the phone without typing

### 🧱 Engineering

- **Hexagonal split** enforced by `Tools/klyx-arch-check.py` *and* by
  `KlyxSignTests` — `Features/` and `DesignSystem/` may import Foundation and
  SwiftUI only, and may name nothing from `Engines/`
- **Native and script tests** cover repository integrity, vault vectors, routing, pairing/tunnel readiness, Apple ID 2FA diagnostics, shell syntax and URL validation
- **Deterministic prepare pipeline** — `Tools/klyx-prepare.sh` is idempotent and
  leaves 0 dirty files from a clean clone
- **Brand artwork is generated** from geometry, with its own assertions — no alpha,
  full bleed, one connected glyph, contrast ≥ 3:1
- **Upstream untouched** — vendored notices and attribution preserved verbatim

---

## 🏗️ Architecture

Six host layers, one dependency arrow, enforced in two places:

```
Features/ · DesignSystem/    SwiftUI only — no engine symbol, no FileManager
        │                    Shared/Ports.swift — capability ports + DTO/state contracts
App/                         DependencyContainer · ScreenFactory · SafeModeGuard
Services/ · Storage/         adapters — the only layer touching engines & disk
Engines/                     vendored upstream, verbatim
```

**4 targets:** the app, the Live Activity extension, the test bundle, and
`KlyxSubstrate` — the hooking engine, embedded but never linked, because it
exports `MSHookFunction` for the *guest* process.

The five vendored screens reach `Features/` as `AnyView` through `ScreenFactory`.
That one type-erased seam keeps the arrow one-way while letting vendored screens
keep their own `@EnvironmentObject` design.

<details>
<summary><b>Why one module instead of frameworks?</b></summary>

<br>

SayoSign's `AppState` and LiveContainer's `DataManager` are plain internal types
with no module boundary; splitting them into frameworks would mean marking some
270 types `public`. One target, one `@main`, one bridging header — which is why the
excluded-file lists in `project.yml` are not optional.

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

### Optional source compatibility

| Compatible client | Add KlyxSign |
|:--|:--|
| **AltStore** | [`altstore://source?url=…`](altstore://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json) |
| **SideStore** | [`sidestore://source?url=…`](sidestore://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json) |
| **Feather** | [`feather://source/…`](feather://source/https://raynmahbub.github.io/KlyxSign/source.json) |
| **LiveContainer** | [`livecontainer://source?url=…`](livecontainer://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json) |
| **SideInstaller** | [`sideinstaller://source?url=…`](sideinstaller://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json) — optional documented handler |
| **BariStore (rootshell)** | Paste the KlyxSign HTTPS feed into its source manager; no documented `baristore://` handler |
| **AltDirect** | [Open the KlyxSign feed](https://altdirect.app/?url=https://raynmahbub.github.io/KlyxSign/source.json) |

The feed above is always KlyxSign's `source.json`. BariStore's current rootshell build uses a manually entered feed and its [official setup guide](https://barismd.github.io/BariStore/); rootshell and LocalDevVPN are optional external requirements for that workflow. Open Minis' frozen instructions are not the current BariStore path.

Copyable links are generated by `Tools/bootstrap.py`; `Tools/test-bootstrap.py` checks their encoding, including Feather's path-based handler:

```markdown
[Add KlyxSign to AltStore](altstore://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json)
[Add KlyxSign to SideStore](sidestore://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json)
[Add KlyxSign to Feather](feather://source/https://raynmahbub.github.io/KlyxSign/source.json)
[Add KlyxSign to LiveContainer](livecontainer://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json)
[Add KlyxSign to SideInstaller](sideinstaller://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json)
[Open the KlyxSign feed for BariStore](https://raynmahbub.github.io/KlyxSign/source.json)
[Import Existing Signing Credentials with KlyxSign](klyxsign://import-cert)
```

### First install and credential import

KlyxSign cannot sign or install itself. For a first install, use a signing route you already trust; that choice does not change KlyxSign's identity or its `source.json` feed. Source-client links above only add KlyxSign's catalog and are not claims of a device-validated KlyxSign install flow.

For certificate interoperability, if an external source offers a user-facing export, save an authorized matching `.p12` and `.mobileprovision` to Files and select them in KlyxSign. KlyxSign never reads another app's private container. The neutral `klyxsign://import-cert` route opens the same Files-based importer. Pairing-record import is optional. Apple certificate conflicts reuse a matching local key or present non-destructive options; revocation requires an explicit selection and warning.

### 🔌 Pairing-tunnel install (requires a compatible device)

The iPhone target builds the locked Rust transport; only the simulator uses unavailable stubs. A linked transport is **not** proof of a valid pairing record, reachable device, compatible signed IPA, install or launch. See the [device-validation checklist](docs/device-validation.md) and [pinned upstream ledger](docs/audit/upstreams.md) before treating any route as validated. Bootstrap KlyxSign with a separate supported signer. OTA prompts are not a fallback for profiles requiring paired installation.

### 🧰 The classic route

Sideload the unsigned IPA from [Releases](https://github.com/raynmahbub/KlyxSign/releases) with **AltStore**, **SideStore**, **ESign** or **Sideloadly**. Those tools may require a computer for their own first setup; afterward, KlyxSign performs its on-device work only while its own profile, identity and required transport remain usable.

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
- **macOS + Xcode 26.3, XcodeGen and rustup** only if you are building from source

---

## Build from source

```bash
git clone https://github.com/raynmahbub/KlyxSign.git
cd KlyxSign

./Tools/klyx-prepare.sh      # deterministic patch + asset pipeline (idempotent)
make prepare-device          # rustup on PATH; fetch locked iPhone Rust dependencies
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
python3 Tools/klyx-vault-vector.py   # .klyxbackup format vectors
python3 Tools/test-bootstrap.py      # every generated install link round-trips
python3 Tools/render-icon.py --check # icon: size, alpha, full bleed, contrast
```

---

## 📚 Documentation

| Guide | Covers |
|:--|:--|
| [Reference source library](docs/audit/source-feature-map.md) | Upstream projects grouped by feature responsibility, current evidence labels and investigation order |
| [Pinned upstream ledger](docs/audit/upstreams.md) | Immutable revisions, inspected files, licensing notes and reuse boundaries |
| [Device validation](docs/device-validation.md) | Physical-device run sheet, acceptance gates and evidence record template |
| 📘 [Getting started](docs/getting-started.md) | Bootstrapping the app, first certificate, first install, failure modes |
| 🧭 [Using KlyxSign](docs/usage.md) | All five tabs, the routing sheet, importing, automation, backup, storage layout |
| ⚖️ [Signing & routing limits](docs/signing-limits.md) | Why it cannot self-install, how routing decides, cleartext policy, Safe Mode's blind spot |
| 🎨 [Brand artwork](docs/design/README.md) | Where the brand lives, which files are generated, how the master reads at small sizes, and the iOS 26/27 icon appearances |
| 🔧 [Engines](Engines/README.md) | The vendored upstream projects, the full limitation list, and the app's own known gaps |
| 🗂️ [Repository layout](docs/architecture/layout.md) | Every directory and why it sits there |

---

## 🧑‍💻 Contributing

`Tools/klyx-prepare.sh` must leave a clean tree, and the gates above must pass.
Commit messages follow Conventional Commits. See
[CONTRIBUTING.md](CONTRIBUTING.md).

---

## 📄 License

**AGPL-3.0** — see [LICENSE](LICENSE) and [NOTICE](NOTICE).

KlyxSign embeds AGPL-3.0 and GPL-3.0 code, so any binary you distribute must ship
with the complete corresponding source. Upstream copies, attribution and license
headers are preserved verbatim under `Engines/`.

<div align="center">

<br>

**Made with ❤️ for people who just want to run their own apps.**

<sub>Not affiliated with Apple. Sideload responsibly.</sub>

</div>
