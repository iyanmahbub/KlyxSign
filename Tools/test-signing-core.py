#!/usr/bin/env python3
"""Exercise the real SayoCore unpack/sign/repack API with a disposable identity.

Requires cc + zlib headers, python cryptography, openssl, and clang + ld64.lld
(Linux), or Xcode (Mac). Does not exercise the Swift UI, Keychain or device.
"""
import ctypes as c
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.asymmetric.padding import PKCS1v15
from cryptography.hazmat.primitives.serialization.pkcs12 import load_key_and_certificates

TOOLS = Path(__file__).resolve().parent
CORE = TOOLS.parent/'Engines/KlyxCoreC'


def run(work):
    fixture = work/'fixture'
    subprocess.run([TOOLS/'make-signing-fixture.sh', fixture], check=True)
    sources = 'buf fs sha plist sign macho cms der x509 applecerts resources zip'.split()
    shared = work/'core.so'
    subprocess.run(['cc', '-std=gnu11', '-shared', '-fPIC', '-I'+str(CORE/'include'),
                    TOOLS/'signing-fixture-harness.c', *(CORE/'src'/f'{s}.c' for s in sources),
                    '-lz', '-o', shared], check=True)
    lib = c.CDLL(str(shared))
    sign_fn = c.CFUNCTYPE(c.c_int, c.c_void_p, c.c_void_p, c.c_size_t, c.c_void_p)
    lib.sign_fixture.argtypes = [c.c_char_p, c.c_char_p, c.c_size_t, c.c_char_p, c.c_size_t, sign_fn]
    lib.sayo_buf_append.argtypes = [c.c_void_p, c.c_char_p, c.c_size_t]
    lib.sayo_last_error.restype = c.c_char_p
    key, _, _ = load_key_and_certificates((fixture/'fixture.p12').read_bytes(), b'test-only')

    @sign_fn
    def sign(_ctx, msg, n, buffer):
        signature = key.sign(c.string_at(msg, n), PKCS1v15(), hashes.SHA256())
        return lib.sayo_buf_append(buffer, signature, len(signature))

    def check(result):
        if result != 0:
            raise RuntimeError(lib.sayo_last_error().decode())

    tree = os.fsencode(work/'tree')
    ipa = work/'signed.ipa'
    profile = (fixture/'fixture.mobileprovision').read_bytes()
    leaf = (fixture/'leaf.der').read_bytes()
    check(lib.sayo_unzip(os.fsencode(fixture/'input.ipa'), tree, None, None))
    check(lib.sign_fixture(tree+b'/Payload/Example.app', profile, len(profile), leaf, len(leaf), sign))
    check(lib.sayo_zip_dir(tree, os.fsencode(ipa), 1, None, None))
    subprocess.run([sys.executable, TOOLS/'verify-signing-fixture.py', ipa, fixture], check=True)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as directory:
        run(Path(directory))
