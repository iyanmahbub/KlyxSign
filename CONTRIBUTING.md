# Contributing to KlyxSign

## Ground rules

1. **`Engines/` is vendored.** Those four trees are verbatim upstream copies pinned to
   specific commits (`Engines/README.md`). Do not edit them in place. If a vendored file
   genuinely must change, express it as an idempotent patch in `Tools/klyx-prepare.sh` and
   say why in the PR. Otherwise re-vendor from a newer upstream commit.
2. **The app is GPL-3.0/AGPL-3.0.** `KlyxSandbox` is AGPL-3.0, the rest is GPL-3.0. Do not
   add code whose licence is incompatible with distributing the whole app under those terms.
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
fix(certs): mirror the .p12 into the app group LCUtils reads
build(project): exclude the dock AppIconView collision
chore(engines): re-vendor LiveContainer at <sha>
```

CI fails the pull request on any non-conforming commit, and the release changelog is
generated from these prefixes — so the format is not cosmetic.

## Getting set up

```bash
brew install xcodegen swiftlint

./Tools/klyx-prepare.sh    # applies the two required vendored-tree patches
xcodegen generate
open KlyxSign.xcodeproj
```

`Tools/klyx-prepare.sh` is idempotent. CI runs it twice and then fails if the tree is dirty,
so the prepared state must be committed.

### Why the prepare step exists

| Patch | Reason |
|---|---|
| `AppIconView` → `LCDockAppIconView` | `Theme.swift` (KlyxSignerUI) and `MultitaskDockView.swift` (KlyxSandbox) both declare `struct AppIconView`. Merged into one module, that is a redeclaration error. |
| `"LiveContainerSwiftUI-Swift.h"` → `"KlyxSign-Swift.h"` | Four Objective-C files import the generated Swift header by module name. Our module is `KlyxSign`. |
| `+[NSUserDefaults lcShared]` added | **Upstream bug.** Four compiled Swift files call `UserDefaults.lcShared()`, but no header declares it and no implementation defines it — at the pinned commit, in a full source search. Its siblings (`lcSharedDefaults`, `lcAppUrlScheme`, `isSideStore`, …) are all declared in `LiveContainer/utils.h`, so the call sites are correct and the declaration is missing. Fixed by adding it as an alias of the working `lcSharedDefaults`. |

All three are verified by `RepositoryIntegrityTests`, which fails if the tree is not in the
prepared state.

### Other upstream landmines worth knowing

- **`LiveContainer/Info.plist` is a target plist, not a resource.** Copied as a bundle
  resource it overwrites `Config/Info.plist` and silently drops the URL scheme, background
  modes and document types. It is excluded in `project.yml`.
- **`dyld_get_sdk_version` is called but never defined** in the vendored tree
  (`LCAppInfo.m`, `OfflineClassicModeProbe.m`). `KlyxSign/App/Compat.m` implements it.
- **`AppDelegate.swift` mixes four unrelated things.** Only its UIKit app-delegate half is
  dropped; `SceneDelegate` is kept in `KlyxSign/App/SceneSupport.swift` because KlyxSandbox's
  modifiers require it as an `@EnvironmentObject`. Its `UIApplication`
  scene-activation swizzle is *not* carried over: the companion
  `method_exchangeImplementations` call lived in the dropped AppDelegate, and without it the
  hook calls itself forever.
- **ZSign needs OpenSSL, which is not vendored** (upstream `.gitignore`s the xcframework).
  `KlyxSign/Services/KlyxSignerShim.m` implements `ZSigner` over `KlyxCoreC` instead.

## Building

```bash
xcodebuild -project KlyxSign.xcodeproj -scheme KlyxSign \
  -sdk iphoneos -configuration Release \
  CODE_SIGNING_ALLOWED=NO build
