# 0001 — Hexagonal ports and adapters with a Foundation-only shared module

- **Status:** Accepted
- **Date:** 2026-08-03
- **Deciders:** Rayn Mahbub (@raynmahbub)
- **Scope:** every layer under `KlyxSign/`, `Packages/`, and `Core/`

## Context

The app's screens depend on signing, Keychain, Mach-O, Lockdown/AFC, and a guest
runtime. If a view can reach any of those directly, three things follow: previews
cannot render without a device, a refactor of one engine breaks unrelated screens,
and there is no single place to review a security-sensitive call. Nothing in the
repository can be type-checked on a Linux runner, so "the compiler will catch it"
is not available for boundary enforcement in CI.

## Decision

Split every layer along one axis — **who is allowed to know about I/O**:

- `Packages/KlyxShared` holds Foundation-only DTOs and the port protocols
  (`SigningPorts`, `CatalogPorts`, `ContainerPorts`, `TransferPorts`,
  `SettingsPorts`). It may not import SwiftUI, Security, Network, or CryptoKit.
- `Packages/KlyxDesignSystem` holds SwiftUI views, tokens, and
  `ScreenFactoryPort`. It may import SwiftUI, Foundation, and `KlyxShared`.
- `KlyxSign/Features/` is SwiftUI over ports only. Its import allowlist is
  `SwiftUI`, `Foundation`, `Combine`, `CoreGraphics`, `UniformTypeIdentifiers`,
  `AppIntents`, `WidgetKit`, and the two local packages.
- `KlyxSign/Services/`, `KlyxSign/Storage/`, and `Core/` are the adapters. They are
  the only code that touches disk, Keychain, the network, or a C module.
- `KlyxSign/App/DependencyContainer.swift` is the one composition root. Every port
  is implemented by exactly one adapter and injected once.

Ports are cohesive by capability, not by screen: five port files, not thirty small
ones, because a screen that needs signing and catalog access should not have to be
told about two dozen protocols.

## Consequences

**Positive**
- A feature file cannot compile against a concrete service; the boundary is a
  module edge, not a convention.
- The whole boundary is checkable without a compiler, which is what makes it work
  on a Linux runner.
- Every security-sensitive call site is inside a directory small enough to review
  in one sitting.

**Negative**
- A new capability costs a port, a DTO, an adapter, and a container line before any
  UI exists.
- Passing a value through three layers is more code than reading it from a
  singleton.

**Neutral**
- Tests bind fake adapters, so a feature test never touches a device.

## Alternatives considered

- **Protocols without module boundaries.** Loses the compile-time half of the
  guarantee, and nothing stops a `FileManager` call appearing in a view.
- **One shared module for DTOs and adapters.** Every feature then links every
  engine, which is the coupling we were removing.
- **Per-screen ports.** Multiplies the surface and makes every cross-cutting change
  touch dozens of files.

## Enforcement

`Tools/klyx-arch-check.py` (rules R1–R12): import allowlists, forbidden symbols,
port-to-adapter resolution, one adapter per port, plist validity, and the
deployment floor. The same assertions exist in
`KlyxSignTests/RepositoryConsistencyTests.swift` so they also run beside the build.
