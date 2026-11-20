## What changed

<!-- One or two sentences. Link the issue if there is one: Fixes #123 -->

## Why

<!-- The problem this solves, and the trade-off you accepted. -->

## Type

<!-- The PR title must be `type(scope): imperative summary`, and the scope is
     mandatory — the title becomes the squash commit verbatim. -->

- [ ] `feat` — new capability
- [ ] `fix` — bug fix
- [ ] `refactor` — no behaviour change
- [ ] `perf` — measurable improvement
- [ ] `test` — tests only
- [ ] `docs` — documentation only
- [ ] `build` — XcodeGen, targets, entitlements, packaging
- [ ] `ci` — workflows
- [ ] `chore` — tooling, housekeeping

## Area

- [ ] `app` — `KlyxSign/App`, composition, deep links, Safe Mode
- [ ] `signing` — `Services/Signing/`, `Core/KlyxMachO`
- [ ] `certs` — identity import, Apple ID enrollment, certificate sync, vault
- [ ] `containers` — guest runtime, `Core/KlyxGuestRuntime`, `Core/KlyxHook`
- [ ] `discover` / `sources` — catalog, feeds, LAN upload
- [ ] `settings` — settings surfaces, appearance
- [ ] `transport` — `Core/KlyxDeviceLink`, pairing, install server
- [ ] `core` — shared C11 / Objective-C modules
- [ ] `design` — `Packages/KlyxDesignSystem`
- [ ] `docs` — documentation and the Pages portal
- [ ] `ci` / `release` / `arch` / `tools` — automation and gates

## Checklist

- [ ] `make verify` passes (architecture, provenance, signing, archive safety, device link, vault, icon)
- [ ] `python3 Tools/klyx-arch-check.py` passes — no `Features/` import of services, Core, or `FileManager`
- [ ] `python3 Tools/verify-provenance.py` passes — no foreign names, notices, or copied code
- [ ] `xcodegen generate` succeeds and `xcodebuild ... build` succeeds for `-sdk iphoneos`
- [ ] `swiftlint lint --strict` passes
- [ ] `KlyxSignTests` passes, including `RepositoryConsistencyTests` and `RepositoryIntegrityTests`
- [ ] No binaries committed (`.ipa`, `.dylib`, `.a`, `.xcframework`, `.p12`, `.mobileprovision`)
- [ ] `Config/Info.plist` and `Config/KlyxSign.entitlements` are still valid plists
- [ ] Commit messages (and this title) follow `type(scope): summary`

## Structural changes

- [ ] Added or removed a source file that declares `@main`
- [ ] Changed a port in `Packages/KlyxShared` (an ADR is required)
- [ ] Changed `HEADER_SEARCH_PATHS`, `KlyxSign/Shared/KlyxSign-Bridging-Header.h`, or `OTHER_LDFLAGS`
- [ ] Changed the app group, URL scheme, or `BGTaskSchedulerPermittedIdentifiers`
- [ ] Changed the deployment floor or an entitlement (an ADR is required)

If any of the above is checked, link the ADR you added under `docs/adr/`.

## Verification

<!-- What you actually ran, and on what. Say plainly what you could not verify:
     simulator-only, no device, no signed build, no Apple ID, etc. -->

- [ ] Ran on a physical device
- [ ] Simulator only
- [ ] Host-only checks (no Xcode)

## Licensing

- [ ] This change keeps the app distributable under AGPL-3.0 (`LICENSE`)
- [ ] No third-party code, asset, or binary blob was added
