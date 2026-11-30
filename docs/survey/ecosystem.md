# Sideloading ecosystem survey (historical discovery notes)

**Historical discovery notes.** For current upstream ownership and investigation priorities, see the [reference source library](../audit/source-feature-map.md) and [pinned file ledger](../audit/upstreams.md). “Present” below is a historical comparison of roles, not a working integration, current host contract, license clearance or test result.

A working survey of the projects KlyxSign's brief listed: what each one is,
what it offers, and what KlyxSign did with the offer. Every entry is grounded
in the project's own README, fetched from the GitHub API on 2026-11-28 (the
raw fetches are scratch, not repo content). Verdicts:

- **merged** — a curated piece now ships in KlyxSign, adapted to the
  ports/adapters architecture (see [What we merged](#what-we-merged));
- **present** — KlyxSign already covers the capability in its own way;
- **vendored** — the code is already inside `Engines/` (see
  `Engines/README.md` for pins and deltas);
- **index** — a curated list, used as a map rather than a feature source;
- **out of scope** — different platform, different problem, or a capability
  that does not fit a signing/container app (e.g. jailbreak-only exploits).

## What we merged

Three capabilities, small and Foundation-only, each behind the existing port
discipline (`KlyxShared` DTOs in `Packages/KlyxShared/Sources/KlyxShared/Ports.swift`, `Services/` adapter, tests with fixture
bytes):

| Capability | From | Where it landed |
|---|---|---|
| **Look inside a `.mobileprovision`** — peel the CMS blob, summarise team / app id / entitlements / expiry, warn *before* signing when the embedded profile is expired | [murk-sus/IPALens](https://github.com/murk-sus/IPALens), [majd/ipatool](https://github.com/majd/ipatool) | `ProfileLensService` (`IPAInspecting` port), surfaced as `InstallPlan.provisioningNote` by `SmartInstallRouter` |
| **Look inside an IPA's Info.plist** — one shared metadata summary (bundle id, name, version, minimum OS, device families) instead of each caller re-parsing | [murk-sus/IPALens](https://github.com/murk-sus/IPALens), [asdfzxcvbn/pyzule-rw](https://github.com/asdfzxcvbn/pyzule-rw) | `IPAMetadataSummary` + `IPAInspecting`, bound in `DependencyContainer.lens` |
| **Source deep link** — `klyxsign://source?url=<https>` subscribes an AltStore-style source and opens Discover, the hand-off shape [StikDebug/altdirect](https://github.com/StikDebug/altdirect) launches with | [StikDebug/altdirect](https://github.com/StikDebug/altdirect) | `KlyxDeepLink` `source` route, with strict http(s) validation |

Tests: `KlyxSignTests/ProfileLensTests.swift` (fixtures, no device). The lens
is deliberately pure: if these tests ever need hardware, the port leaked.

## Signers (the Feather family)

| Project | Verdict | Notes |
|---|---|---|
| [khcrysalis/Feather](https://github.com/khcrysalis/Feather) (now `claration/Feather`) | present | The reference on-device signer for developer certificates: cert-pair import, signing, install, source repos. KlyxSign covers the same flow through `SigningEnginePort` + `CertificatePort` + `RepositoryCatalogPort`, with its own engines. |
| [TomerGamerTV/FeatherPlus](https://github.com/TomerGamerTV/FeatherPlus), [bendernina/FeatherPlus](https://github.com/bendernina/FeatherPlus) | present | Stock Feather re-releases. No distinct capability to merge. |
| [FrizzleM/FreeSign](https://github.com/FrizzleM/FreeSign) | present | "BreakFree's version of Feather". Same shape. |
| [mirazbakis/Odysseus](https://github.com/mirazbakis/Odysseus) | present | Feather + FreeSign based store/signer with a combined catalog. KlyxSign's `RepositoryCatalogService` + Discover tab cover the catalog role. |
| [faroukbmiled/RyukSign](https://github.com/faroukbmiled/RyukSign) | present | Feather fork adding a **Tweak Manager, file-transfer server, download manager, curated repos**. The file-transfer server is `LocalTransferService` (LAN uploader); tweak toggling is `ContainerRuntimePort.setTweaksEnabled`; downloads route through `DeviceTransportPort.downloadIPA`. |
| [gliddd4/MySignReincarnated](https://github.com/gliddd4/MySignReincarnated) | present | RyukSign re-release; same feature set. |
| [korboybeats/KorSign](https://github.com/korboybeats/KorSign) | present | RyukSign fork (itself Feather-derived). |
| [Nyasami/Ksign](https://github.com/Nyasami/Ksign) | present | "Feather + ESign had a child": Feather base with ESign-style UI. No capability KlyxSign lacks. |
| [8yy/BatSign](https://github.com/8yy/BatSign) | present | "An on-device signer that behaves like the App Store" — store-style presentation of the same signing flow. (`AdGanamey/BatSign` from the brief does not resolve.) |
| [Mesutcydev/ForgeSign-iOS](https://github.com/Mesutcydev/ForgeSign-iOS) | vendored | On-device signer wrapping **zsign** in SwiftUI. KlyxSign vendors the same API surface at `Engines/KlyxSandbox/ZSign` (Feather's modified copy) — uncompiled, with `KlyxSign/Services/KlyxSignerShim.m` implementing `ZSigner` on KlyxCoreC instead (see `Engines/README.md`). |
| [SternXD/SideSign](https://github.com/SternXD/SideSign) | out of scope | Swift package pinned to a personal SideStore fork; not a signer capability. |

## Stores, refresh and install

| Project | Verdict | Notes |
|---|---|---|
| [altstoreio/AltStore](https://github.com/altstoreio/AltStore) | present | The original: personal-certificate sideloading + periodic background refresh. KlyxSign's `BackgroundRenewalService` + `CertificatePort.refresh()` are the refresh story. |
| [SideStore/SideStore](https://github.com/SideStore/SideStore) | present | Compare its paired install and refresh operations. KlyxSign's PR #5 baseline linked stubs; the current tree compiles a first-party Swift transport into every device build. Neither upstream behavior nor a linked transport proves a physical install. |
| [NexSideloading/NexStore](https://github.com/NexSideloading/NexStore) | present | Feather-style store ("install and manage applications in a single app"). |
| [Lolendor/LBox](https://github.com/Lolendor/LBox) | present | Repository manager + downloader with LiveContainer integration. `RepositoryCatalogPort.apps(from:)` + the container bridge cover this. |
| [barismd/BariStore](https://github.com/barismd/BariStore) | present | Install/refresh/update sideloaded apps with a free Apple ID. |
| [Sami-Wali/ryP0](https://github.com/Sami-Wali/ryP0) | present | Discover, download, and auto-update supported iOS apps. `RepositoryCatalogPort.checkForUpdates()` + `UpdateReport` are the update half. |
| [lmsld/ipa-catalog](https://github.com/lmsld/ipa-catalog) | out of scope | Self-hosted *web* app publishing AltStore-compatible JSON. Useful as a source, not as app code. |
| [FrizzleM/SideInstaller](https://github.com/FrizzleM/SideInstaller), [NexSideloading/NexSideloader](https://github.com/NexSideloading/NexSideloader), [mirazbakis/AltLoad](https://github.com/mirazbakis/AltLoad) | present | Bootstrap installers ("install SideStore/LiveContainer from your iPhone"). KlyxSign's analogous tunnel route is compiled into every device build; whether it installs depends on the pairing record, LocalDevVPN and the device. |
| [username252510/Purple-Installer](https://github.com/username252510/Purple-Installer) | out of scope | A *web* tool that signs+installs Feather/Ksign with a certificate. The in-app flow supersedes it. |

## Guest execution and injection

| Project | Verdict | Notes |
|---|---|---|
| [LiveContainer/LiveContainer](https://github.com/LiveContainer/LiveContainer) | vendored | The guest-execution engine itself: `Engines/KlyxSandbox`, pinned and integrated via `ContainerRuntimeService`. |
| [Lessica/TrollFools](https://github.com/Lessica/TrollFools) | out of scope | In-place tweak injection with insert_dylib + ChOma, for **TrollStore** devices. KlyxSign injects tweaks the LiveContainer way (`setTweaksEnabled`), not by perma-sign. |
| [opa334/TrollStore](https://github.com/opa334/TrollStore), [opa334/ChOma](https://github.com/opa334/ChOma) | out of scope | Perma-sign via a CoreTrust bug (iOS ≤ 17.0, specific builds) and the Mach-O/CMS library written for it. Different security model than free-certificate signing; kept as reference only. |

## JIT and pairing

| Project | Verdict | Notes |
|---|---|---|
| [StikDebug/StikJIT](https://github.com/StikDebug/StikJIT) | present | JIT for another process over the device's RSD tunnel. KlyxSign's guest launches arm the debugger entitlement through `GuestLaunchGate`/the sandbox's JIT handling. |
| [StikDebug/StikPair](https://github.com/StikDebug/StikPair) | present | On-device pairing-file creation (iOS 27+). KlyxSign has pairing-file import/source UI, but the default build's tunnel calls are stubbed; no end-to-end pairing/install behavior is claimed. |
| [StikDebug/StikDebug](https://github.com/StikDebug/StikDebug) | present | The successor app combining the above. |
| [StikDebug/altdirect](https://github.com/StikDebug/altdirect) | **merged** | The `?url=` AltSource launch hand-off: now `klyxsign://source?url=`. |
| [illixion/Apparition](https://github.com/illixion/Apparition) | present | Keeps free-Apple-ID sideloads alive past 7 days + JIT, multi-platform (Vision/TV). The refresh + JIT roles map to `BackgroundRenewalService` + guest JIT. |

## Device stacks (protocols and plumbing)

| Project | Verdict | Notes |
|---|---|---|
| [libimobiledevice/libimobiledevice](https://github.com/libimobiledevice/libimobiledevice), [libplist](https://github.com/libimobiledevice/libplist), [libimobiledevice-glue](https://github.com/libimobiledevice/libimobiledevice-glue), [usbmuxd](https://github.com/libimobiledevice/usbmuxd) | vendored/underneath | The classic C stack for lockdown/usbmux protocols. KlyxSign's `DeviceTransportPort` is a LAN uploader; `DeviceInstallPort` is a separate tunnel adapter whose default build is explicitly unavailable. |
| [doronz88/pymobiledevice3](https://github.com/doronz88/pymobiledevice3) | out of scope | Python device tooling. Reference for protocol behaviour; wrong runtime for an iOS app. |
| [ios-control/ios-deploy](https://github.com/ios-control/ios-deploy) | out of scope | macOS command-line install/debug (pre-iOS 17). |
| [NyaMisty/AltServer-Linux](https://github.com/NyaMisty/AltServer-Linux) | out of scope | AltServer CLI for Linux hosts. |
| [StikDebug-related `idevice`](https://github.com/jkcoxson/idevice) (via StikPair README) | reference | Protocol reference for tunnel pairing. KlyxSign does not vendor or link it: the transport is first-party Swift in `KlyxSign/Services/DeviceTransport`. |

## Signing engines and binary tools

| Project | Verdict | Notes |
|---|---|---|
| [zhlynn/zsign](https://github.com/zhlynn/zsign) | vendored | Cross-platform re-signing + dylib injection. Feather's modified copy ships at `Engines/KlyxSandbox/ZSign`; `SigningEngineService` is the only place that picks an engine. |
| [ProcursusTeam/ldid](https://github.com/ProcursusTeam/ldid) | out of scope | The classic codesign CLI (OpenSSL 3 fork of saurik's). KlyxSign signs through the C core (`KlyxCoreC`), not by invoking ldid. |
| [DanTheMan827/ios-app-signer](https://github.com/DanTheMan827/ios-app-signer) | out of scope | macOS GUI re-signer (ipa/deb/app/xcarchive). The on-device flow supersedes it for this app. |
| [xtool-org/xtool](https://github.com/xtool-org/xtool) | out of scope | Cross-platform Xcode replacement (build/deploy from Linux/Windows/macOS). A build tool, not an app feature. |
| [indygreg/apple-platform-rs](https://github.com/indygreg/apple-platform-rs) | out of scope | Rust crates for Apple platforms. Library material for other tools. |
| [murk-sus/SayoSign](https://github.com/murk-sus/SayoSign) | vendored | KlyxSign's second engine family, in part: `Engines/KlyxCoreC` (C signing core), `KlyxHook` (tweak hooking), `Engines/KlyxSignerUI` (signer UI). Its pairing crate is not vendored: `sayoidev.h` is implemented in Swift instead. Pinned in `Engines/README.md`. |

## IPA tooling

| Project | Verdict | Notes |
|---|---|---|
| [murk-sus/IPALens](https://github.com/murk-sus/IPALens) | **merged** | "Look inside any IPA, jailbreak tweak, provisioning profile or .p12". The IPA + profile lenses are now `ProfileLensService`; the .p12 role stays with `CertificatePort`. |
| [eripum9/IPALens-Plugins](https://github.com/eripum9/IPALens-Plugins) | out of scope | Platform packs for IPALens's own plugin catalog. |
| [majd/ipatool](https://github.com/majd/ipatool) | **merged** (inspection half) | App Store acquisition CLI; its artifact-inspection habits informed the shared `IPAMetadataSummary`. The store-purchase half is out of scope. |
| [asdfzxcvbn/pyzule-rw](https://github.com/asdfzxcvbn/pyzule-rw) | **merged** (inspection half) | IPA modification toolkit (rename, inject, strip). Inspection feeds the lens; *modification* of third-party IPAs is out of scope for this app. |

## Curated lists (used as maps)

| Project | Verdict | Notes |
|---|---|---|
| [lgg/awesome-ios-sideloading](https://github.com/lgg/awesome-ios-sideloading) | index | The ecosystem map — installers, signing utilities, JIT, pairing, sources. |
| [victordedomenico/awesome-altstore](https://github.com/victordedomenico/awesome-altstore) | index | AltStore/SideStore JSON sources. Feeds Discover, not code. |

## Not found

Fetched from the brief but not resolvable at the stated names (2026-11-28):
`altstoreio/AltServer`, `altstoreio/AltSign`, `clareation/Impactor`,
`clareation/idevicekit`, `altic-dev/ipatool-rs`, `AdGanamey/BatSign`. The
brief's "clareation/feather" resolved via `khcrysalis/Feather` (repo moved).
AltSign/AltServer remain the *provenance* of the certificate-refresh model
AltStore runs, which KlyxSign re-implements behind `CertificatePort`.
