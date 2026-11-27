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
CI rejects any commit that does not, and the release changelog is generated from them.

## Area

- [ ] `KlyxSign/` (host app)
- [ ] `Config/` (Info.plist, entitlements)
- [ ] `.github/`, `Tools/` (CI, build)
- [ ] `docs/` (GitHub Pages portal)
- [ ] `Engines/` — **vendored upstream**

> Editing `Engines/` is almost always wrong. Those trees are verbatim copies pinned to
> upstream commits (see `Engines/README.md`). Fix forward by re-vendoring, or express the
> change as a patch in `Tools/klyx-prepare.sh`.

## Checklist

- [ ] `./Tools/klyx-prepare.sh` runs clean and is idempotent (CI enforces this)
- [ ] `xcodegen generate` succeeds
- [ ] `xcodebuild ... build` succeeds for `-sdk iphoneos`
- [ ] `swiftlint lint --strict` passes
- [ ] `KlyxSignTests` passes, including `RepositoryIntegrityTests`
- [ ] No binaries committed (`.ipa`, `.dylib`, `.a`, `.xcframework`, `.p12`)
- [ ] `Config/Info.plist` and `Config/KlyxSign.entitlements` still valid plists

## Structural changes

If this PR touches any of these, say so explicitly — they are load-bearing:

- [ ] Added or removed a source file that declares `@main`
- [ ] Changed `HEADER_SEARCH_PATHS`, the bridging header, or `OTHER_LDFLAGS`
- [ ] Changed target/module name (breaks the generated `KlyxSign-Swift.h` import)
- [ ] Changed the app group, URL scheme, or `BGTaskSchedulerPermittedIdentifiers`
- [ ] Changed which files are excluded from the merged target

## Licensing

- [ ] This change keeps the app distributable under GPL-3.0/AGPL-3.0 (see `Engines/README.md`)
- [ ] No third-party code added without a recorded licence and pinned revision

## Notes for reviewers

<!-- Known limitations, follow-ups, anything you are unsure about -->
