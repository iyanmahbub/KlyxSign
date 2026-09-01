# 0007 — An authenticated, bounded vault format with published vectors

- **Status:** Accepted
- **Date:** 2026-10-22
- **Deciders:** Rayn Mahbub (@raynmahbub)
- **Scope:** `KlyxSign/Services/EncryptedVaultService.swift`, `Tools/klyx-vault-vector.py`

## Context

A backup of signing metadata is the most attractive file an attacker can find on a
shared device: it names identities, sources, and tweaks, and it is easy to get
wrong. A format that is authenticated but unbounded is a decompression bomb; one
that is bounded but unauthenticated is a silent corruption. Both failure modes only
appear on a device, months later.

## Decision

`.klyxbackup` is a 46-byte authenticated header, a random salt and nonce,
PBKDF2-HMAC-SHA256 (310,000 rounds) for key derivation, and AES-GCM for the body.

- The reader bounds the input size and the KDF work **before** deriving a key, then
  verifies the authentication tag **before** parsing anything.
- The schema version is checked before a restore is attempted.
- The passphrase and the derived key are never persisted; a lost passphrase is not
  recoverable, and the UI says so.
- The payload carries certificate **metadata**, source records, and tweak names —
  never a `.p12`, a password, an Apple session, or a private key.
- The format has a reproducible test vector in this repository.

## Consequences

**Positive**
- A tampered or truncated backup fails closed with a specific message.
- The cost of an attack is bounded by the reader, not by the file.
- The vector makes the format independent of the app: any implementation can check
  itself against it.

**Negative**
- 310,000 PBKDF2 rounds cost a moment on older devices.
- Adding a field means a schema bump and a migration path.

**Neutral**
- The vault is not a credential escrow; the UI has to keep saying that.

## Alternatives considered

- **Plain encrypted plist.** No authentication, no version, no bounds.
- **System Keychain only.** Cannot move between devices, which is the point of a
  backup.
- **A lower KDF cost.** Faster, and the wrong trade for a file that sits on disk
  indefinitely.

## Enforcement

`Tools/klyx-vault-vector.py` regenerates and verifies the vector; `VaultFormatTests`
covers truncation, tampering, wrong passphrase, and schema drift.
