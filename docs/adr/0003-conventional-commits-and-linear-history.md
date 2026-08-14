# 0003 — Conventional Commits, mandatory scopes, linear history on `main`

- **Status:** Accepted
- **Date:** 2026-09-20
- **Deciders:** Rayn Mahbub (@raynmahbub)
- **Scope:** every commit and pull request

## Context

A history that mixes "wip", "fixes", and merge commits cannot generate a changelog,
cannot answer "when did this behaviour change", and cannot be bisected with
confidence. GitHub's squash merge makes the pull-request title the commit subject,
so the title is not a label — it is the permanent record.

## Decision

Commit messages and pull-request titles are:

```
<type>(<scope>): <imperative summary>
```

- Types: `feat`, `fix`, `refactor`, `perf`, `test`, `docs`, `build`, `ci`, `chore`.
- **The scope is mandatory.** It names the area (`signing`, `certs`, `containers`,
  `discover`, `sources`, `settings`, `transport`, `core`, `design`, `docs`, `ci`,
  `release`, `arch`, `tools`).
- The subject is imperative and has no trailing period.
- The body explains why, wrapped at 72 columns.
- `main` is linear: pull requests are squash-merged, and merge commits are never
  written to it.
- `CHANGELOG.md` is generated from these commits, grouped by type.

## Consequences

**Positive**
- The changelog and the version bump are mechanical consequences of the history.
- `git log --oneline` reads as a list of changes to the product.
- Bisecting and reverting are single-commit operations.

**Negative**
- A trivial commit still needs a scope, which occasionally feels like ceremony.
- Squash merging loses the individual step-by-step commits inside a pull request;
  the trade is a readable `main`.

**Neutral**
- Contributors need the type table in front of them for the first week.

## Alternatives considered

- **Free-form messages.** No changelog, no version derivation.
- **Optional scope.** Produces entries like `fix: fix crash`, which name nothing and
  cannot be grouped.
- **Merge commits.** Preserves branch topology at the cost of a history nobody can
  read linearly.

## Enforcement

The `commits` job checks every commit on a pull request; the `pr-title` job checks
the title against the same grammar; `.github/pull_request_template.md` asks for the
type and area. Squash merge is the only enabled merge method.
