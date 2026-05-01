#!/usr/bin/env python3
"""Regression cases for Core/KlyxDeviceLink ABI + device link-map evidence gate."""
import ctypes as c
from pathlib import Path
from runpy import run_path
import subprocess
import tempfile
import unittest

TOOLS = Path(__file__).resolve().parent
DL_DIR = TOOLS.parent / 'Core' / 'KlyxDeviceLink'
checker = run_path(str(TOOLS / 'verify-idev-link.py'))
names = sorted(checker['SYMBOLS'])


def link_map(object_path, symbols):
    return (f'# Object files:\n[ 11] {object_path}\n# Sections:\n# Symbols:\n'
            '# Address\tSize\tFile\tName\n' +
            ''.join(f'0x10000 0x20 [ 11] {s}\n' for s in symbols))


class DeviceLinkTests(unittest.TestCase):
    def test_first_party_object_owner(self):
        checker['verify'](link_map('/Build/Intermediates.noindex/KlyxSign.build/Objects-normal/arm64/KlyxDeviceLink.o', names))

    def test_selects_actual_arm64_binary_not_a_filename_guess(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            binary = root / 'Release-iphoneos/KlyxSign.app/KlyxSign'
            selected = root / 'KlyxSign-LinkMap-normal.txt'
            for path, exe, arch in [
                (selected, binary, 'arm64'),
                (root / 'Other-LinkMap-arm64.txt', root / 'Other', 'arm64'),
                (root / 'KlyxSign-LinkMap-x86_64.txt', binary, 'x86_64'),
            ]:
                path.write_text(f'# Path: {exe}\n# Arch: {arch}\n' + link_map('/Build/KlyxDeviceLink.o', names))
            self.assertEqual(checker['device_map'](root, binary), selected)
            selected.unlink()
            with self.assertRaises(ValueError):
                checker['device_map'](root, binary)

    def test_stub_implementations_do_not_count(self):
        with self.assertRaises(ValueError):
            checker['verify'](link_map('/Build/Stubs.o', names))

    def test_dead_stripped_definition_does_not_count(self):
        with self.assertRaises(ValueError):
            checker['verify'](
                link_map('/Build/KlyxDeviceLink.o', names[:-1]) +
                f'# Dead Stripped Symbols:\n0x10000 0x20 [ 11] {names[-1]}\n'
            )

    def test_c11_abi_framing_and_cancel_roundtrip(self):
        with tempfile.TemporaryDirectory() as tmp:
            so = Path(tmp) / 'devicelink.so'
            subprocess.run([
                'cc', '-std=c11', '-Wall', '-Wextra', '-Werror', '-shared', '-fPIC',
                f'-I{DL_DIR}', str(DL_DIR / 'KlyxDeviceLink.c'), '-o', str(so)
            ], check=True)
            lib = c.CDLL(str(so))
            lib.klyx_device_cancel_new.restype = c.c_void_p
            lib.klyx_device_cancel_signal.argtypes = [c.c_void_p]
            lib.klyx_device_cancel_is_signalled.argtypes = [c.c_void_p]
            lib.klyx_device_cancel_is_signalled.restype = c.c_bool
            lib.klyx_device_cancel_free.argtypes = [c.c_void_p]

            tok = lib.klyx_device_cancel_new()
            self.assertTrue(tok)
            self.assertFalse(lib.klyx_device_cancel_is_signalled(tok))
            lib.klyx_device_cancel_signal(tok)
            self.assertTrue(lib.klyx_device_cancel_is_signalled(tok))
            lib.klyx_device_cancel_free(tok)


if __name__ == '__main__':
    unittest.main()
