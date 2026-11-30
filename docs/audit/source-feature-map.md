# KlyxSign reference source library and feature ownership map

**Purpose.** This is the index for deciding which upstreams to inspect for each KlyxSign capability. It is an investigation map, not a dependency list, endorsement, security review, compatibility promise, or claim that an upstream feature works in KlyxSign. Current product behavior and limits are described in the README, [security notes](../security.md), [signing limits](../signing-limits.md), and [device-validation checklist](../device-validation.md). Exact pinned files, revisions, licensing notes and reuse boundaries live in the [upstream inspection ledger](upstreams.md); the [ecosystem survey](../survey/ecosystem.md) records broader discovery leads.

**Evidence labels.** **Pinned** means the ledger identifies an immutable revision and inspected paths; it does not mean every listed capability was exhaustively audited or executed. **Existing** means KlyxSign code is the primary implementation to inspect. **Lead** means a project/name is worth resolving or reviewing, but is not yet a verified upstream implementation in this audit. A repository name alone is never enough to establish provenance. Do not copy code, assets, certificates, feeds, or binaries without reviewing actual licenses, dependencies and security boundaries.

## 1. Core signers, signing engines and app management

| Reference | Investigate for | KlyxSign relationship / evidence |
|---|---|---|
| [Feather](https://github.com/claration/Feather) | On-device signing flow; imported certificate/profile pairing; IPA handling; source and app-library UX; per-app options; nested bundle order and compatibility | **Pinned.** Strong comparative reference, not a second engine. See `upstreams.md` for pinned revision and signing/storage paths. |
| [KorSign](https://github.com/korboybeats/KorSign) | Signing task/error UX, upload workspace, IPA handling and failure tests | **Pinned.** Compare implementation and tests; do not treat fork ancestry as independent verification. |
| [Odysseus](https://github.com/mirazbakis/Odysseus) | Feather-derived signing-pipeline differences and app management | **Pinned.** Compare delta only; not an independent signing engine. |
| [FreeSign](https://github.com/FrizzleM/FreeSign) | Feather-derived workflow, permission/removal semantics | **Pinned.** Lineage comparison, not a second correctness oracle. |
| [NexStore](https://github.com/NexSideloading/NexStore) | Source models, store presentation and signing UX | **Pinned.** Model/UI reference; avoid duplicating catalog or signing engines. |
| [SayoSign](https://github.com/murk-sus/SayoSign) | Current signing API, C API boundaries, signing operation and build contract | **Pinned and current engine family.** Audit the checked-in pin and local deltas; do not silently replace it. |
| [zsign](https://github.com/zhlynn/zsign) | Bundle traversal, Mach-O signing and external output comparisons | **Pinned, comparison only.** KlyxSign's routed host path uses SayoSign/KlyxCoreC; vendored ZSign is not automatically an active route. |
| [SignTools](https://github.com/SignTools/SignTools) | Signing-workflow separation, profile/identity data modeling | **Pinned.** Server credential layout is not an iOS storage design. |
| BatSign, ForgeSign, Wax, Ksign, RyukSign, MySignReincarnated, VexSign, FlareStore, EnSign and SignOs | Alternative signer UI, source/download integration, identity options, cloning or scheduling claims | **Leads.** Resolve the intended canonical repository and inspect its current tree/license before attributing features. Names/forks are ambiguous; no capability is accepted from marketing copy alone. |
| FeatherPlus, BatSign forks/derivatives | Identify genuinely distinct code or workflow changes versus re-releases/forks | **Leads.** Find the exact repository and compare ancestry before treating as a separate source. |
| Apparition | Experimental signing, installation or refresh architecture | **Lead.** Verify intended repository, current status, supported platforms and implementation before use. |
| MultiStore | Account-to-app association, multi-identity refresh and lifecycle | **Lead.** Verify exact upstream and distinguish advertised support from implemented workflow. |

## 2. Apple-account signing, provisioning and refresh

| Reference | Investigate for | KlyxSign relationship / evidence |
|---|---|---|
| [AltSign](https://github.com/rileytestut/AltSign) | Provisioning profile representation, certificate/profile matching, signer API and nested signing | **Pinned.** Study data/operation contracts; dependencies and Objective-C++ implementation make it non-drop-in. |
| [AltStore](https://github.com/altstoreio/AltStore) | Apple-account lifecycle, profile fetch/re-sign operations, app association, source/update models, refresh intent and widget read model | **Pinned.** Desktop AltServer is a separate component. |
| [SideStore](https://github.com/SideStore/SideStore) | Device-side account/refresh lifecycle, certificate validation, pairing records, install and backup operations | **Pinned.** Compare bounded operations; do not import its schema or secondary signer as a unit. |
| [BariStore](https://github.com/barismd/BariStore) | Supported host handoff, account prerequisite, installation/refresh stages, diagnostics and recovery | **Pinned host interoperability reference.** Not a native Swift API or authority to run a host in KlyxSign. |
| [AltLoad](https://github.com/mirazbakis/AltLoad) | Supported setup/source UX and interoperability | **Pinned, constrained.** Its terms and supported handoff boundary are recorded in the ledger. |
| AltServer (macOS/Windows/Linux variants) | Desktop account/signing service, refresh coordination and device-host communication | **Lead unless a specific canonical repository/revision is cited.** Keep host-side behavior distinct from on-device signing. |
| AnisetteKit | Authentication protocol boundaries and integration points | **Lead.** Verify exact upstream, supported interface, credential handling and Apple-service constraints. Do not infer that the framework grants an account workflow. |
| Apple BackgroundTasks / UserNotifications | Best-effort scheduling limits, task expiration/cancellation, user-visible reminders | Platform references; use current Apple documentation and validate on supported OS versions. Scheduling is not guaranteed refresh. |

**KlyxSign ownership:** identity lifecycle, Keychain-backed secrets, imported P12/profile validation, account enrollment, profile selection, certificate/profile/app expiry, account association, refresh diagnostics and user recovery are KlyxSign responsibilities. Signing with a free account is subject to Apple's current limits and actual issued profile; do not promise fixed durations, capacity, slots or successful refresh. See audit areas A, J and O.

## 3. IPA acquisition, archive inspection and binary processing

| Reference | Investigate for | KlyxSign relationship / evidence |
|---|---|---|
| [ipatool](https://github.com/majd/ipatool) | Package metadata and robust download/resume semantics | **Pinned.** Acquisition examples are not authorization to implement Store purchasing or account scraping. |
| [IPALens](https://github.com/murk-sus/IPALens) and [IPALens-Plugins](https://github.com/eripum9/IPALens-Plugins) | Plist/Mach-O inspection, architecture diagnostics, modular inspection/catalog formats | **Pinned.** Inspection is diagnostic, not publisher trust; do not execute arbitrary third-party plugins. |
| [AppInspect](https://github.com/iCrazeiOS/AppInspect) | Bundle selection, architecture and scan-scope test cases | **Pinned.** License status and fixtures are noted in ledger; author original tests rather than copying unlicensed code. |
| [DLiPA](https://github.com/AhmedBafkir/DLiPA) | Authorized acquisition claims and version selection | **Pinned at a README-only inspection.** No inspectable acquisition implementation was established at that revision. |
| SayoSign / KlyxCoreC | Existing signing engine, bundle walk, profile and output contracts | **Pinned/current.** Verify active host route and local changes. |
| Apple Archive / ZIP, plist and Mach-O parsing libraries | ZIP structure, binary/XML plist parsing, executable slice and code-signature inspection | Select actual library/API after dependency and license review; avoid adding a duplicate parser without a shared contract. |
| KlyxSign `ArchiveSafetyValidator`, `ProfileLensService`, `RoutedArchive` | Import limits, path safety, metadata, staging and output verification | **Existing.** These are current responsibilities, not external projects; see [security notes](../security.md) and the [pinned upstream ledger](upstreams.md). |

**Feature scope:** import and validate archive; bounded safe extraction; locate exactly one app payload; parse `Info.plist`; identify bundle/version/minimum OS/device family; inspect Mach-O architecture/encryption and nested frameworks/extensions/watch apps; report profile/entitlement compatibility; stage and clean temporary files; verify repacked output and preserve required resources. Metadata/profile parsing is not CMS trust, and structural output checks are not proof of OS acceptance.

## 4. Device connectivity, pairing and installation

| Reference | Investigate for | KlyxSign relationship / evidence |
|---|---|---|
| KlyxSign `Services/DeviceTransport` (Swift) | Pairing record, tunnel framing, service handshake, AFC and installation proxy implementation | **Current transport, first-party.** `sayoidev.h` is the only ABI; the Swift bridge defines all six symbols on every SDK and reports itself unavailable in the simulator. Validate live hardware behavior; nothing here proves an install. |
| [jkcoxson/idevice](https://github.com/jkcoxson/idevice) | Protocol shapes for the pairing record, service handshake, AFC and installation proxy | **Reference only.** No crate is vendored, linked or distributed. |
| [libimobiledevice](https://github.com/libimobiledevice/libimobiledevice) / [ideviceinstaller](https://github.com/libimobiledevice/ideviceinstaller) | Protocol and installation-proxy contracts; progress/state semantics | **Pinned reference.** Desktop C/CLI tooling is not automatically an iOS app dependency. |
| [pymobiledevice3](https://github.com/doronz88/pymobiledevice3) | Protocol behavior and progress test oracle | **Pinned reference.** Python runtime is not for inclusion. |
| [go-ios](https://github.com/danielpaulus/go-ios) | Upload vs install phases and service prerequisites | **Pinned reference.** Go runtime is not for inclusion. |
| [ios-deploy](https://github.com/ios-control/ios-deploy) | Host-side install diagnostics and tests | **Pinned reference.** Do not infer a universal supported iOS install API. |
| [idevicekit](https://github.com/claration/idevicekit) | Swift installation-proxy API and progress callbacks | **Pinned reference.** Compare before adding another FFI stack. |
| [StikDebug](https://github.com/StikDebug/StikDebug) | Pairing record handling and documented device workflow | **Pinned, narrow comparison.** No privileged/debug execution integration. |
| SideInstaller, iLoader, Impactor, Sideloader, Splice | Supported setup, pairing, handoff and host/device boundary | SideInstaller/iLoader/Sideloader/Splice are represented in the pinned ledger or survey; Impactor is unresolved there. Verify exact repository/license for any new audit. |

**KlyxSign ownership:** compatible-device discovery, pairing-state validation, reachability, capability checks, install progress/cancel semantics, retry, post-install reconciliation, multi-device state and clear failure diagnostics. A pairing file or successful upload is not an install receipt. Physical-device validation remains a distinct release gate; see the [device-validation checklist](../device-validation.md).

## 5. Guest runtime, app lifecycle, cloning and recovery

| Reference | Investigate for | KlyxSign relationship / evidence |
|---|---|---|
| [LiveContainer](https://github.com/LiveContainer/LiveContainer) | Guest registration, launch, data folders, runtime compatibility, tweak isolation and recovery | **Pinned and vendored engine.** Existing guest lifecycle is a separate delivery path from Home Screen installation. |
| SideStore / AltStore | Guest/app lifecycle boundaries, refresh, handoff and state reporting | **Pinned secondary comparisons.** Not guest runtimes. |
| [EscapeOS](https://github.com/pwnapplehat/EscapeOS) | Staged backup/restore, recovery and host-test patterns | **Pinned, narrow reference.** Do not cross authorized container/data boundaries. |
| TrollStore | Platform behavior and explicit compatibility limits | Reference only. **Do not adopt exploit-based installation, entitlement bypasses or a perma-sign fallback.** |
| KlyxSign `GuestStore`, `ContainerRuntimeService`, `SafeModeGuard` | Guest registration, launch gate, per-guest tweak state and restart marker | **Existing.** Launch handoff is not proof of sustained execution; see E and L. |

Feature targets: guest install/update/delete; launch/health state; data persistence and isolation; multiple instances with separate identity/data; app compatibility; guest diagnostics; safe-mode recovery; backup/restore of authorized guest state; conflict handling and rollback. Do not describe directory-name collision handling as complete cloning/isolation.

## 6. Catalogs, source formats, search and feed generation

| Reference | Investigate for | KlyxSign relationship / evidence |
|---|---|---|
| AltStore, SideStore and Feather | Source schema, app/version metadata, source update, search and source UX | **Pinned.** See ledger for source models and revisions. |
| [iOS-Hub](https://github.com/CaseyCZ/iOS-Hub) | Repository discovery, source-health checks and catalog presentation | **Pinned.** Availability does not imply trust or content safety. |
| [AltSource Viewer](https://github.com/therealFoxster/altsource-viewer) / [AltGallery](https://github.com/bebound/AltGallery) | Version history, permission display, catalog generation and provenance | **Pinned.** Presentation/generation references, not signing integrations. |
| [awesome-altstore](https://github.com/victordedomenico/awesome-altstore) | Ecosystem discovery | **Pinned list only.** Not an implementation, allowlist or endorsement. |
| SideStore community/official sources, SideStoreAndAltStore-Sources, Sideload-Sources | Real-world feed shape, metadata variance and compatibility | **Leads.** Inspect each feed as untrusted data; pin a specific repository/revision before claiming a source audit. |
| AltGen, GithubStore, TeleStore | Source-feed generation from release metadata or other publishing systems | **Leads.** Verify exact upstream and only evaluate lawful, authorized content distribution. |
| LBox, ryP0, ShrubLibrary | Catalog browsing, source discovery and supported LiveContainer handoff | Survey leads; verify exact repository, current implementation and terms before attributing behavior. |
| KlyxSign `RepositoryCatalogService`, `SourceURLPolicy` | Source add/remove, schema parsing, URL policy, cache and diagnostics | **Existing.** Source-health or TLS success does not establish trust in an app. |

Targets: source validation and schema versioning; safe redirect/URL handling; refresh and last-known-good cache; offline/stale-state presentation; search/categories; duplicate IDs and provenance; app details; source trust indicators; diagnostics; import/export. Never execute feed-provided code or treat a curated directory as a security allowlist; several of these remain investigation targets.

## 7. Downloads, updates and local/web transfer

| Reference | Investigate for | KlyxSign relationship / evidence |
|---|---|---|
| AltStore, SideStore, Feather, BariStore | Download/update queue, cancellation, lifecycle and app management | **Pinned** where listed in ledger. Compare operation behavior, not just screen appearance. |
| ipatool | Range requests, resume correctness and download failure cases | **Pinned.** Borrow test ideas only; KlyxSign does not claim App Store acquisition. |
| ForgeSign, Wax, NexStore | Download/source UI and install orchestration | **Leads** unless a pinned, exact implementation is linked in the ledger. |
| KorSign | Upload workspace and transfer request tests | **Pinned.** Test reference; do not import its server/credential model. |
| AltServer, iLoader, SideInstaller | Host/device handoff and local transfer patterns | Separate host and app roles; some are pinned in ledger. |
| KlyxSign `DeviceTransportService`, `LocalTransferService`, `TransferHTTPRequest` | Remote IPA fetch and LAN HTTP upload lifecycle | **Existing.** Different services: LAN upload is not device installation. See G and H. |

Targets: persistent download queue; progress, cancel, retry and safe resume; content identity/hash and IPA validation; update detection and bulk updates; download-to-sign handoff; LAN/web upload/download; QR/session token lifecycle; local server exposure control; streaming, request limits, timeout and cleanup. Never transfer P12 files, account passwords or pairing secrets through the LAN listener.

## 8. Backup, restore, migration, expiration and scheduling

| Reference | Investigate for | KlyxSign relationship / evidence |
|---|---|---|
| SideStore `SideBackup`, LiveContainer, EscapeOS | Backup scope, staging, commit/restore, guest data and recovery tests | **Pinned references.** Their data models do not define KlyxSign's backup format. |
| AltStore, SideStore, Feather | Refresh behavior, expiry display and app lifecycle | **Pinned references.** Distinguish cert, profile and app expiry. |
| KlyxSign `BackupCrypto` / `EncryptedVaultService` | Versioned metadata-only encrypted vault, key derivation and integrity | **Existing.** Does not contain signing keys/passwords or full guest payloads. See I. |
| Apple BackgroundTasks / UserNotifications | Opportunistic background execution and local notification constraints | Platform references. Background execution is best-effort and cannot promise a renewal. |

Targets: backup manifest/versioning, authenticated encryption, integrity verification, explicit backup scope, certificate metadata without secrets, guest-state backup, restore preview, partial restore, migration, conflict/rollback, cleanup, password-loss messaging and recovery diagnostics. Refresh targets: expiry state, refresh queue, retry/error reasons, background constraints, notifications and user-visible repair. Do not claim automatic renewal or restoration of unrecoverable private keys.

## 9. Signing modifications, compatibility and app instances

| Reference | Investigate for | Boundary |
|---|---|---|
| Feather, KorSign, Odysseus, SayoSign and zsign | Signing options, nested code ordering, entitlement/profile behavior, modification and diagnostics | Signing correctness and output validation before optional modifications; compare lineage and inspect the actual active engine. |
| AltSign | Profile-derived entitlement authorization and bundle-specific profile mapping | Do not translate into arbitrary entitlement override. |
| LiveContainer | Runtime compatibility, guest app lifecycle, tweak state and instance behavior | Runtime compatibility is not equivalent to install compatibility. |
| SayoHook | Hook/integration architecture | **Lead.** Resolve exact upstream and supported compatibility before use. |
| KlyxSign `SmartInstallRouter`, `RoutedArchive`, `GuestLaunchGate` | Compatibility diagnostics, archive transformation boundaries, guest launch safety | **Existing.** Keep advanced modification opt-in and below core signing/install reliability. |

Targets: per-bundle profile selection; entitlement diff/validation; framework/extension/watch discovery; compatibility reports; stable clone identity; separate data and keychain scope; update/delete isolation; reversible modifications; signed output checks. Avoid jailbreak/exploit pathways and unsupported capability claims.

## 10. UI, system integrations, security and build quality

| Reference | Investigate for | KlyxSign ownership |
|---|---|---|
| Feather, KorSign, AltStore, SideStore | Signing, source, certificate, library and task UX | Use as interaction references, not evidence of backend coverage. |
| Apple WidgetKit, AppIntents, ActivityKit, UserNotifications, BackgroundTasks | Status widgets, shortcuts, progress activities, notifications and scheduling | Display/invoke a durable, redacted KlyxSign task model; never treat a widget/activity as task authority. |
| Apple Security / Keychain / URLSession | Secret storage, key/cert handling, network download cancellation and data protection | Credential and transport design must be reviewed against platform APIs and deployment targets. |
| KlyxSign `ArchiveSafetyValidator`, `SourceURLPolicy`, `BackupCrypto`, logging and temporary-file services | Archive/resource limits, network policy, backup integrity and privacy | **Existing.** Security controls are separate and need independent negative tests. |
| KlyxSign GitHub Actions, Architecture Checker, XCTest, device link-map gate | XcodeGen, Swift build, live-symbol proof, tests, packaging and regression gates | **Existing.** Preserve distinct host ABI (`Tools/test-transport-abi.py`), device linker/package, simulator, external signature verification and physical acceptance evidence. |
| Feather, AltStore, SideStore CI | Build/test organization and integration boundaries | Comparison only; upstream green CI does not validate KlyxSign. |

Cross-cutting targets: Keychain failure and migration; URL validation/redirect policy; archive limits and path handling; secret/log redaction; temporary-file cleanup; resource limits; dependency and license inventory; recovery; accessibility, dark/light appearance and privacy-conscious UI; build reproducibility; unit/integration tests; physical-device acceptance. See audit areas N–P and [security notes](../security.md).

## 11. Consolidated source-to-feature ownership

| KlyxSign capability | Primary references | Secondary references | Acceptance focus / current audit area |
|---|---|---|---|
| Certificate identity, P12 and profile management | Feather, AltSign, KlyxSign identity services | AltStore, SideStore, KorSign | Key/leaf/profile match, expiry, entitlements and failed Keychain writes; **A/O** |
| Apple-account and free/paid signing workflow | AltStore, SideStore | BariStore, AltLoad, AltSign | Account/team/profile limits and explicit failure/recovery; **A** |
| Signing engine and entitlements | SayoSign/KlyxCoreC, AltSign | Feather, KorSign, zsign | Selected profile used end-to-end; reject unauthorized entitlement changes; **C** |
| IPA inspection and compatibility | KlyxSign ProfileLens/RoutedArchive, IPALens | AppInspect, Feather, ipatool | Malformed archive, multiple payloads, architecture/nested code diagnostics; **B** |
| Archive safety and output verification | KlyxSign archive/signer path | Apple Security, IPALens, zsign | Limits, path traversal, integrity, signed app/framework output and tamper rejection; **B/C/O** |
| Pairing and device transport | KlyxSign/Services/DeviceTransport | SideStore, idevicekit, libimobiledevice, StikDebug | Valid pairing, reachability, cancellation and package/link proof; **D** |
| Installation and reconciliation | KlyxSign install adapter, SideStore | AltStore, ideviceinstaller, go-ios, pymobiledevice3 | Actual ID/version on intended device, progress, unknown outcome recovery; **D** |
| Guest runtime and recovery | LiveContainer | SideStore, EscapeOS | Import/launch/reopen, safe-mode recovery and state integrity; **E** |
| Cloning and multiple guest instances | LiveContainer | SideStore, Feather | Two instances remain isolated through update/delete; **L** |
| Source/catalog and source health | AltStore, SideStore, KlyxSign catalog | Feather, iOS-Hub, AltSource Viewer, AltGallery | Schema, duplicates, redirects, cache and offline behavior; **F** |
| Downloads and updates | KlyxSign download/catalog services, AltStore | Feather, SideStore, ipatool, BariStore | Queue, cancellation/resume integrity, version and source identity; **G** |
| LAN transfer | KlyxSign LocalTransferService | KorSign, Feather, AltServer | Token/host boundaries, no secret transfer, limits and cleanup; **H/O** |
| Backup and restore | KlyxSign vault, SideBackup, LiveContainer | EscapeOS, BariStore | Explicit scope, tamper rejection, partial-failure recovery; **I** |
| Expiration and refresh | AltStore, SideStore, KlyxSign renewal service | Feather, Apple BackgroundTasks/Notifications | Distinguish expiry types; report best-effort scheduling and actionable repair; **J** |
| App modification/tweak compatibility | SayoSign, Feather, LiveContainer | KorSign, AltSign, zsign, SayoHook (verify) | Unmodified baseline first, per-target entitlement/profile compatibility, reversibility; **C/K** |
| Widgets, shortcuts, notifications and activities | Apple WidgetKit/AppIntents/ActivityKit/Notifications | AltStore, KlyxSign | Redacted task read model and stale/permission behavior; **N** |
| Security/privacy | Apple Security, KlyxSign safety services | SideStore, Feather, BariStore | Secret lifecycle, untrusted inputs, redaction, cleanup and explicit trust limits; **O** |
| Build, architecture and regressions | KlyxSign CI/Architecture Checker/device link-map gate | Feather, AltStore, SideStore CI | Build, link, package, tests and physical device are separate gates; **P** |

## 12. Recommended investigation sequence

1. **Transport and actual install:** the Swift transport in `KlyxSign/Services/DeviceTransport`, SideStore and device-protocol references; prove the device target's linker map carries the six `sayo_idev_*` symbols, then run a provisioned-phone install/reconcile/launch test.
2. **Identity/profile selection and signing:** AltSign, Feather, SayoSign and AltStore; validate real profile/identity matching, nested target limitations and signed output.
3. **IPA safety and compatibility:** IPALens/AppInspect and KlyxSign archive tests; test malformed, oversized, nested and unsupported inputs.
4. **Credential lifecycle:** AltStore, SideStore and Apple Security; establish transactional migration, failure behavior and recovery.
5. **Guest lifecycle:** LiveContainer and SideStore; exercise interruption, safe mode, update and recovery on device.
6. **Transfer and backups:** harden LocalTransferService; then define a backup scope and atomic restore model before expanding coverage.
7. **Catalog/download/refresh:** test source health, durable download/update tasks, expiration and best-effort background behavior.
8. **Optional enhancements:** multiple instances, modification presets, widgets, intents and richer diagnostics only after core correctness.
9. **Release evidence:** run KlyxSign's own architecture, build, linker/package, simulator, output-verification and physical-device gates independently.

The goal is selective learning: inspect each source for a defined feature, record the pinned implementation and license, compare against KlyxSign's real call path, then add only a justified change with a regression test. The current implementation verdict is never inferred from the number of upstream projects listed here.
