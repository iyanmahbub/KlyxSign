# KlyxSign engineering audit and staged plan

**Audit date:** 2026-11-29

**Scope:** complete tracked-file inventory and targeted source review of the app composition, feature ports, signing/certificate adapters, archive/import and install paths, transfer parser, persistence, source catalog, guest runtime, tests, project generation, CI, licenses and capability documentation. The large vendored trees were not reviewed line-by-line. This is a source audit, not a claim of successful Xcode/device execution.

## Executive summary

KlyxSign is an existing single-target iOS app composed from its own SwiftUI shell and adapters plus vendored SayoSign and LiveContainer source. The product already has meaningful signing, certificate inventory/import, source/catalog views, local transfer, IPA routing/inspection, encrypted export/restore, guest runtime and app-intent/live-activity plumbing. This is not a blank project and those integrations were preserved.

The main architecture boundary is unusually explicit: `Features/` and `DesignSystem/` consume Foundation-oriented ports; adapters and the composition root bridge to vendored engine models. `Tools/klyx-arch-check.py` enforces much of that boundary. Important capabilities are nevertheless incomplete or overstated if read from UI alone:

- Pairing/install tunnel calls are linked to explicit failure stubs in the default build (`KlyxSign/Services/SayoIdevStubs.c`); device-assisted install is not operational until the Rust static library is built and linked.
- There is no common persisted task/job center. Live Activity progress is a thin, process-local report channel, not queue persistence/recovery.
- Archive processing relies on vendored native extraction code. This increment adds bounds, path/type checks, CRC/output-size verification and symlink rejection to the SayoSign ZIP reader, and preflight/secure-path limits to LiveContainer's separate libarchive route. The C ZIP reader received executable adversarial fixtures; the libarchive route currently has source-contract checks but still needs an iOS build/device run. Treat all imported archives as hostile and retain that validation gap in release review.
- Local transfer is HTTP, not TLS. Its per-session token is an authorization barrier, not transport encryption. The former source comments claimed an optional TLS listener that does not exist; those claims have been removed.
- Background refresh is best-effort, and the current certificate sweep reports/diagnoses but does not issue replacements. It cannot refresh KlyxSign's own bootstrap signature.
- The source/catalog layer is adapted from SayoSign `AppState`; there is no independently implemented cache/snapshot/health-monitor subsystem or a unified background download queue.
- Guest execution is inherited from LiveContainer and remains OS/entitlement/device dependent. This is not universal IPA compatibility.

## Existing work verified in source

### Present and materially implemented

- Composition root and ports: `DependencyContainer`, `Shared/Ports.swift`, capability adapters and architecture checks.
- Signing: `SigningEngineService` adapts the Objective-C `KlyxSignerShim` to KlyxCoreC behind an injectable `SigningEngineClient`, material provider and file-location boundary; certificate readability is checked against the configured engine suite. Added adapter tests for readiness, missing-certificate failure state, partial-output cleanup and preservation of prior artifacts. Archive signing writes to the signed-library path rather than intentionally overwriting the input. XCTest has not been run in this environment.
- Certificate state: inventory and expiration display, Apple ID and imported `.p12` pathways in vendored SayoSign, mirror-to-engine synchronization, OCSP diagnostic path, background expiration scan. The sync adapter now mirrors imported `.p12` bytes/password only into the app-group suite, and handles Apple ID certificates as DER plus the corresponding Keychain key tag; it clears legacy standard-defaults copies. Added isolated-defaults XCTest cases for both formats, stale-copy cleanup, unavailable groups, unresolved material and malformed Apple ID material. These remain source-reviewed, not runtime-validated. No claim is made here of CA-level validation for arbitrary imported identities.
- IPA/profile lens: `ProfileLensService` parses app plist metadata and peels a provisioning plist; `SmartInstallRouter` detects extension and push requirements and chooses container vs SpringBoard routing.
- App sources: a source list and app catalog sourced from `AppState`, add/remove normalization, update comparison and tests for version ordering/downgrade avoidance.
- Archive extraction: scripted SayoSign ZIP-reader hardening, plus scripted LiveContainer libarchive preflight/secure flags; the executable host C harness covers valid extraction, traversal, symlinks, declared/actual expansion, local/central header mismatches and CRC errors.
- Local transfer: Network.framework HTTP server with tokenized upload URL, size/concurrency controls, filename sanitation, Inbox handoff and request-parser tests.
- Guest inventory/runtime: LiveContainer adapter, import/register/launch paths, tweak toggle and launch-failure safe-mode bookkeeping. Host cannot terminate a guest process.
- Backup: encrypted vault format, export/restore report and format/vector tests. Selective restore is limited to the keys understood by this build; private-key export is not default behavior.
- Integration surface: App Intents, background-task registration and ActivityKit progress reporting exist, but the actions are limited to shared adapter calls and best-effort scheduling.
- Tunnel disclosure: the `KLYX_IDEV` compile condition determines whether the tunnel static library is included. The default build reports that capability in Settings and SpringBoard routing and rejects tunnel-only operations before downloading or recording a signed install.
- CI: architecture/integrity and generated-vendoring checks plus a macOS Xcode simulator test workflow. CI does not establish physical-device behavior.

