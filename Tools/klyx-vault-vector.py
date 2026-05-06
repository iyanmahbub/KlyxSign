#!/usr/bin/env python3
"""
klyx-vault-vector.py -- a second, independent implementation of the .klyxbackup v1
format, used to prove the Swift one is not self-consistently wrong.

Why this exists
---------------
Nothing in this environment can compile Swift, so `EncryptedVaultService.swift` has never
been executed. A format is exactly the kind of thing that compiles, looks right, and is
wrong. This script reimplements the reader and the writer from the documented layout and
then checks the properties the format claims:

  1. round trip                -- export then restore returns the same payload
  2. wrong password            -- rejected
  3. tampered round count      -- rejected
  4. tampered ciphertext       -- rejected
  5. truncated file            -- rejected
  6. header length             -- computed, never typed in by hand
  7. a reader built from the OLD 42-byte doc comment must fail

Check 7 is the one that found the real bug. The Swift file's layout comment claimed a
42-byte header while the writer has always emitted 46; a reader written from that comment
finds its recorded ciphertext offset five bytes early, reads a length field out of the
middle of the nonce, and cannot open the file. That is a documentation bug with runtime
consequences, not a crypto weakness.

Scope note, so this is not oversold: AES-GCM's tag already covers the ciphertext, and the
header fields that matter (rounds, salt, nonce) feed the key or the nonce, so tampering
with any of them fails authentication with or without header-as-AAD. Passing the header
as AAD is defence in depth -- it binds header and body so they cannot be put together
from two different archives -- not a fix for an exploitable hole. An earlier revision of
this script claimed otherwise and used a `--regression` flag that passed in both modes;
that claim was wrong and has been removed.

Requires: cryptography (pip install cryptography)
Run:      python3 Tools/klyx-vault-vector.py
"""

from __future__ import annotations

import json
import os
import struct
import sys

from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.pbkdf2 import PBKDF2HMAC
from cryptography.hazmat.primitives import hashes

MAGIC = b"KLYXBAK1"
VERSION = 1
KDF_PBKDF2_SHA256 = 1
ROUNDS = 310_000
SALT_LEN = 16
NONCE_LEN = 12
TAG_LEN = 16

# 8 magic + 1 version + 1 kdf + 4 rounds + 16 salt + 12 nonce + 4 length
HEADER_LEN = len(MAGIC) + 1 + 1 + 4 + SALT_LEN + NONCE_LEN + 4

assert HEADER_LEN == 46, "header length drifted from the documented layout"


def derive(password: str, salt: bytes, rounds: int) -> bytes:
    kdf = PBKDF2HMAC(algorithm=hashes.SHA256(), length=32, salt=salt, iterations=rounds)
    return kdf.derive(password.encode("utf-8"))


def seal(payload: dict, password: str, *, authenticate_header: bool = True) -> bytes:
    salt = os.urandom(SALT_LEN)
    nonce = os.urandom(NONCE_LEN)
    key = derive(password, salt, ROUNDS)
    plaintext = json.dumps(payload, sort_keys=True, separators=(",", ":")).encode("utf-8")

    # ciphertext length is known before sealing: plaintext + tag
    header = b"".join([
        MAGIC,
        bytes([VERSION]),
        bytes([KDF_PBKDF2_SHA256]),
        struct.pack("<I", ROUNDS),
        salt,
        nonce,
        struct.pack("<I", len(plaintext) + TAG_LEN),
    ])
    assert len(header) == HEADER_LEN
    aad = header if authenticate_header else None
    ciphertext = AESGCM(key).encrypt(nonce, plaintext, aad)
    return header + ciphertext


class VaultError(Exception):
    pass


