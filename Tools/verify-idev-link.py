#!/usr/bin/env python3
"""Check live arm64 linker-map symbols, not just that a source file exists."""
import argparse
import hashlib
import json
from pathlib import Path
import re

SYMBOLS = {'_sayo_idev_' + name for name in
           ('pair_host', 'check', 'install', 'cancel_new', 'cancel_signal', 'cancel_free')}


def is_implementation(object_path: str) -> bool:
    """True when an object file is the app's own Swift transport.

    The transport is first-party Swift compiled into the KlyxSign target, so the
    only acceptable owners are that target's object files:

      * ``KlyxSign.o`` -- whole-module optimisation (Release, which is what this
        gate runs against)
      * ``SayoIdevCBridge*.o`` -- one object per file (Debug)

    Anything else is not evidence: a vendored engine's object, a system library, or
    the old simulator stub would all contain the symbol name while meaning
    something completely different.
    """
    name = Path(object_path).name
    if 'Stub' in name:
        return False
    return name == 'KlyxSign.o' or 'SayoIdevCBridge' in name


def verify(text):
    objects = {}
    owners = {}
    section = None
    for raw in text.splitlines():
        line = raw.strip()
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
        if not obj or not is_implementation(obj):
            raise ValueError(f'{name}: expected a live definition from the Swift transport '
                             f'(KlyxSign.o or SayoIdevCBridge.o), found {obj or "no definition"}')
    return {name: Path(owners[name]).name for name in sorted(SYMBOLS)}


def device_map(root, binary):
    maps = list(root.rglob('*LinkMap*.txt'))
    matching = []
    for path in maps:
        with path.open(errors='replace') as fd:
            header = ''.join(fd.readline() for _ in range(6))
        exe = re.search(r'^# Path: (.+)$', header, re.MULTILINE | re.IGNORECASE)
        if exe and Path(exe[1]).resolve() == binary.resolve() and re.search(r'^# Arch: arm64$', header, re.MULTILINE | re.IGNORECASE):
            matching.append(path)
    if len(matching) != 1:
        raise ValueError(f'Expected one arm64 map for {binary.name}, matched {len(matching)} of {len(maps)}: {[m.name for m in maps[:10]]}')
    return matching[0]


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('derived_data', type=Path)
    parser.add_argument('--receipt', type=Path, help='write the verified artifact and defining object identities')
    args = parser.parse_args()
    binary = args.derived_data / 'Build/Products/Release-iphoneos/KlyxSign.app/KlyxSign'
    try:
        link_map = device_map(args.derived_data, binary)
        text = link_map.read_text(errors='replace')
        try:
            owners = verify(text)
        except ValueError:
            # Enough to diagnose an ld format or object-naming change without
            # printing the whole map.
            samples = [line for line in text.splitlines() if 'SayoIdevCBridge' in line][:2]
            samples += [line for line in text.splitlines() if line and line.rsplit(None, 1)[-1] in SYMBOLS][:12]
            for line in samples:
                print('::notice title=Link map sample::' + line[:600])
            raise
        receipt = dict(binary=binary.name, sha256=hashlib.sha256(binary.read_bytes()).hexdigest(),
                       map_sha256=hashlib.sha256(link_map.read_bytes()).hexdigest(), arch='arm64', symbols=owners)
        print(json.dumps(receipt, indent=2))
        if args.receipt:
            args.receipt.write_text(json.dumps(receipt, indent=2) + '\n')
    except (OSError, ValueError) as error:
        parser.exit(1, f'::error title=Device link evidence::{error}\n')