### Partial, unavailable or device-dependent

- **Paid identities/profiles:** user can import identities and inspect a profile, but there is no full identity/profile compatibility matrix, profile selection in the signing job, renewal eligibility API, identity-usage ledger or verified publisher chain.
- **Signing orchestration:** no persisted queue, batch scheduler, durable job history, retry/cancel API or cross-workflow task model. Engine progress and UI state are local.
- **Archive safety:** SayoSign's `sayo_unzip` rejects traversal/backslash paths, symlink and special entries, oversized archives/central directories/entry counts, excessive declared or actual expansion, mismatched local/central names, CRC/size failures, exact duplicate paths, and ASCII case-colliding paths. LiveContainer's separate libarchive path is restricted to ZIP and checks paths, links, type, count, declared/actual extraction bounds, secure extraction flags, and duplicate paths after Foundation lowercase normalization. The libarchive code has source-contract tests only here and is not compiled on this host. Full Unicode canonical-equivalence and parent/child file-versus-directory conflicts are not preflighted.
- **Downloads:** URLs are fetched through transport paths, but no central queue with pause/resume, retry/backoff, integrity manifest, Wi-Fi policy or durable history.
- **Catalog:** AltStore-compatible app data is available through the vendored source model. Offline last-known-good snapshots, provider normalization, health policy, source priorities, collections/favorites and conflict resolution are not a first-party subsystem.
- **Installation/device inventory:** normal SpringBoard install and guest routing exist; the pairing tunnel is unavailable in the default link configuration. There is no general installed-app inventory API available to a sandboxed iOS app.
- **Guest lifecycle:** runtime is inherited; no universal lifecycle/health/backup/version manager exists. Safe mode only detects failure during the launch hand-off; later guest crashes are not observable by the host.
- **Tweaks/customization:** the vendored injection toggle exists. No first-party compatibility database, conflict resolver or safe-mode-per-preset workflow exists.
- **Backup/storage:** vault encryption exists, but automated manifests/version migration/selective preview and orphan reconciliation need further verification.
- **LAN transfer:** upload into Inbox exists; no QR flow, resumable transfer, TLS, authenticated download route or explicit transfer-session lifecycle UI was verified.
- **Widgets/Live Activities:** Live Activity types and progress reporting exist; no general task-center-backed widgets or durable task restoration were verified.
- **Companion workflows:** pairing UI/source exists, but its default implementation is the explicit failure stub described above.

## Security and reliability findings

1. **Local-transfer token generation ignored Security.framework failure.** A failed random-byte request could have created a predictable zero token. Fixed in this increment: failure now aborts listener startup; a test checks token encoding and non-repeat in ordinary runs.
2. **Local-transfer memory exposure.** The old HTTP parser could buffer a full 512 MiB body per connection with eight slots (up to 4 GiB before parser/data copies). Fixed in this increment with one active request, a 256 MiB total-request ceiling and a 32 KiB header ceiling. This still buffers the complete request and is not a substitute for streaming uploads.
3. **Local-transfer confidentiality.** HTTP is cleartext on the LAN. A random endpoint token does not encrypt the IPA or secrets. Restrict use to trusted networks; TLS is not implemented.
4. **Signing-state recovery.** Preflight/engine errors previously escaped without setting the observable signing state to `.failed`; reentrant calls could overlap one engine instance. Fixed in this increment: one active sign at a time, and every thrown error after job start updates state and releases progress observation. Partial archive cleanup is attempted, and a cleanup failure is surfaced explicitly rather than silently ignored.
5. **Archive extraction boundary.** Hardened in this increment through deterministic vendor transformations: `KlyxCoreC/src/zip.c` now has fixed archive/central-directory/entry-count/expanded-size caps, lexical path checks, symlink/special-entry rejection, duplicate and ASCII case-alias rejection, local-vs-central header checks, actual decompressed-size bounds, CRC verification, and malformed ZIP guards. The separate `LiveContainer/.../unarchive.m` route is restricted to ZIP, preflights paths/types/count/declared size and case-normalized duplicates, revalidates during extraction, sets libarchive secure flags, caps actual blocks, and propagates errors. A prior host integration run passed eleven real C ZIP fixtures plus a source-contract check (twelve test cases total). The current host rerun could not compile because this environment lacks the `zlib.h` development header. Residual: full Unicode canonical-equivalence and parent/child type-conflict policy are not covered; the libarchive route has not been compiled or exercised on iOS; no hostile fixture substitutes for validation on the shipped toolchain.
6. **In-place signing.** Unpacked `.app` signing mutates the supplied directory. A failure can leave the source tree changed; a staged-copy/atomic replacement workflow is still needed.
7. **Secret boundaries.** The vault is encrypted, but imported `.p12` bytes/passwords are mirrored to app-group defaults because the signer consumes that contract; they are not encrypted at rest. Source review found the Apple ID path is distinct (DER plus a Keychain key tag), and the sync service now handles both paths and no longer writes new secrets into standard defaults, removing stale standard-domain copies on sync/clear. The shim retains a standard-defaults read fallback for legacy compatibility. This is a constrained integration, not an ideal isolated keychain-only design, and the updated Swift path has not yet been compiled or runtime-tested.
8. **Source transport.** Explicit `http://` repository URLs are allowed by ATS. Users must understand that repository data can be observed or modified in transit; source-provided keys/signatures are not equivalent to verified publisher identity.
9. **Tunnel capability claims.** `SayoIdevStubs.c` returns errors for every pairing/install API. Fixed in this increment: build availability is exposed through `DeviceInstallPort`, Settings and the install sheet show the limitation, the portal no longer advertises a no-computer tunnel CTA, and tunnel-only actions fail before download or signed-library registration. A build with the Rust library and a physical-device run remain unverified.

