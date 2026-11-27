# KlyxSign

An on-device iOS app signer and guest-app sandbox, built on vendored upstream engines.

`com.klyxsign.app` · `klyxsign://` · iOS 15.0+

## Status: buildable scaffold, not a finished app

The project layer is complete and internally consistent: `xcodegen generate` produces one app
target, `KlyxSubstrate.framework`, and a test bundle. Everything is wired to real API surface
in `Engines/`, and the build-breaking defects found in the vendored code are patched by
`Tools/klyx-prepare.sh`.

Two things are deliberately **not** finished, and both are surfaced in the UI rather than
faked:

1. **The install button does not sign yet.** `SmartInstallRouter` really unzips and inspects
   the IPA and picks a mode; `InstallRoutingSheet` says plainly that the signing run is not
   connected to it.
2. **`Pairing.swift` needs a prebuilt `libsayoidev.a`.** `Engines/KlyxIdev` is a Rust
   staticlib whose dependency is fetched by git, so Xcode cannot build it offline. Until that
   archive exists, the link step fails — see "Known gaps".

## Layout

```
Engines/            vendored upstream source, pinned — see Engines/README.md
  KlyxSandbox/      LiveContainer: guest execution, Mach-O loading, tweak injection
  KlyxCoreC/        pure-C signer: Mach-O, CMS, PKCS#12, ZIP64, OCSP, SRP-6a
  KlyxHook/         SayoHook → built as KlyxSubstrate.framework
  KlyxSignerUI/     SwiftUI signer: Apple ID, .p12 manager, repo browser, HTTPS installer
  KlyxIdev/         Rust pairing crate (needs a prebuilt .a)
KlyxSign/           the host app
  App/              entry point, root tabs, scene bridge, compat shims
  Services/         install router, certificate sync, background renewal, local transfer
  Features/         Containers, Discover, Library, Certificates, Settings
  Shared/           app identity, paths, deep links, bridging header
Config/             Info.plist, entitlements
Tests/              repository-integrity tests
Tools/              klyx-prepare.sh (vendored-tree patches)
docs/               GitHub Pages portal
```

## Building

```bash
brew install xcodegen swiftlint
./Tools/klyx-prepare.sh      # required; idempotent
xcodegen generate
open KlyxSign.xcodeproj
```

`Tools/klyx-prepare.sh` applies three patches to `Engines/` that upstream requires but does
not contain — see `CONTRIBUTING.md` for what and why. CI runs it twice and fails on a dirty
tree, so the prepared state is committed.

The C core builds standalone on any POSIX host:

```bash
cd Engines/KlyxCoreC
cc -O2 -D_GNU_SOURCE -Iinclude -Isrc -c src/*.c    # needs zlib headers
```

## How the pieces connect

| Concern | Where |
|---|---|
| Single `@main` | `KlyxSign/App/KlyxSignApp.swift`; the two vendored `@main`s are excluded in `project.yml` |
| Five tabs | `KlyxWorkspace` owns selection, so neither vendored view fights for it |
| Install routing | `SmartInstallRouter` — container by default, SpringBoard when push or extensions are detected |
| Certificate mirror | `CertificateSyncService` writes the keys `LCUtils.m` reads; not a keychain import (see its header) |
| Renewal | `BackgroundRenewalService`, `com.klyxsign.renewal`, best-effort by iOS design |
| File transfer | `LocalTransferService` on `http://klyxsign.local:8080`, token-gated, plain HTTP |
| Signing without OpenSSL | `KlyxSign/Services/KlyxSignerShim.m` implements `ZSigner` over `KlyxCoreC` |
| Hooking | `KlyxSubstrate.framework` embedded, never linked |

## Known gaps

- **No `libsayoidev.a`.** Build it with a Rust toolchain
  (`cargo build --release --target aarch64-apple-ios` in `Engines/KlyxIdev`), place the archive
  under `Engines/KlyxIdev/lib/`, and add `-lsayoidev` plus `LIBRARY_SEARCH_PATHS` in
  `project.yml`. Until then the link fails on `sayo_idev_*`.
- **Signing is not wired to the install sheet.** The engine path exists (`ZSigner` shim →
  `sayo_sign_app`); the UI stops short of calling it and says so.
- **Multitasking is not embedded.** `LCAppListView` is embedded, not LiveContainer's
  `LCTabView`, which needs a `SceneDelegate` and its own tab bar. The scene-activation
  swizzle is intentionally omitted — it recurses without the exchange in the excluded
  `AppDelegate.swift`.
- **The unsigned IPA needs an external signer for the first install.** That is inherent, not a
  defect: this app signs other apps, so it cannot sign itself into existence.

## Licensing — read this before shipping

`Engines/KlyxSandbox` is **AGPL-3.0**; `KlyxCoreC`, `KlyxHook`, `KlyxSignerUI` and `KlyxIdev`
are **GPL-3.0**. A distributed binary is a combined work and must ship under
GPL-3.0-compatible terms with complete corresponding source. AGPL §13 adds a network-use
source offer, and App Store terms are generally incompatible with both. Details and the exact
upstream revisions are in `Engines/README.md`.