```

Unsigned builds are the norm here: code signing needs a certificate and a profile, so CI
produces an unsigned IPA and signing happens on the user's device or with their own
certificate.

## Tests

```bash
make test     # xcodegen + xcodebuild test on the iOS Simulator, the CI invocation
make verify   # the scripted integrity checks CI runs before the build
```

`make test` is deliberately the same `xcodebuild` command the pipeline uses (Debug,
iOS Simulator, unsigned) so a green local run predicts CI. The suite is
`KlyxSignTests/`; every `.swift` file in that directory joins the test target
automatically (`project.yml` globs it), so new tests need no project edit.

### The C core alone

`Engines/KlyxCoreC` builds on any POSIX host and is the one piece testable without macOS:

```bash
cd Engines/KlyxCoreC
cc -O2 -Wall -Wextra -D_GNU_SOURCE -Iinclude -Isrc -c src/*.c
```

Needs `zlib` headers. Individual units are testable with `gcc -c` on Linux.

## Architecture notes worth knowing before you touch things

- **One target, not several.** `KlyxSandbox` and `KlyxSignerUI` are compiled into the app
  alongside `KlyxSign`. They must be one module because their state types (`AppState`,
  `DataManager`, `LCAppModel`, …) are internal with no module boundary; splitting them into
  frameworks would require marking roughly 270 types `public`.
- **One `@main`, one bridging header.** That is a Swift/Xcode constraint, which is why
  `project.yml` excludes `LiveContainerSwiftUIApp.swift`, `LaunchAppExtension/`,
  `LiveContainer/main.c`, `SayoSignApp.swift`, and `main.swift`.
- **Signing does not use ZSign.** `KlyxSandbox/ZSign` needs OpenSSL, which is not vendored
  (upstream ignores it). `KlyxSign/Services/KlyxSignerShim.m` implements the `ZSigner` class
  on top of `KlyxCoreC` + `Security.framework` instead.
- **`KlyxSubstrate.framework` is embedded, never linked.** It exports `MSHookFunction` and
  friends for the guest process. Linking it would interpose those symbols in KlyxSign itself.
- **The vendored `CydiaSubstrate` binary is excluded.** It is a prebuilt third-party binary
  that only `TweakLoader` loads, and `TweakLoader` is not part of this target.

## Testing

`KlyxSignTests` includes `RepositoryIntegrityTests`, which asserts the structural assumptions
above against the source tree: that exactly one entry point is compiled, that every
`HEADER_SEARCH_PATHS` entry exists, that every bridging-header include resolves, that the shim
implements every `[ZSigner …]` selector `LCUtils.m` calls, and that the app group, URL scheme,
Bonjour type, and background-task identifier agree between `Config/` and the Swift code.

If you change one of those, run the tests — they exist to catch the failure before the build
does.

## Re-vendoring an engine

```bash
git clone --depth 1 --recurse-submodules --shallow-submodules \
    https://github.com/LiveContainer/LiveContainer /tmp/lc
git clone --depth 1 https://github.com/murk-sus/SayoSign /tmp/sayo

# copy as described in Engines/README.md, then update the pinned SHAs there
./Tools/klyx-prepare.sh
xcodegen generate
```

`klyx-prepare.sh` also runs the brand pass, so re-vendoring restores both the structural
patches and the KlyxSign naming. Afterwards, run the full test suite: a re-vendor can
invalidate any exclusion in `project.yml`, and the integrity tests are how that shows up as a
red check instead of a confusing compiler error.

To check the scripts reproduce the committed tree without running the full suite:

```bash
git checkout -- Engines && rm -rf KlyxSign/Resources/Assets.xcassets
./Tools/klyx-prepare.sh
git status --porcelain -- Engines KlyxSign/Resources/Assets.xcassets   # must be empty
```

## The vendor boundary

KlyxSign is built from two third-party engines that are checked in verbatim. Two rules
follow, and CI enforces the first one:

**1. Never edit `Engines/` by hand.** Every delta goes through a script, and every script
must be idempotent:

| Script | Owns |
|---|---|
| `Tools/klyx-prepare.sh` | structural patches (entry points, import names, symbol declarations, source-URL handling) |
| `Tools/klyx-presentation.py` | user-facing strings and the internal identifiers that must match this app's identity |
| `Tools/stage-assets.py` | assembling the app's single asset catalog |

CI restores `Engines/`, re-runs all three, and fails if the result differs from the
committed tree — that check exists because this exact mistake happened: a
`git checkout -- Engines` silently reverted a dozen hand-applied patches while everything
still looked fine.

**2. Never strip attribution.** Deleting other people's copyright headers, `LICENSE` files
or project links would make the repository undistributable under GPL-3.0/AGPL-3.0.
Specifically:

| Do | Don't |
| --- | --- |
| rename user-visible strings | remove `Copyright` headers or `Engines/*/LICENSE` |
| rename our bundle id, app group, scheme | rewrite upstream URLs (they are the credit) |
| rename internal identifiers that seed from the previous name | rename C symbols, ObjC classes, file names |
| rename the `lc.*` catalogue **values** | rename the `lc.*` catalogue **keys** |
| replace our icon and launch mark | ship upstream's icon assets in the built app |

A PR that removes a licence notice, a copyright header, or an upstream link will be closed
without discussion. If you think an attribution is wrong, fix it by adding correct
information to `NOTICE`, not by deleting.

## What changed, and why it is in the scripts

`Tools/klyx-presentation.py` documents each rule inline. The non-cosmetic ones exist
because an identifier from the previous name was load-bearing:

- the UDID round trip posted `sayosign://udid` while `AppState.handleOpen` tested for that
  scheme — both ends now use the registered `klyxsign://`;
- `+[LCUtils appUrlScheme]` read `CFBundleURLTypes[0]` instead of matching our bundle id;
- the keychain service name is renamed with a read-through `legacyService`, so an existing
  install keeps its stored `.p12` password;
- eight languages collided on `<lang>.lproj/InfoPlist.strings`; the permission string is
  merged into the sandbox file, which becomes the sole owner for those languages.


### Local verification

On a clean checkout, install Python dependencies with
`python3 -m pip install pillow cryptography`, then run `make verify`. The target
runs the architecture, vault-vector, bootstrap, icon, and preparation checks; it
fails if the checkout is dirty before or after preparation. The iOS build still
requires Xcode and the separate CI build checks.