## Architecture and technical debt

- Keep the existing `Ports.swift` feature boundary; it is valuable and mechanically enforced.
- `DependencyContainer` currently also forwards Live Activity progress and owns renewal/update convenience workflows. Move these responsibilities behind dedicated shared orchestration only when there is a concrete task-center increment; do not introduce duplicate singletons.
- Several adapters reach process-wide vendored `AppState.shared` or engine singletons, so dependency injection is incomplete below the port boundary.
- The `DeviceTransportPort` represents browser-to-phone transfer, not USB/device communication; the names are documented but can still confuse future integrations.
- `SigningEngineService` offers no true engine cancellation. Do not surface a cancel action until the engine can stop safely or cancellation semantics say “stop waiting, engine may continue.”
- The vendored trees are regenerated by scripts and must not be hand-edited. First-party changes belong under `KlyxSign/`, tests, docs or the transformation scripts where truly needed.
- No dead-code removal was attempted in this increment: the large vendored trees and selected upstream source are build inputs or retained reference code, and broad removal would risk breaking rebases/re-vending.

## Source research and provenance actually inspected

This increment made no upstream code copy. Relevant source was inspected in the already vendored, pinned upstream trees and in first-party adapters:

- **SayoSign**, pinned in `NOTICE` at `2649fe64339af492a6e74f6350812b8a66e42c38`, GPL-3.0. Inspected `Engines/KlyxSignerUI/Sources/Core.swift` (`SayoCore.unzip`, signing, OCSP), `Engines/KlyxCoreC/src/zip.c` and its signer call site. Its security changes are generated by `Tools/klyx-engine-patches.py`; they are project-authored transformations, not copied code. `Engines/KlyxSignerUI/LICENSE`, `Engines/KlyxCoreC/LICENSE`, `Engines/KlyxIdev/LICENSE` and attribution are retained.
- **LiveContainer**, pinned in `NOTICE` at `f7965ef83fe281f008de180c2ac4a90f093451f9`, AGPL-3.0. Inspected `Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/unarchive.m` and the file-picker call site. Its extraction changes are also generated by `Tools/klyx-engine-patches.py`; no upstream code was copied. License and notices are retained.
- Existing repo provenance is recorded in `NOTICE`, `Engines/README.md` and vendoring scripts. This increment changed no dependency, vendored revision or license; it added scripted patches to the two existing vendored trees.
- The other repositories in the request were not exhaustively cloned/audited. They were not treated as dependencies and no claims about their uninspected implementation are made. Before a feature-specific upstream integration, inspect the exact source revision, tests, compatibility and license then add the revision and attribution to the provenance record.

## Staged engineering plan

1. **Foundation/security (next):** run the new signing adapter XCTest and compile both archive paths in the macOS Xcode build; expand fuzzing and define full Unicode/cross-platform path-collision semantics; introduce a persisted shared task model only after defining durable state, cancellation and retry semantics; isolate identity material/validation; validate the tunnel-enabled build on real devices before advertising it.
2. **Store:** normalized source DTOs, bounded/cache-aware refresh, LKG snapshots, source-health diagnostics and a download queue with integrity checking.
3. **Lifecycle:** unify expiry/update/refresh tasks; best-effort background scheduling; notifications and per-app policies, without promises of exact schedule times.
4. **Advanced workspace:** storage accounting, encrypted backup manifest/versioning/preview, LAN session lifecycle and only then customization/guest recovery additions.
5. **Ecosystem:** optional companion transports and additional source formats behind adapters, all capability-gated.

Do not market these phases as complete until their workflows and failure cases are tested. See `docs/device-validation.md` for device-only scenarios.
