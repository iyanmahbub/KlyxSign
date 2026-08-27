# 0006 — Own the signing engine end to end

- **Status:** Accepted
- **Date:** 2026-10-14
- **Deciders:** Rayn Mahbub (@raynmahbub)
- **Scope:** `Core/KlyxMachO`, `KlyxSign/Services/Signing/`, `KlyxSign/Services/SigningEngineService.swift`

## Context

Signing an IPA means writing a `CodeDirectory` at the right page size, sealing
resources in the right order, deriving entitlements from a provisioning profile
rather than from the input app, and embedding a `CS_SuperBlob` without breaking the
Mach-O load commands. Linking a prebuilt signer would solve that in a day and own
the hardest part of the product forever: a black box holding private keys, with an
unknown failure surface and its own licence.

The product also has to explain *why* a signature failed. That requires structured
knowledge of each step, not a boolean return from an opaque library.

## Decision

Implement the pipeline in this repository, in two layers:

- `Core/KlyxMachO` (strict C11, `-Wall -Wextra -Werror`): Mach-O 64 / FAT parsing,
  load-command mutation, `__LINKEDIT` signature embedding, and a bounded ZIP
  reader/writer (`KlyxZip.c`).
- `KlyxSign/Services/Signing/` (Swift): `CodeDirectory` v20400 serialization, the
  `_CodeSignature/CodeResources` v1+v2 sealer, the ASN.1 DER encoder for
  CoreEntitlements, the detached RFC 5652 CMS builder, PKCS#12 import, and SRP-6a
  for Apple ID enrollment.

The C core is compiled and exercised on Linux in CI against a generated ARM64
fixture, including a negative control that must be rejected.

## Consequences

**Positive**
- Every failure has a typed cause the UI can explain.
- The C core is testable off-device, so a regression fails in CI rather than on a
  phone.
- No licence or supply-chain question in the most sensitive component.

**Negative**
- Signing is the highest-effort part of the codebase and stays that way.
- Apple changes the format without notice; the fixture and the negative control are
  the only warning system.

**Neutral**
- Two languages, one boundary that the arch checker already polices.

## Alternatives considered

- **Link an existing signer.** Fastest path, worst long-term position: opaque
  failures, a licence to track, and a binary that touches keys.
- **Shell out to a helper.** Impossible on-device without a second signed binary.
- **Reimplement in Swift only.** Loses the ability to run the core as a portable
  C11 harness in CI on Linux.

## Enforcement

`Tools/test-signing-core.py` (build, sign, verify, and reject a tampered resource),
`Tools/test-archive-safety.py` (bounds and CRC), `Tools/verify-signing-fixture.py`
(independent property checks), and the `signer-output` and `transport-abi` CI jobs.
