# KlyxSign

An on-device iOS app signer and guest-app sandbox, built on vendored upstream engines.

## Status

Early scaffold. The upstream engines are vendored and verified; the KlyxSign app itself
(`KlyxSign/`) is not written yet.

## Layout

```
Engines/            vendored upstream source — see Engines/README.md
  KlyxSandbox/      LiveContainer: guest app execution, Mach-O loading, tweak injection
  KlyxCoreC/        pure-C signing core: Mach-O, CMS, PKCS#12, X.509, DER, zip/deb
  KlyxHook/         SayoHook: tweak hooking engine
  KlyxSignerUI/     Swift/SwiftUI signer UI (upstream app/)
  KlyxIdev/         Rust pairing/install crate — vendored, not yet wired
KlyxSign/           KlyxSign's own app code (target layout below)
```

Planned app structure: `App/`, `Shared/`, `Services/`, `Features/` (`Containers`,
`Discover`, `Library`, `Certificates`, `Settings`), `DesignSystem/`, `Resources/`.

## Building

The C core builds on any POSIX host:

```bash
cd Engines/KlyxCoreC
make            # needs openssl, zlib, liblzma, zstd dev headers
```

The iOS app and the sandbox/hook engines require **macOS + Xcode**; they cannot be built
on Linux. No build has been verified for those targets yet.

## Licensing — read this first

The vendored engines are **AGPL-3.0** (`KlyxSandbox`) and **GPL-3.0** (the rest). A
distributed KlyxSign binary is a combined work and must ship under GPL-3.0-compatible
terms with corresponding source. AGPL §13 adds a network-use source offer, and App Store
terms are generally incompatible with these licenses. See `Engines/README.md` for the
full analysis and the exact upstream revisions.

## Provenance

Every vendored tree is pinned to a specific upstream commit, recorded in
`Engines/README.md`. To re-vendor, reproduce from those SHAs — do not edit vendored
files in place.