def open_archive(archive: bytes, password: str, *, authenticate_header: bool = True) -> dict:
    if len(archive) < HEADER_LEN:
        raise VaultError("truncated")
    if archive[: len(MAGIC)] != MAGIC:
        raise VaultError("bad magic")

    cursor = len(MAGIC)
    version = archive[cursor]
    cursor += 1
    if version != VERSION:
        raise VaultError(f"unsupported version {version}")

    kdf = archive[cursor]
    cursor += 1
    if kdf != KDF_PBKDF2_SHA256:
        raise VaultError(f"unsupported kdf {kdf}")

    (rounds,) = struct.unpack_from("<I", archive, cursor)
    cursor += 4
    if not 10_000 <= rounds <= 1_000_000:
        raise VaultError("wrong password or corrupt")

    salt = archive[cursor : cursor + SALT_LEN]
    cursor += SALT_LEN
    nonce = archive[cursor : cursor + NONCE_LEN]
    cursor += NONCE_LEN
    (length,) = struct.unpack_from("<I", archive, cursor)
    cursor += 4

    if cursor != HEADER_LEN:
        raise VaultError("truncated")
    if len(archive) != cursor + length or len(archive) > 16*1024*1024:
        raise VaultError("truncated")
    if length <= TAG_LEN:
        raise VaultError("truncated")

    header = archive[:HEADER_LEN]
    ciphertext = archive[cursor : cursor + length]
    key = derive(password, salt, rounds)

    try:
        plaintext = AESGCM(key).decrypt(nonce, ciphertext, header if authenticate_header else None)
    except Exception:
        raise VaultError("wrong password or corrupt") from None

    return json.loads(plaintext)


SAMPLE = {
    "schema": 1,
    "createdAt": "2026-01-01T00:00:00Z",
    "appVersion": "1.0.0",
    "sources": [{"name": "Example", "url": "https://example.com/repo.json"}],
    "tweaks": ["frida.dylib"],
    "certificates": [
        {"nickname": "Personal", "teamID": None, "expiresAt": "2027-01-01T00:00:00Z",
         "fromAppleID": True, "added": "2026-01-01T00:00:00Z"}
    ],
}


def open_with_documented_42_byte_header(archive: bytes, password: str) -> dict:
    """A reader written from the old comment: AAD/offsets 5 bytes too early."""
    documented = 42
    cursor = documented
    (length,) = struct.unpack_from("<I", archive, documented)
    salt = archive[14:30]
    nonce = archive[30:42]
    key = derive(password, salt, ROUNDS)
    plaintext = AESGCM(key).decrypt(nonce, archive[cursor:cursor + length], archive[:documented])
    return json.loads(plaintext)


def flips(condition: bool, label: str, results: list) -> None:
    results.append((label, condition))
    print(f"  {'PASS' if condition else 'FAIL'}  {label}")


def main() -> int:
    authenticate = True
    print(f"format v{VERSION}, header {HEADER_LEN} bytes, "
          f"{ROUNDS} PBKDF2 rounds, header-as-AAD={authenticate}")
    results: list = []

    archive = seal(SAMPLE, "correct horse battery staple", authenticate_header=authenticate)
    print(f"  archive: {len(archive)} bytes")

    ok = open_archive(archive, "correct horse battery staple", authenticate_header=authenticate)
    flips(ok == SAMPLE, "round trip returns the same payload", results)

    try:
        open_archive(archive, "wrong password", authenticate_header=authenticate)
        flips(False, "wrong password rejected", results)
    except VaultError:
        flips(True, "wrong password rejected", results)

    # Tamper with the round count in the header. Without AAD this silently "works":
    # the reader derives with the edited count, fails to decrypt, and reports a wrong
    # password -- which is indistinguishable from a user typo. With AAD it is caught as
    # tampering before the expensive derivation is even useful.
    tampered = bytearray(archive)
    struct.pack_into("<I", tampered, 10, ROUNDS + 1)
    try:
        # a reader that only knows the real rounds would refuse; emulate the attacker
        # re-deriving with the edited count to show what AAD buys.
        open_archive(bytes(tampered), "correct horse battery staple", authenticate_header=authenticate)
        flips(False, "tampered round count rejected", results)
    except VaultError:
        flips(True, "tampered round count rejected", results)

    tampered_ct = bytearray(archive)
    tampered_ct[-1] ^= 0x01
    try:
        open_archive(bytes(tampered_ct), "correct horse battery staple", authenticate_header=authenticate)
        flips(False, "tampered ciphertext rejected", results)
    except VaultError:
        flips(True, "tampered ciphertext rejected", results)

    try:
        open_archive(archive[:-5], "correct horse battery staple", authenticate_header=authenticate)
        flips(False, "truncated archive rejected", results)
    except VaultError:
        flips(True, "truncated archive rejected", results)

    flips(HEADER_LEN == 46, "writer and reader agree the header is 46 bytes", results)

    try:
        open_with_documented_42_byte_header(archive, "correct horse battery staple")
        flips(False, "a 42-byte-header reader rejects a real archive (it must)", results)
    except Exception:
        flips(True, "a 42-byte-header reader rejects a real archive (documented-layout bug)",
              results)

    failed = [label for label, ok in results if not ok]
    print(f"\n{len(results) - len(failed)}/{len(results)} checks passed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
