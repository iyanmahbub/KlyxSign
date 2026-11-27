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
  Resources/        the app's single asset catalog + Brand/ (icon source art)
  Services/         install router, certificate sync, background renewal, local transfer
  Features/         Containers, Discover, Library, Certificates, Settings
  Shared/           app identity, paths, deep links, bridging header
Config/             Info.plist, entitlements
KlyxSignTests/      repository-integrity + architecture tests
Tools/              klyx-prepare.sh (vendored-tree patches) + klyx-rebrand.py (brand pass)
docs/               GitHub Pages portal
NOTICE              upstream attribution and pinned revisions — keep it
```

## Building

```bash
brew install xcodegen swiftlint
./Tools/klyx-prepare.sh      # required; idempotent, also runs the brand pass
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
- **Signing is wired but gated on a certificate, not a profile.** The install sheet now
  calls `SigningEngineService.sign(ipa:)`, which unlocks the mirrored `.p12` through
  `+[ZSigner checkCert:pass:completionHandler:]` and refuses with the engine's own reason
  when there is none. Two limits remain: the shim passes `NULL` for the
  `.mobileprovision` on purpose (so the app keeps its own entitlements) and there is no
  profile picker; and the `.p12` must have been mirrored into the app-group suite by
  `CertificateSyncService` first.
- **`SafeModeGuard` cannot see a guest crash.** The heartbeat fires when KlyxSign's
  hand-off to the guest returns, so it catches "the launch threw" and "KlyxSign died
  mid-launch", and it always honours the manual switch. It cannot detect "the guest
  started and then crashed on its own" — that needs a probe inside the guest process,
  which the vendored substrate does not provide.
- **Multitasking is not embedded.** `LCAppListView` is embedded, not LiveContainer's
  `LCTabView`, which needs a `SceneDelegate` and its own tab bar. The scene-activation
  swizzle is intentionally omitted — it recurses without the exchange in the excluded
  `AppDelegate.swift`.
- **The unsigned IPA needs an external signer for the first install.** That is inherent, not a
  defect: this app signs other apps, so it cannot sign itself into existence.
- **The default manifest service is upstream's Cloudflare Worker.** With
  `Settings → Installing → Manifest service` left at its default, every install's manifest is
  fetched from `sayosign.afk9659-0de.workers.dev`, a third-party service this project does not
  operate. Clear the field to use the on-device HTTPS installer, or point it at your own
  worker. Nothing is renamed there, because renaming someone else's hostname would just break
  DNS.
- **`CydiaSubstrate.framework` is not bundled.** `AppState.swift:494` looks for it in
  `Bundle.main.privateFrameworksURL` to inject into a guest app; that path is
  `KlyxSign.app/Frameworks`, which XcodeGen cannot populate from a resource folder, so the
  check fails and the guest runs with no injected hook framework. `KlyxSubstrate.framework`
  is embedded there instead. Wiring guest tweak injection through it is the next step.
- **XcodeGen cannot exclude files from a folder reference.** It computes `excludes` and then
  ignores them for `type: folder` (verified in `SourceGenerator.swift`), so every resource
  here is a `type: group`. `RepositoryIntegrityTests.testNoFolderReferenceCarriesExcludes`
  guards this, because the failure mode is a binary silently shipping.
- **Nothing has been compiled.** No macOS toolchain was available while this was written, so
  the SwiftLint `--strict` audit and a real `xcodebuild` are still outstanding. What *is*
  verified: YAML/plist/JSON parse, every header and source path exists, the 105-check
  structural sweep passes, `Engines/` + the asset catalog re-derive byte-for-byte from a
  clean checkout, `Tools/klyx-arch-check.py` passes and was negative-tested against six
  planted violations, and the `.klyxbackup` format round-trips under an independent Python
  implementation (`Tools/klyx-vault-vector.py`, 7/7).
- **The deployment floor is 16.0, not 15.0.** `NavigationStack`, `ContentUnavailableView`,
  `LabeledContent` and `ShareLink` are types, so they cannot be `#available`-guarded the way
  the vendored code guards its own newer APIs. Dropping back to 15.0 means replacing those
  four in this repo's own files; it is a product decision, not a one-line change.
- **The Live Activity extension has never been built.** `Platform/KlyxSignLiveActivity/` is a
  WidgetKit extension target with its own bundle id and the shared app group. It compiles
  `KlyxJobAttributes.swift` in both targets (ActivityKit requires the identical declaration
  on both sides); nothing has validated the embedding or the ActivityKit calls on a device.

## Licensing — read this before shipping

`Engines/KlyxSandbox` is **AGPL-3.0**; `KlyxCoreC`, `KlyxHook`, `KlyxSignerUI` and `KlyxIdev`
are **GPL-3.0**. A distributed binary is a combined work and must ship under
GPL-3.0-compatible terms with complete corresponding source. AGPL §13 adds a network-use
source offer, and App Store terms are generally incompatible with both. Details and the exact
upstream revisions are in `Engines/README.md`; the attribution summary is `NOTICE`.


## Branding, and where the line is

KlyxSign is a rebrand of LiveContainer (AGPL-3.0) and SayoSign (GPL-3.0). The rename
covers what a user sees and the identifiers that must agree with it. It deliberately does
**not** cover attribution:

| Renamed | Left alone |
| --- | --- |
| `CFBundleDisplayName`, `CFBundleName` (incl. 39 localised `InfoPlist.strings`) | copyright headers and `LICENSE` files in `Engines/` |
| `Localizable.xcstrings` **values**, and the signer's `Localizable.strings` keys *and* values | the `lc.*` catalogue **keys** — 339 strings resolve through them |
| Swift string literals in `Engines/KlyxSignerUI/Sources` | upstream URLs (`github.com/LiveContainer/…`, `murk-sus/SayoSign`), so credits stay clickable |
| keychain service (with migration), key tags, profile identifiers, one preference key | C symbols, ObjC class names, file names, on-disk directory names |
| the app icon and launch mark | the `livecontainer-launch` URL **host** — an internal routing token |
| | the default manifest service, which is upstream's Cloudflare Worker |

`NOTICE` records the provenance and every change. Removing the notices or the attribution
would make this repository undistributable, so neither the scripts nor CI will do it.

All of it is scripted (`Tools/klyx-rebrand.py`, called by `klyx-prepare.sh`) because
`Engines/` is vendored verbatim. CI restores `Engines/`, re-runs the script, and fails if the
result differs from the committed tree — so a hand edit cannot survive unnoticed.


## Architecture

`KlyxSign/` is layered one way only:

```
Features/  DesignSystem/     presentation; Foundation + SwiftUI, nothing else
        |  (Shared/Ports.swift: DTOs + 9 protocols)
App/                         composition root: DependencyContainer, ScreenFactory, SafeModeGuard
Services/  Storage/          adapters that touch engines, files, keychain, network
Engines/                     vendored upstream trees, untouched
```

Features may not import an engine header, name an engine symbol, or touch `FileManager`,
`UserDefaults` or the keychain. Both the XCTest suite and `Tools/klyx-arch-check.py`
enforce it; the script also runs where there is no Xcode:

```
python3 Tools/klyx-arch-check.py
```

`Platform/KlyxSignLiveActivity/` is a WidgetKit extension (own bundle id, shares the app
group) that shows signing and renewal progress on the Lock Screen and Dynamic Island.
