# 0005 — iOS 16.0 deployment floor with an escalating capability ladder

- **Status:** Accepted
- **Date:** 2026-10-06
- **Deciders:** Rayn Mahbub (@raynmahbub)
- **Scope:** `project.yml`, all targets, all local Swift packages

## Context

KlyxSign targets devices that are typically already several OS generations behind,
because those are the devices people sideload onto. At the same time the UI is
written against `NavigationStack`, `LabeledContent`, `ContentUnavailableView`, and
`ShareLink`, which are iOS 16 types that cannot be `#available`-guarded as *uses* —
only the type itself is versioned, not the call site.

## Decision

- The deployment floor is **iOS 16.0** for every target and package, declared once
  in `project.yml` and mirrored everywhere it is published.
- iOS 16.1+ capabilities (Live Activities, Dynamic Island) are gated at runtime, not
  by raising the floor.
- iOS 26 / 27 SDK surfaces (`glassEffect`, new icon appearances) are used behind
  availability checks with an explicit fallback ladder, so the floor never moves.
- The floor is asserted against `project.yml`, the host plist, the Live Activity
  extension, `docs/site/source.json`, `docs/site/app.js`, and the static strings in
  `docs/site/index.html`.

## Consequences

**Positive**
- One floor to reason about, and a UI that uses modern structure rather than
  hand-rolled navigation.
- A raised floor cannot be published by accident: the gate fails first.

**Negative**
- Every iOS 26 visual affordance costs a fallback branch.
- `glassEffect` and friends must stay behind `if #available`.

**Neutral**
- Tests run on the newest simulator, not on a 16.0 device.

## Enforcement

`Tools/klyx-arch-check.py` R8 (the floor agrees with the host code), R8b (every
published reference agrees with `project.yml`), and R11 (Live Activity wiring).
