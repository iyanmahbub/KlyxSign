#!/usr/bin/env python3
"""Regression cases for the device link-map evidence gate (no Xcode required)."""
from pathlib import Path
from runpy import run_path
import unittest
import tempfile

checker = run_path(str(Path(__file__).with_name('verify-idev-link.py')))
names = sorted(checker['SYMBOLS'])


def link_map(object_path, symbols):
    return (f'# Object files:\n[ 11] {object_path}\n# Sections:\n# Symbols:\n'
            '# Address\tSize\tFile\tName\n' +
            ''.join(f'0x10000 0x20 [ 11] {s}\n' for s in symbols))


class DeviceLinkTests(unittest.TestCase):
    def test_rust_members(self):
        for member in ['libsayoidev.a(sayo.o)', 'libsayoidev.a[4](sayo.o)']:
            checker['verify'](link_map('/Build Temp/' + member, names))

    def test_selects_actual_arm64_binary_not_a_filename_guess(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            binary = root/'Release-iphoneos/KlyxSign.app/KlyxSign'
            selected = root/'KlyxSign-LinkMap-normal.txt'
            for path, exe, arch in [(selected, binary, 'arm64'),
                                    (root/'Other-LinkMap-arm64.txt', root/'Other', 'arm64'),
                                    (root/'KlyxSign-LinkMap-x86_64.txt', binary, 'x86_64')]:
                path.write_text(f'# Path: {exe}\n# Arch: {arch}\n' + link_map('libsayoidev.a(sayo.o)', names))
            self.assertEqual(checker['device_map'](root, binary), selected)
            selected.unlink()
            with self.assertRaises(ValueError):
                checker['device_map'](root, binary)

    def test_stub_implementations_do_not_count(self):
        with self.assertRaises(ValueError):
            checker['verify'](link_map('/Build/SayoIdevStubs.o', names))

    def test_dead_stripped_definition_does_not_count(self):
        with self.assertRaises(ValueError):
            checker['verify'](link_map('libsayoidev.a(sayo.o)', names[:-1]) +
                              f'# Dead Stripped Symbols:\n0x10000 0x20 [ 11] {names[-1]}\n')


if __name__ == '__main__':
    unittest.main()
