#!/usr/bin/env python3
"""Regression cases for the device link-map evidence gate (no Xcode required)."""
from pathlib import Path
from runpy import run_path
import unittest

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

    def test_stub_implementations_do_not_count(self):
        with self.assertRaises(ValueError):
            checker['verify'](link_map('/Build/SayoIdevStubs.o', names))

    def test_dead_stripped_definition_does_not_count(self):
        with self.assertRaises(ValueError):
            checker['verify'](link_map('libsayoidev.a(sayo.o)', names[:-1]) +
                              f'# Dead Stripped Symbols:\n0x10000 0x20 [ 11] {names[-1]}\n')


if __name__ == '__main__':
    unittest.main()
