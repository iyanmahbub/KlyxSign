# Contributing to KlyxSign

## Ground rules

1. **Strict hexagonal boundaries.** `KlyxSign/Features/` and `Packages/KlyxDesignSystem/Sources`
   depend exclusively on generic SDK UI frameworks, `KlyxShared`, and `KlyxDesignSystem`.
   All disk, Keychain, network, Mach-O, Lockdown/AFC, and guest runtime operations live behind
   protocols in `Packages/KlyxShared/Sources/KlyxShared/*Ports.swift` and concrete adapters in
   `KlyxSign/Services/`, `KlyxSign/Storage/`, and `Core/`.
2. **AGPL-3.0 licensing.** Do not add third-party code or dependencies incompatible with
   distributing the application under `LICENSE` (AGPL-3.0).
3. **No binaries in Git.** No `.ipa`, `.dylib`, `.a`, `.xcframework`, `.p12`, or
   `.mobileprovision`. CI rejects them.

## Commit messages — enforced

```
<type>(<optional scope>): <subject>
```

Allowed types: `feat`, `fix`, `build`, `chore`, `ci`, `docs`, `refactor`, `perf`, `test`,
`style`, `revert`.

```
feat(install): route IPAs without push or extensions to container mode
fix(certs): mirror active identity into the shared app-group suite
build(project): wire Core/KlyxMachO and Core/KlyxDeviceLink targets
```

## Getting set up

```bash
brew install xcodegen swiftlint

./Tools/klyx-prepare.sh    # stages KlyxSign/Resources/Assets.xcassets from Brand/
xcodegen generate
open KlyxSign.xcodeproj
```

`Tools/klyx-prepare.sh` is idempotent. CI runs it twice and fails if the tree is dirty.

## Building

```bash
xcodebuild -project KlyxSign.xcodeproj -scheme KlyxSign \
  -sdk iphoneos -configuration Release \
  CODE_SIGNING_ALLOWED=NO build
```

## Tests & static verification

```bash
make test     # xcodegen + xcodebuild test on the iOS Simulator
make verify   # architecture, signing, archive safety, device-link, vault, and icon gates
```

### Portable C11 cores

`Core/KlyxMachO` and `Core/KlyxDeviceLink` build cleanly as strict C11 on any POSIX host:

```bash
cc -std=c11 -Wall -Wextra -Werror -shared -fPIC -ICore/KlyxMachO \
  Core/KlyxMachO/KlyxMachO.c Core/KlyxMachO/KlyxZip.c -lz -o /tmp/libklyxmacho.so
cc -std=c11 -Wall -Wextra -Werror -shared -fPIC -ICore/KlyxDeviceLink \
  Core/KlyxDeviceLink/KlyxDeviceLink.c -o /tmp/libklyxdevicelink.so
```

## Architecture notes

- **Four targets in `project.yml`:**
  - `KlyxSubstrate.framework` (`Core/KlyxHook`) — ARM64 inline hooker, prologue relocator,
    GOT rebinder, and ObjC swizzler embedded (never linked) for guest tweak execution.
  - `KlyxSign.app` (`KlyxSign/`, `Core/KlyxDeviceLink`, `Core/KlyxMachO`, `Core/KlyxGuestRuntime`,
    `Packages/KlyxShared`, `Packages/KlyxDesignSystem`).
  - `KlyxSignLiveActivity.appex` (`Platform/`).
  - `KlyxSignTests.xctest` (`KlyxSignTests/`).
- **Deployment floor:** iOS `16.0` across all targets and Swift packages, enforced by
  `Tools/klyx-arch-check.py`.
