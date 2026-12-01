# Contributing to VexSign

VexSign is a 100% first-party iOS codebase — SwiftUI over Foundation-only ports,
first-party Swift services, and first-party C11 / Objective-C cores under `Core/`.
It is distributed under **AGPL-3.0** and designed and engineered by **Rayn Mahbub**
([@raynmahbub](https://github.com/raynmahbub)).

## Ground rules

1. **Strict hexagonal boundaries.** `VexSign/Features/` and
   `Packages/VexDesignSystem/Sources` depend exclusively on generic SDK UI
   frameworks, `VexShared`, and `VexDesignSystem`. All disk, Keychain, network,
   Mach-O, Lockdown/AFC, and guest-runtime operations live behind protocols in
   `Packages/VexShared/Sources/VexShared/*Ports.swift`, with concrete adapters in
   `VexSign/Services/`, `VexSign/Storage/`, and `Core/`.
   `Tools/vex-arch-check.py` enforces this on every push.
2. **First-party only.** Do not add third-party code, copied assets, notice files,
   or binary blobs. `Tools/verify-provenance.py` rejects foreign project names,
   `NOTICE`, `THIRD_PARTY*`, `Engines/`, and the provenance ledgers a derived tree
   carries under `docs/`. The only
   external names permitted are the interoperable iOS protocol schemes already
   declared in `Config/Info.plist`, and only on the files that implement the
   handoff.
3. **AGPL-3.0 licensing.** The tree must remain distributable under `LICENSE`.
4. **No binaries in Git.** No `.ipa`, `.dylib`, `.a`, `.xcframework`, `.p12`,
   `.mobileprovision`, or `.cer`. CI rejects them.
5. **The gates are the contract.** A pull request that loosens a gate instead of
   fixing the finding needs an ADR (see below).

## Commit messages — enforced

```
<type>(<scope>): <imperative summary>
```

| Type | Use for |
|---|---|
| `feat` | a new user-visible capability |
| `fix` | a defect fix |
| `refactor` | restructuring with no behaviour change |
| `perf` | a measurable improvement |
| `test` | tests and fixtures only |
| `docs` | documentation only |
| `build` | XcodeGen, targets, entitlements, packaging |
| `ci` | workflows and runners |
| `chore` | tooling, formatting, housekeeping |

**A scope is mandatory**, lowercase, and matches the area you touched:
`app`, `signing`, `certs`, `containers`, `discover`, `sources`, `settings`,
`transport`, `core`, `design`, `docs`, `ci`, `release`, `arch`, `tools`.

```
feat(install): route IPAs without push or extensions to container mode
fix(certs): mirror the active identity into the shared app-group suite
build(project): wire Core/VexMachO and Core/VexDeviceLink targets
```

Rules:

- The subject is imperative, lowercase after the colon, and has no trailing period.
- The body explains **why**, wraps at 72 columns, and names the trade-off.
- `!` marks a breaking change; the body must then carry a `BREAKING CHANGE:` footer.
- One logical change per commit. A commit that needs "and" in its subject is two
  commits.

The `commits` job checks every commit on a pull request and the `pr-title` job checks
the title, because the title becomes the squash commit verbatim.

## Pull requests

Use `.github/pull_request_template.md`. A pull request is mergeable when:

- The title follows `type(scope): summary` (checked by the `pr-title` job).
- Every commit follows the same grammar (checked by the `commits` job).
- `integrity`, `signer-output`, `transport-abi`, `build`, and `simulator` are green.
- The description says what changed, why, and what you did **not** verify.

Squash-merge is the default. History on `main` is linear: no merge commits.

## Releases — Semantic Versioning

Versions are `vMAJOR.MINOR.PATCH`, derived from the commits since the last tag:

| Change since last tag | Bump |
|---|---|
| any `type!:` commit or `BREAKING CHANGE:` footer | **MAJOR** |
| any `feat` | **MINOR** |
| `fix`, `perf`, `refactor`, `docs`, `build`, `ci`, `chore` | **PATCH** |

Pre-1.0 (`0.y.z`) keeps the same rules; `1.0.0` is the first tag whose app surface
is frozen. Tagging `vX.Y.Z` regenerates `CHANGELOG.md` from the commits, builds the
unsigned `.ipa`, and publishes the Stable and Beta feeds. Never edit a released tag,
and never hand-edit `CHANGELOG.md` entries for a tag that already exists. The full
contract is in [`docs/release.md`](docs/release.md).

## Architecture Decision Records

Material decisions live in [`docs/adr/`](docs/adr/README.md) as immutable records.
Write one when you:

- add, remove, or re-scope a port in `Packages/VexShared`;
- add a Core module or change a target's sources;
- change the deployment floor, entitlement set, or app-group identity;
- choose a storage, crypto, or transport mechanism that will be hard to reverse;
- loosen or add a CI gate.

Copy `docs/adr/template.md`, number it, and land it in the same pull request as the
change. Supersede an old record with a new one; never rewrite a merged record.

## Getting set up

```bash
brew install xcodegen swiftlint

./Tools/vex-prepare.sh    # stages VexSign/Resources/Assets.xcassets from Brand/
xcodegen generate
open VexSign.xcodeproj
```

`Tools/vex-prepare.sh` is idempotent. CI runs it twice and fails if the tree is dirty.

## Building

```bash
xcodebuild -project VexSign.xcodeproj -scheme VexSign \
  -sdk iphoneos -configuration Release \
  CODE_SIGNING_ALLOWED=NO build
```

## Tests & static verification

```bash
make test     # xcodegen + xcodebuild test on the iOS Simulator
make verify   # architecture, provenance, signing, archive safety, device-link, vault, icon
```

`make verify` requires a clean working tree. It runs
`Tools/vex-arch-check.py`, `Tools/verify-provenance.py`, `Tools/vex-vault-vector.py`,
`Tools/test-bootstrap.py`, `Tools/test-archive-safety.py`, `Tools/test-signing-core.py`,
`Tools/test-idev-link.py`, and `Tools/render-icon.py --check`.

### Portable C11 cores

`Core/VexMachO` and `Core/VexDeviceLink` build cleanly as strict C11 on any POSIX
host:

```bash
cc -std=c11 -Wall -Wextra -Werror -shared -fPIC -ICore/VexMachO \
  Core/VexMachO/VexMachO.c Core/VexMachO/VexZip.c -lz -o /tmp/libvexmacho.so
cc -std=c11 -Wall -Wextra -Werror -shared -fPIC -ICore/VexDeviceLink \
  Core/VexDeviceLink/VexDeviceLink.c -o /tmp/libvexdevicelink.so
```

## Architecture notes

- **Four targets in `project.yml`:**
  - `VexSubstrate.framework` (`Core/VexHook`) — ARM64 inline hooker, prologue
    relocator, GOT rebinder, and ObjC swizzler, embedded (never linked) for guest
    tweak execution.
  - `VexSign.app` (`VexSign/`, `Core/VexDeviceLink`, `Core/VexMachO`,
    `Core/VexGuestRuntime`, `Packages/VexShared`, `Packages/VexDesignSystem`).
  - `VexSignLiveActivity.appex` (`Platform/`).
  - `VexSignTests.xctest` (`VexSignTests/`).
- **Deployment floor:** iOS `16.0` across all targets and Swift packages, enforced
  by `Tools/vex-arch-check.py`.
- **Identity:** `com.vexsign.app`, `group.com.vexsign.app`,
  `com.vexsign.app.liveactivity`. Changing any of them is an ADR.

## Reporting security issues

See [`SECURITY.md`](SECURITY.md). Never open a public issue for a vulnerability.
