#!/usr/bin/env python3
"""Independent verifier for the *known thin ARM64 test fixture*, not an IPA trust service.

Reads the final zip (not the signer's scratch tree). Verifies both detached CMS
signatures against the expected ephemeral leaf and hashes every signed code page.
On macOS also uses the system verifier, then checks that a modified resource fails.
"""
import argparse
import hashlib
from pathlib import Path
import plistlib
import struct
import subprocess
import sys
import tempfile
import zipfile


def require(condition, message):
    if not condition:
        raise ValueError(message)


def verify_code(bundle, tmp, pem, is_app):
    plist = (bundle / 'Info.plist').read_bytes()
    info = plistlib.loads(plist)
    require(info['CFBundleIdentifier'] == ('org.example.fixture' if is_app else 'org.example.kit'), 'unexpected bundle ID')
    code = (bundle / ('Example' if is_app else 'ExampleKit')).read_bytes()
    require(code[:4] == bytes.fromhex('cffaedfe'), 'fixture is not a thin 64-bit Mach-O')
    pos, limit = 32, None
    for _ in range(struct.unpack_from('<I', code, 16)[0]):
        cmd, size = struct.unpack_from('<II', code, pos)
        if cmd == 0x1d:
            limit = struct.unpack_from('<I', code, pos + 8)[0]
        require(size >= 8, 'invalid load command')
        pos += size
    require(limit and limit < len(code), 'missing LC_CODE_SIGNATURE')
    signature = code[limit:]
    magic, _, count = struct.unpack_from('>III', signature)
    require(magic == 0xfade0cc0, 'missing superblob')
    blobs = {}
    for i in range(count):
        slot, offset = struct.unpack_from('>II', signature, 12 + 8*i)
        size = struct.unpack_from('>I', signature, offset + 4)[0]
        blobs[slot] = signature[offset:offset+size]
    directory = blobs[0]
    hashes, _, _, pages, code_limit = struct.unpack_from('>5I', directory, 16)
    require(code_limit == limit and directory[36:38] == b'\x20\x02' and directory[39] == 12, 'unexpected CodeDirectory')
    require(pages == (limit + 4095)//4096, 'partial code coverage')
    def check_hash(slot, data):
        start = hashes + slot*32
        require(directory[start:start+32] == hashlib.sha256(data).digest(), f'invalid hash at {bundle.name} slot {slot}')
    for i in range(pages):
        check_hash(i, code[4096*i:min(limit, 4096*(i+1))])
    check_hash(-1, plist)
    resources = (bundle / '_CodeSignature/CodeResources').read_bytes()
    check_hash(-3, resources)
    if is_app:
        check_hash(-5, blobs[5]); check_hash(-7, blobs[7])
        ents = plistlib.loads(blobs[5][8:])
        require(ents['application-identifier'] == 'TESTTEAM.org.example.fixture', 'incorrect signed app ID')
        require(ents['com.apple.developer.team-identifier'] == 'TESTTEAM', 'incorrect signed team')
        check = plistlib.loads(resources)['files2']['message.txt']['hash2']
        require(check == hashlib.sha256((bundle/'message.txt').read_bytes()).digest(), 'wrong resource seal')
    (tmp/'cd').write_bytes(directory)
    (tmp/'cms').write_bytes(blobs[0x10000][8:])
    # -noverify skips CA trust for this self-issued leaf. -nointern restricts
    # signer lookup to our public fixture certificate, not one in the output.
    subprocess.run(['openssl', 'smime', '-verify', '-binary', '-inform', 'DER', '-in', str(tmp/'cms'),
                    '-content', str(tmp/'cd'), '-noverify', '-nointern', '-certfile', str(pem)],
                   check=True, stdout=subprocess.DEVNULL)


def verify(ipa, fixture):
    with tempfile.TemporaryDirectory() as tmp, zipfile.ZipFile(ipa) as z, zipfile.ZipFile(fixture/'input.ipa') as source:
        tmp = Path(tmp)
        app_path = 'Payload/Example.app'
        fw_path = app_path + '/Frameworks/ExampleKit.framework'
        # Extract only allowlisted files with a bounded aggregate. No executable
        # is launched and no profile or test certificate is trusted/installed.
        required = set(source.namelist()) | {app_path+'/embedded.mobileprovision', app_path+'/_CodeSignature/CodeResources', fw_path+'/_CodeSignature/CodeResources'}
        files = [entry for entry in z.infolist() if not entry.is_dir()]
        require({f.filename for f in files} == required and len(files) == len(required), 'fixture inventory changed')
        require(sum(f.file_size for f in files) < 8*1024*1024, 'fixture output exceeds budget')
        for name in required:
            require(not Path(name).is_absolute() and '..' not in Path(name).parts, 'invalid fixture path')
            target = tmp/name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(z.read(name))
            if name in {app_path+'/Example', fw_path+'/ExampleKit'}:
                require(z.getinfo(name).external_attr >> 16 & 0o111, 'archive lost executable mode')
                target.chmod(0o755)
        app = tmp/app_path
        require((app/'embedded.mobileprovision').read_bytes() == (fixture/'fixture.mobileprovision').read_bytes(), 'wrong embedded profile')
        pem = tmp/'leaf.pem'
        subprocess.run(['openssl', 'x509', '-inform', 'DER', '-in', str(fixture/'leaf.der'), '-out', str(pem)], check=True)
        verify_code(tmp/fw_path, tmp, pem, False)
        verify_code(app, tmp, pem, True)
        if sys.platform == 'darwin':
            for code in [tmp/fw_path, app]:
                subprocess.run(['codesign', '--verify', '--strict', '--deep', str(code)], check=True)
        (app/'message.txt').write_text('Modified resource\n')
        try:
            verify_code(app, tmp, pem, True)
        except ValueError as error:
            require(str(error) == 'wrong resource seal', 'unexpected negative control')
        else:
            raise ValueError('modified resource accepted')
        print('Verified synthetic signed IPA SHA-256: ' + hashlib.sha256(ipa.read_bytes()).hexdigest())
        print('PASS: expected inventory, profile, identifiers, code pages, seals and CMS for app + framework; modified resource rejected')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('ipa_or_attachments', type=Path)
    parser.add_argument('fixture', type=Path)
    args = parser.parse_args()
    ipa = args.ipa_or_attachments
    if ipa.is_dir():
        matches = [f for f in ipa.rglob('*') if f.is_file() and zipfile.is_zipfile(f)]
        require(len(matches) == 1, 'expected one signed IPA XCTest attachment')
        ipa = matches[0]
    verify(ipa, args.fixture)
