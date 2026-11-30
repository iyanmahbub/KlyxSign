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
            '# Address\tSize\tFile\tName\n' + ''.join(f'0x10000 0x20 [ 11] {s}\n' for s in symbols))


class DeviceLinkTests(unittest.TestCase):
    def test_swift_transport_members(self):
        # Whole-module Release build (one object for the target) and per-file Debug
        # build (one object per source file) are both evidence.
        for member in ['KlyxSign.o', 'SayoIdevCBridge.o', '/Build Temp/KlyxSign.o']:
            checker['verify'](link_map(member, names))

    def test_vendored_or_system_objects_do_not_count(self):
        # A symbol that happens to be defined somewhere else is not the transport.
        for member in ['libsayoidev.a(sayo.o)', 'libklyxidev.a[4](sayo.o)', '/Build Temp/KlyxCoreC/sign.o']:
            with self.assertRaises(ValueError, msg=member):
                checker['verify'](link_map(member, names))

    def test_selects_actual_arm64_binary_not_a_filename_guess(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            binary = root/'Release-iphoneos/KlyxSign.app/KlyxSign'
            selected = root/'KlyxSign-LinkMap-normal.txt'
            for path, exe, arch in [(selected, binary, 'arm64'),
                                    (root/'Other-LinkMap-arm64.txt', root/'Other', 'arm64'),
                                    (root/'KlyxSign-LinkMap-x86_64.txt', binary, 'x86_64')]:
                path.write_text(f'# Path: {exe}\n# Arch: {arch}\n' + link_map('KlyxSign.o', names))
            self.assertEqual(checker['device_map'](root, binary), selected)
            selected.unlink()
            with self.assertRaises(ValueError):
                checker['device_map'](root, binary)

    def test_stub_implementations_do_not_count(self):
        with self.assertRaises(ValueError):
            checker['verify'](link_map('/Build/SayoIdevStubs.o', names))

    def test_dead_stripped_definition_does_not_count(self):
        with self.assertRaises(ValueError):
            checker['verify'](link_map('KlyxSign.o', names[:-1]) +
                              f'# Dead Stripped Symbols:\n0x10000 0x20 [ 11] {names[-1]}\n')

    def test_missing_symbol_is_reported_by_name(self):
        with self.assertRaisesRegex(ValueError, '_sayo_idev_install'):
            checker['verify'](link_map('KlyxSign.o', [n for n in names if 'install' not in n]))


if __name__ == '__main__':
    unittest.main()
