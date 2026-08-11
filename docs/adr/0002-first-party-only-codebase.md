# 0002 — A 100% first-party codebase, enforced by a provenance gate

- **Status:** Accepted
- **Date:** 2026-09-12
- **Deciders:** Rayn Mahbub (@raynmahbub)
- **Scope:** the whole repository, the portal, and every published artefact

## Context

Sideloading tooling on iOS grows out of a small ecosystem where implementations are
copied between projects faster than licences are read. A tree assembled from other
people's engines carries their names into comments, UI strings, notices, and file
paths; it also carries obligations nobody tracked. For an AGPL-3.0 product that
signs code and handles private keys, an untraceable provenance claim is worse than a
missing feature.

## Decision

KlyxSign contains **only** code written for KlyxSign. Concretely:

- No foreign trees (`Engines/`), no `NOTICE`, no `THIRD_PARTY_NOTICES*`, and no
  copied JavaScript. The two provenance ledgers that a derived tree carries under
  `docs/` are gone and stay gone.
- No foreign project names in a filename, a comment, a doc, or a UI string.
- The two browser capabilities the portal needs — QR encoding and ZIP reading — are
  implemented in this repository (`docs/site/qr.js`, `docs/site/zip.js`).
- The only external names allowed are interoperable iOS protocol identifiers. The
  exact set is declared once in `Config/Info.plist` and listed by the provenance
  gate; those names may appear only on the files that implement the handoff.

Interoperability is not credit: a protocol scheme is a contract with a client the
user already installed, and KlyxSign's own `klyxsign://` route is always the primary
path.

## Consequences

**Positive**
- The licence question is closed: the whole tree is AGPL-3.0 by one author.
- The gate makes drift impossible to merge, including in a comment or a UI string.
- Feeds published for other clients are produced from first-party code, so they
  cannot silently embed someone else's assets.

**Negative**
- The portal carries ~700 lines of hand-written encoder and ZIP reader that a
  dependency would have provided. Both are covered by tests and verified against an
  independent decoder/detector.
- Standard protocol names still appear on a few files and are deliberately
  allow-listed, which is a judgement call a reviewer has to trust.

**Neutral**
- Repository size drops to the first-party tree, so the repo budget is tight and
  meaningful.

## Alternatives considered

- **Keep the copied engines and document them.** Requires a notice file, which is
  exactly the artefact class this decision removes, and leaves the licence question
  open for the signer.
- **Allow permissive npm packages in the portal.** Rejected: the copied bytes and
  their notices then need maintenance forever, and the portal must keep working
  offline.
- **Forbid protocol identifiers too.** Breaks the entry point users arrive with: a
  store manifest link or a guest-runtime deep link.

## Enforcement

`Tools/verify-provenance.py`, run locally by `make verify` and in CI by the
`First-party provenance` step. It rejects foreign names (word-boundary matched, so
`IPAToolsTests` and `urlProtocolDidFinishLoading` do not false-positive), plus
`NOTICE`, `THIRD_PARTY*`, `Engines/`, and the provenance ledgers a derived tree
carries.
