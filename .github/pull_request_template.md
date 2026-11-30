## What changed

<!-- One or two sentences. Link the issue if there is one: Fixes #123 -->

## Type

- [ ] `feat` — new capability
- [ ] `fix` — bug fix
- [ ] `build` — build system, project.yml, packaging
- [ ] `chore` — dependencies, tooling, housekeeping
- [ ] `ci` — workflows
- [ ] `docs` — documentation only
- [ ] `refactor` — no behaviour change
- [ ] `test` — tests only

PR titles must follow Conventional Commits: `type(scope): subject`.

## Area

- [ ] `KlyxSign/` (host app, features, services)
- [ ] `Core/` (`KlyxDeviceLink`, `KlyxMachO`, `KlyxHook`, `KlyxGuestRuntime`)
- [ ] `Packages/` (`KlyxShared`, `KlyxDesignSystem`)
- [ ] `Config/` (Info.plist, entitlements)
- [ ] `.github/`, `Tools/` (CI, build, verification)
- [ ] `docs/` (GitHub Pages portal & documentation)

## Checklist

- [ ] `./Tools/klyx-prepare.sh` runs clean and is idempotent
- [ ] `python3 Tools/klyx-arch-check.py` and `python3 Tools/check-paths.py` pass
- [ ] `xcodegen generate` succeeds
- [ ] `xcodebuild ... build` succeeds for `-sdk iphoneos`
- [ ] `swiftlint lint --strict` passes
- [ ] `KlyxSignTests` passes, including `RepositoryIntegrityTests`
- [ ] No binaries committed (`.ipa`, `.dylib`, `.a`, `.xcframework`, `.p12`)
- [ ] `Config/Info.plist` and `Config/KlyxSign.entitlements` still valid plists

## Structural changes

- [ ] Added or removed a source file that declares `@main`
- [ ] Changed `HEADER_SEARCH_PATHS`, `KlyxSign/Shared/KlyxSign-Bridging-Header.h`, or `OTHER_LDFLAGS`
- [ ] Changed the app group, URL scheme, or `BGTaskSchedulerPermittedIdentifiers`

## Licensing

- [ ] This change keeps the app distributable under AGPL-3.0 (`LICENSE`)
- [ ] No incompatible third-party code or binary blobs added

## Notes for reviewers

<!-- Known limitations, follow-ups, anything you are unsure about -->
