# Engines — vendored upstream source

These directories are **verbatim copies of upstream source**, not KlyxSign-authored
code. They are vendored (copied into the tree) rather than consumed as build-time
dependencies because the app must build offline and reproducibly on iOS.

Do not "improve" a vendored file in place. Fix forward by re-vendoring from a newer
upstream commit, so the diff against upstream stays meaningful. KlyxSign's own code
lives outside this directory — keep integration code in `KlyxSign/`, adapters in
`KlyxSign/Services/`, and thin shims in `Engines/*/Klyx*.shim`.

## What is here

| Directory | Upstream | Upstream path | Purpose |
|---|---|---|---|
| `KlyxSandbox/` | [LiveContainer/LiveContainer](https://github.com/LiveContainer/LiveContainer) | repo root | Guest app execution: Mach-O loading, dyld bypass, tweak injection, XPC/PlugInKit guest hooks |
| `KlyxCoreC/` | [murk-sus/SayoSign](https://github.com/murk-sus/SayoSign) | `core/` | Pure-C code-signing core: Mach-O, CMS/CMS signing, PKCS#12, X.509, DER, zip/deb archives |
| `KlyxHook/` | same | `hook/` | `SayoHook.c` — the tweak-hooking engine (upstream also ships LiveContainer's `litehook`; see below) |
| `KlyxSignerUI/` | same | `app/` | Swift/SwiftUI signer UI: `Sources/`, `Resources/`, `UITests/` |
| `KlyxIdev/` | same | `rust/sayoidev/` | Rust crate for on-device pairing/installs. **Vendored but not yet wired** — no Swift call sites |

## Pinned upstream revisions

Everything below was copied from these exact commits. To reproduce, clone at these
SHAs and re-copy; any other commit changes the diff.

```
LiveContainer/LiveContainer   f7965ef83fe281f008de180c2ac4a90f093451f9   (2026-11-27)
  └─ LiveContainer/litehook   a7e9f599d7f0b3d77008ad62bf10cb10dab6eca9   (submodule)
murk-sus/SayoSign             2649fe64339af492a6e74f6350812b8a66e42c38   (2026-11-25, tag 1.3.0)
```

### How it was copied

```bash
git clone --depth 1 --recurse-submodules --shallow-submodules \
    https://github.com/LiveContainer/LiveContainer /tmp/lc_src
git clone --depth 1 https://github.com/murk-sus/SayoSign /tmp/sayo_src

# LiveContainer repo root -> KlyxSandbox (screenshots/ omitted, .gitmodules removed)
# sayo core/ -> KlyxCoreC, hook/ -> KlyxHook, app/ -> KlyxSignerUI, rust/sayoidev/ -> KlyxIdev
```

### Deliberate differences from a plain copy

- **`.git` / `.gitmodules` removed.** `litehook` and `fishhook` are git submodules
  upstream, so a plain `git clone --depth 1` leaves them as *empty directories*. Here
  `litehook` is materialized at the pinned SHA above and the now-stale `.gitmodules`
  was deleted so the outer repository does not treat `litehook/` as a submodule.
- `KlyxSandbox/screenshots/` omitted (2.2 MB of marketing images, no build value).
- `app/UITests/` retained; upstream `desktop/`, `docs/`, `cli/`, `tests/` are **not**
  vendored — they are desktop/CI artefacts, not iOS client code.

## Licensing — read before shipping

The engines are **copyleft**, and their licenses differ:

- `KlyxSandbox` — **AGPL-3.0** (see `KlyxSandbox/LICENSE`; `litehook/` is MIT).
- `KlyxCoreC`, `KlyxHook`, `KlyxSignerUI`, `KlyxIdev` — **GPL-3.0** (see each `LICENSE`).

Consequences that affect KlyxSign as a whole:

- A distributed iOS binary linking these engines is a combined work, so **the whole
  app must be distributed under GPL-3.0-compatible terms**, with complete corresponding
  source made available.
- AGPL §13 additionally obliges you to offer source to users who interact with the app
  **over a network** — relevant if a signing or pairing service is ever exposed remotely.
- The App Store's terms are widely held to be incompatible with GPL/AGPL. Plan on
  sideload/AltStore-style distribution, and get legal review before any store listing.
- `KlyxSandbox/ZSign` and `KlyxSandbox/litehook` carry their own upstream licenses;
  keep those files intact.

## Build status (verified, not assumed)

- `KlyxCoreC`: 15 of 17 translation units compile clean with `gcc -O2 -Wall -Wextra`
  on Linux x86-64. The two failures are `src/zip.c` and `src/deb.c`, both stopping at
  `#include <zlib.h>` — a **missing system header in the check sandbox**, not a defect.
  Linking needs `-lcrypto -lz -llzma` (plus `-lcompression` on Darwin). The core also
  includes `<zstd.h>`, while `src/zstd.c` is a local shim for a *symbol subset* of
  libzstd; confirm how `ZSTD_*` symbols resolve in your link step.
- `KlyxSandbox`, `KlyxHook`, `KlyxSignerUI`: **cannot be built here** — they require
  macOS + Xcode. `SayoHook.c` imports `mach-o/*`, `objc/runtime.h`, `libkern/OSCacheControl.h`;
  the UI is SwiftUI. Their source is present and complete, but no build claim is made.

## Integration notes / known gaps

- `KlyxSignerUI/Sources/SayoSign-Bridging-Header.h` includes both `sayo.h` (from
  `KlyxCoreC/include`) and `sayoidev.h`. Both header search paths must be wired for the
  target to compile.
- **Anisette v3 is not in the C core.** It is `KlyxSignerUI/Sources/AppleID.swift`
  (`final class Anisette`): a Swift client that provisions over WebSocket and fetches
  headers from a remote anisette server (defaults to `ani.iloader.app`, with presets for
  `mac.jkcoxson.com` and SideStore). It talks to the network and holds **no Apple
  credentials locally** — but it does depend on third-party servers being reachable and
  trusted. Review that trust boundary before use.
- Two Mach-O signing paths now coexist: `KlyxCoreC` (`sign.c`) and `KlyxSandbox/ZSign`.
  Pick one, or wrap both behind a single interface in `KlyxSign/Services/`, otherwise the
  two will drift.
- Two hooking engines now coexist: `KlyxHook/SayoHook.c` and `KlyxSandbox/litehook`.
  Same advice — one adapter, explicit selection.
- Upstream branding (bundle ids `dev.murk.*`, display name `SayoSign`, `sayosign://`
  URL scheme, localized strings) is still present under `KlyxSignerUI/` and must be
  rebranded for KlyxSign.
