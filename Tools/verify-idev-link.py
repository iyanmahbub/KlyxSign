#!/usr/bin/env python3
"""Check live arm64 linker-map symbols for Core/KlyxDeviceLink."""
import argparse
import hashlib
import json
from pathlib import Path
import re

SYMBOLS = {
    '_klyx_device_cancel_new',
    '_klyx_device_cancel_signal',
    '_klyx_device_cancel_is_signalled',
    '_klyx_device_cancel_free',
    '_klyx_lockdown_encode_frame',
    '_klyx_lockdown_peek_frame_length',
    '_klyx_afc_encode_header',
    '_klyx_afc_decode_header',
}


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
        if not re.search(r'(?:^|/)KlyxDeviceLink\.o$', obj):
            raise ValueError(f'{name}: expected live KlyxDeviceLink.o definition, found {obj or "no definition"}')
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
    parser.add_argument('--receipt', type=Path, help='write the verified artifact and object-file identities')
    args = parser.parse_args()
    binary = args.derived_data / 'Build/Products/Release-iphoneos/KlyxSign.app/KlyxSign'
    try:
        link_map = device_map(args.derived_data, binary)
        text = link_map.read_text(errors='replace')
        try:
            owners = verify(text)
        except ValueError:
            samples = [line for line in text.splitlines() if 'KlyxDeviceLink' in line][:2]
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
