# 0008 — The portal ships hand-written QR and ZIP code

- **Status:** Accepted
- **Date:** 2026-11-18
- **Deciders:** Rayn Mahbub (@raynmahbub)
- **Scope:** `docs/site/qr.js`, `docs/site/zip.js`, `docs/site/app.js`, `docs/site/inspector.html`

## Context

The GitHub Pages portal does two things that need real algorithms: it draws an
`itms-services://` handoff as a QR code, and it inspects an `.ipa` **in the browser**
without uploading it. Both were previously served by minified third-party bundles,
which meant a notice file, an offline copy of someone else's bytes, and a permanent
"which version, which licence" question in a tree that is otherwise 100% first-party
(see ADR 0002).

Reed–Solomon coding, masking, and format-bit placement are specification work, not
invention; so is reading a ZIP central directory and verifying a CRC.

## Decision

Implement both in this repository, as plain scripts with no build step:

- `docs/site/qr.js` — ISO/IEC 18004 byte mode, level M, versions 1–10, all eight
  masks with the spec penalty rules, renders a single-path SVG.
- `docs/site/zip.js` — APPNOTE central-directory reader with ZIP64 support, stored
  and deflated entries, CRC-32 verification, and explicit limits (20,000 entries,
  256 MiB per entry, 512 MiB total). Inflate uses the platform's own
  `DecompressionStream('deflate-raw')`, so no inflate implementation is bundled.

Both are verified against an independent implementation before landing, and the
verification is repeatable.

## Consequences

**Positive**
- Zero third-party code, zero notices, and the portal keeps working offline.
- The inspector's limits and CRC checks are ours, so they match the app's posture.
- A QR bug is a test case, not a dependency upgrade.

**Negative**
- ~700 lines to maintain, and `qr.js` is version-limited to 10 (1,271 bytes of
  alphanumeric payload at level M), which is comfortably larger than any handoff URL
  the portal emits but not unlimited.
- `DecompressionStream` requires a modern browser; older ones get an explicit error
  instead of a silent failure.

**Neutral**
- No npm, no lockfile, no copied directory to audit.

## Alternatives considered

- **Keep the minified bundles.** Cheapest, but keeps a notice file and someone
  else's bytes in a tree whose entire premise is that neither exists.
- **Load from a CDN.** Breaks the offline promise and puts another host in the path
---
- **Server-side inspection.** Uploads the user's IPA, which is exactly what the
  inspector promises not to do.

## Enforcement

`docs/site/qr.js` is decoded with an independent detector across payload lengths
from 5 to 200 bytes; `docs/site/zip.js` is exercised against stored, deflated,
ZIP64, and deliberately corrupted archives. Both are re-checked whenever they
change, and `Tools/verify-provenance.py` keeps any replacement dependency out.
