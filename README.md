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
[**🧩 Add as a Source**](#-add-as-a-source) &nbsp;·&nbsp;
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
  <a href="#-add-as-a-source">
    <img src="https://img.shields.io/badge/Add%20as%20a-Source-14141a?style=for-the-badge&logo=rss&logoColor=f43f5e" alt="Add as a Source" height="52">
  </a>
</p>

<p align="center">
  <a href="https://github.com/raynmahbub/KlyxSign/releases/latest"><strong>⬇︎ Download the latest .ipa</strong></a>
  &nbsp;·&nbsp;
  <a href="https://raynmahbub.github.io/KlyxSign/"><strong>🌐 Web portal</strong></a>
  &nbsp;·&nbsp;
  <a href="#-add-as-a-source"><strong>🧩 Add as a Source</strong></a>
</p>

<sub>The IPA is **unsigned on purpose** — a signed copy would be bound to someone
else's certificate and die with it. You sign it once with your own identity; see
[Bootstrap](#-bootstrap--get-klyxsign-onto-the-phone).</sub>

---

## ✨ What it is

KlyxSign combines SayoSign's IPA signer and LiveContainer's guest runtime in an iOS host. The host uses ports for routing, storage and device delivery; some vendored screens call the engines directly. The [reference source library](docs/audit/source-feature-map.md) maps upstream projects to KlyxSign capabilities; the [device-validation checklist](docs/device-validation.md) separates implementation claims from physical-device evidence.

---

## 🚀 Features

### 🧭 Smart routing

Import an IPA with **Containers → +** or open it from Files. The sheet identifies the app and recommends guest registration or a Home Screen install. A `remote-notification` background mode or bundled extension suggests that the app needs an installed identity. This is a heuristic, not a compatibility guarantee. The routed signer currently refuses extension/Watch targets: they need separate provisioning. Registering a guest is not a successful launch.

### 🔏 Signing identities and profiles

- **Imported identity:** select a `.p12`, its password and a matching `.mobileprovision`. Import alone doesn't establish trust, entitlements or duration.
- **Apple account:** interactive enrollment creates a certificate/key and requests a profile for the target app. Free and paid profiles have different restrictions; check the actual dates and device list.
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
- **Device transport** — device builds require the Rust library; pairing, reachability and actual delivery still require a compatible phone

### 📺 Live Activities

Download, signing and renewal progress on the **Lock Screen** and **Dynamic
Island** (iOS 16.1+). Isolated in its own extension target under
`Platform/`, with an enforced import allowlist.

### 🌐 Repository feed

Publish and consume AltStore-format source feeds, so an installed KlyxSign can pick
up new guest-app builds without handling IPAs by hand.

### 🖥️ Web portal — [`docs/site/`](docs/site/)

Static, offline, and it uploads nothing:

- **Inspector** — parses `.ipa`, `.p12` and `.mobileprovision` entirely in the
  browser with `FileReader` + JSZip; a `.p12` is read as a structure only
- **OTA generator** — builds the `itms-services://` link and the `manifest.plist`
  iOS needs
- **One-tap sources** — AltStore, SideStore, LiveContainer
- **Tunnel install URI support** — requests inspection and foreground confirmation; not advertised as a validated install
- **QR hand-off** — move a feed or the OTA installer link to the phone without typing

### 🧱 Engineering

- **Hexagonal split** enforced by `Tools/klyx-arch-check.py` *and* by
  `KlyxSignTests` — `Features/` and `DesignSystem/` may import Foundation and
  SwiftUI only, and may name nothing from `Engines/`
- **85 unit tests** across repository integrity, the vault format, and routing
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
        │                    Shared/Ports.swift — 9 protocols + DTOs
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

## 🧩 Add as a Source

KlyxSign publishes a repository feed, so AltStore, SideStore, Feather and
LiveContainer pick up new builds without downloading each IPA by hand.

<p align="center">
  <img src="docs/site/assets/logo.png" width="84" alt="KlyxSign logo">
  <br>
  <strong>KlyxSign</strong>
  <br>
  <sub><code>https://raynmahbub.github.io/KlyxSign/source.json</code></sub>
</p>

Pick your sideloader — one tap adds the feed:

| Sideloader | One tap |
|:--|:--|
| **AltStore** | [`altstore://source?url=…`](altstore://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json) |
| **SideStore** | [`sidestore://source?url=…`](sidestore://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json) |
| **Feather** | [`feather://source/…`](feather://source/https://raynmahbub.github.io/KlyxSign/source.json) |
| **LiveContainer** | [`livecontainer://source?url=…`](livecontainer://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json) |
| **Not sure? Use AltDirect** | [`altdirect.app/?url=…`](https://altdirect.app/?url=https://raynmahbub.github.io/KlyxSign/source.json) |

**AltDirect** is the catch-all: it is a redirector that shows a button for every
sideloader you have installed, so you do not have to know in advance which one you
will use — or add the feed by hand on a machine without any of them.

### Copyable markup

These snippets render the logo and add the feed, for a README, a page, or a chat
message. The `<feed>` in each one is percent-encoded exactly once:

```markdown
[![Add to AltStore](https://img.shields.io/badge/AltStore-add%20source-f43f5e?logo=apple&logoColor=white)](altstore://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json)

[![Add to SideStore](https://img.shields.io/badge/SideStore-add%20source-f43f5e)](sidestore://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json)

[![Add to Feather](https://img.shields.io/badge/Feather-add%20source-f43f5e)](feather://source/https://raynmahbub.github.io/KlyxSign/source.json)

[![Add to LiveContainer](https://img.shields.io/badge/LiveContainer-add%20source-f43f5e)](livecontainer://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json)

[![Add via AltDirect](https://img.shields.io/badge/AltDirect-add%20source-14141a)](https://altdirect.app/?url=https://raynmahbub.github.io/KlyxSign/source.json)
```

The same thing as HTML, if the target page does not render Markdown:

```html
<a href="altstore://source?url=https%3A%2F%2Fraynmahbub.github.io%2FKlyxSign%2Fsource.json">
  <img src="docs/site/assets/logo.png" width="20" alt=""> Add KlyxSign to AltStore
</a>
```

Scheme handlers only exist on a device with that app installed. From a desktop
browser, paste the feed URL into the app's own *add source* field instead.

Every link above comes from `Tools/bootstrap.py`, and `Tools/test-bootstrap.py`
proves the encoding round-trips — including that Feather takes the feed in the path
rather than in a `?url=` parameter, which is a different shape and silently fails if
you encode it like the others.

---

## ⚡ Bootstrap — get KlyxSign onto the phone

KlyxSign needs a separately signed and installed host before its own routes can run; a self-installing app would have to be trusted
before it was trusted. This is architectural, not a missing feature — see
[signing limits](docs/signing-limits.md#why-klyxsign-cannot-install-itself) for the
full argument.

### 🔌 Pairing-tunnel install (requires a compatible device)

The iPhone target now builds the locked Rust transport; only the simulator uses
unavailable stubs. A linked transport is **not** proof of a valid pairing record,
reachable device, compatible signed IPA, install or launch. See the [device-validation
checklist](docs/device-validation.md) and [pinned upstream ledger](docs/audit/upstreams.md)
before treating any route as validated. Bootstrap KlyxSign with a separate supported
signer. OTA prompts are not a fallback for profiles requiring paired installation.

### 🧰 The classic route

Sideload the unsigned IPA from [Releases](https://github.com/raynmahbub/KlyxSign/releases)
with **AltStore**, **SideStore**, **ESign** or **Sideloadly** — one time. Those
tools need a computer for their own first setup; after that, KlyxSign does the
on-device work only while its own profile, identity and required transport remain usable.

Either way, finish with:

1. **Add an identity** in *Certificates*. Select the matching certificate/profile or complete Apple-account setup. A successful guest mirror sync isn't profile validation.
2. **Inspect an owned IPA** from *Containers → +* or Files. Confirm the route. A tunnel report or OTA prompt is not proof of launch; follow the [device checklist](docs/device-validation.md).

A signed copy is never shipped on purpose: it would be tied to someone else's
certificate and die with it.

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
