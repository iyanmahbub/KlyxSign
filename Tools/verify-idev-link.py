#!/usr/bin/env python3
"""Check live arm64 linker-map symbols, not just that a .a existed before ld ran."""
import argparse
from pathlib import Path
import re

SYMBOLS = {'_sayo_idev_' + name for name in
           ('pair_host', 'check', 'install', 'cancel_new', 'cancel_signal', 'cancel_free')}


def verify(text):
    objects = {}
    owners = {}
    section = None
    for line in text.splitlines():
        if line.startswith('#') and line.endswith(':'):
            section = line
        elif section == '# Object files:':
            obj = re.fullmatch(r'\[\s*(\d+)\]\s+(.+)', line)
            if obj:
                objects[obj[1]] = obj[2]
        elif section == '# Symbols:':
            symbol = re.fullmatch(r'0x[\da-fA-F]+\s+0x[\da-fA-F]+\s+\[\s*(\d+)\]\s+(\S+)', line)
            if symbol and symbol[2] in SYMBOLS:
                owners[symbol[2]] = objects.get(symbol[1], '')
    for name in sorted(SYMBOLS):
        obj = owners.get(name, '')
        if not re.search(r'(?:^|/)libsayoidev\.a(?:\[\d+\])?\(', obj):
            raise ValueError(f'{name}: expected live Rust archive member, found {obj or "no definition"}')
        print(f'{name} <- {Path(obj).name}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('derived_data', type=Path)
    maps = list(parser.parse_args().derived_data.rglob('KlyxSign-LinkMap-arm64.txt'))
    if len(maps) != 1:
        parser.exit(1, f'Expected one device app link map, found {len(maps)}\n')
    try:
        verify(maps[0].read_text())
    except ValueError as error:
        parser.exit(1, f'{error}\n')
