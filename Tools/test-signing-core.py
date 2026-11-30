#!/usr/bin/env python3
"""Exercise the first-party Core/KlyxMachO C11 signing pipeline, including KlyxZip.

Compiles `Core/KlyxMachO/{KlyxMachO.c,KlyxZip.c}` with `-std=c11 -Wall -Wextra -Werror`,
unpacks the disposable ARM64 IPA fixture, seals nested `ExampleKit.framework` and root
`Example.app` (`CodeResources` v1+v2, `CodeDirectory` v20400, CoreEntitlements DER v1,
and detached RFC 5652 CMS `SignedData`), embeds `__LINKEDIT` signatures via
`klyx_macho_prepare_slice_signature` / `klyx_macho_write_superblob`, repacks via
`klyx_zip_create`, and verifies with `Tools/verify-signing-fixture.py`.
"""
import ctypes as c
import hashlib
import os
from pathlib import Path
import plistlib
import struct
import subprocess
import sys
import tempfile

TOOLS = Path(__file__).resolve().parent
MACHO_DIR = TOOLS.parent / 'Core' / 'KlyxMachO'


def der_len(n: int) -> bytes:
    if n < 0x80:
        return bytes([n])
    raw = n.to_bytes((n.bit_length() + 7) // 8, 'big')
    return bytes([0x80 | len(raw)]) + raw


def der_tlv(tag: int, body: bytes) -> bytes:
    return bytes([tag]) + der_len(len(body)) + body


def der_int(val: int) -> bytes:
    raw = val.to_bytes(max(1, (val.bit_length() + 8) // 8), 'big', signed=True)
    return der_tlv(0x02, raw)


def der_oid(dotted: str) -> bytes:
    arcs = [int(x) for x in dotted.split('.')]
    out = bytearray([arcs[0] * 40 + arcs[1]])
    for arc in arcs[2:]:
        chunks = [arc & 0x7F]
        arc >>= 7
        while arc:
            chunks.append(0x80 | (arc & 0x7F))
            arc >>= 7
        out.extend(reversed(chunks))
    return der_tlv(0x06, bytes(out))


def encode_der_entitlements(entitlements: dict) -> bytes:
    entries = []
    for key in sorted(entitlements.keys()):
        k_tlv = der_tlv(0x0C, key.encode('utf-8'))
        val = entitlements[key]
        if isinstance(val, bool):
            v_tlv = der_tlv(0x01, b'\xff' if val else b'\x00')
        elif isinstance(val, int):
            v_tlv = der_int(val)
        elif isinstance(val, str):
            v_tlv = der_tlv(0x0C, val.encode('utf-8'))
        elif isinstance(val, list):
            v_tlv = der_tlv(0x30, b''.join(der_tlv(0x0C, str(i).encode('utf-8')) for i in val))
        else:
            continue
        entries.append(der_tlv(0x30, k_tlv + v_tlv))
    root = der_tlv(0x70, der_int(1) + der_tlv(0x31, b''.join(entries)))
    return struct.pack('>II', 0xFADE7172, 8 + len(root)) + root


def next_der_tlv(buf: bytes, pos: int) -> tuple[int, bytes, bytes, int]:
    tag = buf[pos]
    lb = buf[pos + 1]
    if lb < 0x80:
        hlen, blen = 2, lb
    else:
        nbytes = lb & 0x7F
        hlen = 2 + nbytes
        blen = int.from_bytes(buf[pos + 2:pos + hlen], 'big')
    end = pos + hlen + blen
    return tag, buf[pos:end], buf[pos + hlen:end], end


def build_cms_signed_data(cd_bytes: bytes, leaf_der: bytes, key_pem_path: Path) -> bytes:
    _, _, cert_body, _ = next_der_tlv(leaf_der, 0)
    _, _, tbs_body, _ = next_der_tlv(cert_body, 0)
    pos = 0
    tag0, tlv0, _, pos = next_der_tlv(tbs_body, pos)
    if tag0 == 0xA0:
        _, serial_tlv, _, pos = next_der_tlv(tbs_body, pos)
    else:
        serial_tlv = tlv0
    _, _, _, pos = next_der_tlv(tbs_body, pos)
    _, issuer_tlv, _, _ = next_der_tlv(tbs_body, pos)
    sid = der_tlv(0x30, issuer_tlv + serial_tlv)

    oid_data = der_oid('1.2.840.113549.1.7.1')
    oid_signed_data = der_oid('1.2.840.113549.1.7.2')
    oid_sha256 = der_oid('2.16.840.1.101.3.4.2.1')
    oid_rsa = der_oid('1.2.840.113549.1.1.1')
    oid_ct = der_oid('1.2.840.113549.1.9.3')
    oid_md = der_oid('1.2.840.113549.1.9.4')

    sha256_alg = der_tlv(0x30, oid_sha256 + b'\x05\x00')
    rsa_alg = der_tlv(0x30, oid_rsa + b'\x05\x00')

    cd_sha256 = hashlib.sha256(cd_bytes).digest()
    attr_ct = der_tlv(0x30, oid_ct + der_tlv(0x31, oid_data))
    attr_md = der_tlv(0x30, oid_md + der_tlv(0x31, der_tlv(0x04, cd_sha256)))
    attrs = sorted([attr_ct, attr_md])
    attrs_body = b''.join(attrs)
    sig = subprocess.run(
        ['openssl', 'dgst', '-sha256', '-sign', str(key_pem_path)],
        input=der_tlv(0x31, attrs_body),
        check=True,
        capture_output=True
    ).stdout

    signer_info = der_tlv(
        0x30,
        der_int(1) + sid + sha256_alg + der_tlv(0xA0, attrs_body) + rsa_alg + der_tlv(0x04, sig)
    )
    signed_data = der_tlv(
        0x30,
        der_int(1) + der_tlv(0x31, sha256_alg) + der_tlv(0x30, oid_data) +
        der_tlv(0xA0, leaf_der) + der_tlv(0x31, signer_info)
    )
    return der_tlv(0x30, oid_signed_data + der_tlv(0xA0, signed_data))


def inspect_macho_exec_seg(macho_prefix: bytes) -> tuple[int, int, int]:
    if len(macho_prefix) < 32:
        return (0, 0, 0)
    magic, _, _, filetype, ncmds, _, _, _ = struct.unpack_from('<IIIIIIII', macho_prefix, 0)
    if magic != 0xFEEDFACF:
        return (0, 0, 0)
    off = 32
    for _ in range(ncmds):
        if off + 8 > len(macho_prefix):
            break
        cmd, cmdsize = struct.unpack_from('<II', macho_prefix, off)
        if cmd == 0x19 and off + 72 <= len(macho_prefix):  # LC_SEGMENT_64
            segname = macho_prefix[off + 8:off + 24].split(b'\x00', 1)[0]
            if segname == b'__TEXT':
                fileoff, filesize = struct.unpack_from('<QQ', macho_prefix, off + 40)
                return (fileoff, filesize, 1 if filetype == 2 else 0)
        if cmdsize < 8:
            break
        off += cmdsize
    return (0, 0, 1 if filetype == 2 else 0)


def build_superblob(macho_prefix: bytes, identifier: str, team_id: str,
                    info_plist: bytes, code_resources: bytes,
                    entitlements_dict: dict | None, leaf_der: bytes, key) -> bytes:
    code_limit = len(macho_prefix)
    pages = (code_limit + 4095) // 4096
    req_blob = struct.pack('>III', 0xFADE0C01, 12, 0)

    if entitlements_dict is not None:
        xml_raw = plistlib.dumps(entitlements_dict, fmt=plistlib.FMT_XML)
        xml_blob = struct.pack('>II', 0xFADE7171, 8 + len(xml_raw)) + xml_raw
        der_blob = encode_der_entitlements(entitlements_dict)
        specials = [
            hashlib.sha256(der_blob).digest(),   # -7
            b'\x00' * 32,                        # -6
            hashlib.sha256(xml_blob).digest(),   # -5
            b'\x00' * 32,                        # -4
            hashlib.sha256(code_resources).digest(),  # -3
            hashlib.sha256(req_blob).digest(),   # -2
            hashlib.sha256(info_plist).digest(), # -1
        ]
    else:
        xml_blob = der_blob = None
        specials = [
            hashlib.sha256(code_resources).digest(),  # -3
            hashlib.sha256(req_blob).digest(),        # -2
            hashlib.sha256(info_plist).digest(),      # -1
        ]

    n_special = len(specials)
    ident_bytes = identifier.encode('utf-8') + b'\x00'
    team_bytes = team_id.encode('utf-8') + b'\x00'
    ident_off = 88
    team_off = ident_off + len(ident_bytes)
    hash_off = team_off + len(team_bytes) + n_special * 32
    page_hashes = [
        hashlib.sha256(macho_prefix[i * 4096:min(code_limit, (i + 1) * 4096)]).digest()
        for i in range(pages)
    ]
    exec_seg_base, exec_seg_limit, exec_seg_flags = inspect_macho_exec_seg(macho_prefix)
    cd_len = hash_off + pages * 32
    cd_hdr = struct.pack(
        '>IIIIIIIIIBBBBIIIIQQQQ',
        0xFADE0C02, cd_len, 0x20400, 0, hash_off, ident_off, n_special, pages, code_limit,
        32, 2, 0, 12, 0, 0, team_off, 0,
        0, exec_seg_base, exec_seg_limit, exec_seg_flags
    )
    cd = cd_hdr + ident_bytes + team_bytes + b''.join(specials) + b''.join(page_hashes)
    cms_der = build_cms_signed_data(cd, leaf_der, key)
    cms_blob = struct.pack('>II', 0xFADE0B01, 8 + len(cms_der)) + cms_der

    slots = [(0, cd), (2, req_blob)]
    if xml_blob is not None and der_blob is not None:
        slots.extend([(5, xml_blob), (7, der_blob)])
    slots.append((0x10000, cms_blob))

    idx_size = 12 + 8 * len(slots)
    cur = idx_size
    index_entries = []
    payloads = []
    for slot_type, blob in slots:
        index_entries.append(struct.pack('>II', slot_type, cur))
        payloads.append(blob)
        cur += len(blob)
    return struct.pack('>III', 0xFADE0CC0, cur, len(slots)) + b''.join(index_entries) + b''.join(payloads)


NESTED_CODE_DIRS = (
    'Frameworks/', 'SharedFrameworks/', 'PlugIns/', 'Plug-ins/', 'PlugInKit/',
    'XPCServices/', 'Helpers/', 'MacOS/',
)


def seal_bundle_resources(bundle: Path, exec_name: str, nested_cdhashes: dict[str, bytes]) -> bytes:
    files1, files2 = {}, {}
    for item in sorted(bundle.rglob('*')):
        rel = item.relative_to(bundle).as_posix()
        if rel == exec_name or rel == '_CodeSignature' or rel.startswith('_CodeSignature/'):
            continue
        if rel in ('Info.plist', 'PkgInfo') or rel == '.DS_Store' or rel.endswith('/.DS_Store'):
            continue
        if rel.endswith('.lproj/locversion.plist'):
            continue
        if item.is_symlink():
            if not rel.startswith(NESTED_CODE_DIRS):
                files2[rel] = {'symlink': os.readlink(item)}
            continue
        if item.is_file():
            raw = item.read_bytes()
            is_opt_lproj = ('.lproj/' in rel) and not rel.startswith('Base.lproj/')
            if is_opt_lproj:
                files1[rel] = {'hash': hashlib.sha1(raw).digest(), 'optional': True}
            else:
                files1[rel] = hashlib.sha1(raw).digest()
            if rel.startswith(NESTED_CODE_DIRS):
                continue
            if is_opt_lproj:
                files2[rel] = {'hash2': hashlib.sha256(raw).digest(), 'optional': True}
            else:
                files2[rel] = {'hash2': hashlib.sha256(raw).digest()}
    for rel, cdhash20 in sorted(nested_cdhashes.items()):
        files2[rel] = {'cdhash': cdhash20, 'requirement': f'cdhash H"{cdhash20.hex()}"'}
    rules1 = {
        '^': True,
        '^.*\\.lproj/': {'optional': True, 'weight': 1000.0},
        '^.*\\.lproj/locversion.plist$': {'omit': True, 'weight': 1100.0},
        '^Base\\.lproj/': {'weight': 1010.0},
        '^version.plist$': True,
    }
    rules2 = {
        '.*\\.dSYM($|/)': {'weight': 11.0},
        '^(.*/)?\\.DS_Store$': {'omit': True, 'weight': 2000.0},
        '^(Frameworks|SharedFrameworks|PlugIns|Plug-ins|XPCServices|Helpers|MacOS|Library/(Automator|Spotlight|LoginItems))/': {
            'nested': True,
            'weight': 10.0,
        },
        '^.*': True,
        '^.*\\.lproj/': {'optional': True, 'weight': 1000.0},
        '^.*\\.lproj/locversion.plist$': {'omit': True, 'weight': 1100.0},
        '^Base\\.lproj/': {'weight': 1010.0},
        '^Info\\.plist$': {'omit': True, 'weight': 20.0},
        '^PkgInfo$': {'omit': True, 'weight': 20.0},
        '^embedded\\.provisionprofile$': {'weight': 20.0},
        '^version\\.plist$': {'weight': 20.0},
    }
    cr_dir = bundle / '_CodeSignature'
    cr_dir.mkdir(exist_ok=True)
    cr_bytes = plistlib.dumps({'files': files1, 'files2': files2, 'rules': rules1, 'rules2': rules2}, fmt=plistlib.FMT_XML)
    (cr_dir / 'CodeResources').write_bytes(cr_bytes)
    return cr_bytes


def sign_single_macho(lib, binary: Path, identifier: str, team_id: str,
                      info_plist: bytes, code_resources: bytes,
                      entitlements_dict: dict | None, leaf_der: bytes, key) -> bytes:
    # Two-pass exact sizing: measure superblob size first, then re-hash prepared prefix
    raw_init = binary.read_bytes()
    dummy_sb = build_superblob(raw_init, identifier, team_id, info_plist, code_resources, entitlements_dict, leaf_der, key)
    sb_len = len(dummy_sb)

    prepared = c.POINTER(c.c_uint8)()
    code_limit = c.c_size_t()
    total_size = c.c_size_t()
    rc = lib.klyx_harness_prepare_file(
        os.fsencode(binary), sb_len, c.byref(prepared), c.byref(code_limit), c.byref(total_size)
    )
    if rc != 0:
        raise RuntimeError(f'klyx_harness_prepare_file failed: {rc}')
    try:
        prefix = c.string_at(prepared, code_limit.value)
        final_sb = build_superblob(prefix, identifier, team_id, info_plist, code_resources, entitlements_dict, leaf_der, key)
        if len(final_sb) != sb_len:
            # Re-prepare once if DER signature length varied by 1 byte
            lib.klyx_macho_free(prepared)
            prepared = c.POINTER(c.c_uint8)()
            sb_len = len(final_sb)
            rc = lib.klyx_harness_prepare_file(
                os.fsencode(binary), sb_len, c.byref(prepared), c.byref(code_limit), c.byref(total_size)
            )
            if rc != 0:
                raise RuntimeError(f'klyx_harness_prepare_file (pass 2) failed: {rc}')
            prefix = c.string_at(prepared, code_limit.value)
            final_sb = build_superblob(prefix, identifier, team_id, info_plist, code_resources, entitlements_dict, leaf_der, key)
        rc = lib.klyx_harness_commit_file(
            os.fsencode(binary), prepared, total_size.value, code_limit.value, final_sb, len(final_sb)
        )
        if rc != 0:
            raise RuntimeError(f'klyx_harness_commit_file failed: {rc}')
        binary.chmod(0o755)
        # Slot 0 is first in SuperBlob; extract CodeDirectory to return 20-byte cdhash
        cd_off = struct.unpack_from('>I', final_sb, 16)[0]
        cd_sz = struct.unpack_from('>I', final_sb, cd_off + 4)[0]
        return hashlib.sha256(final_sb[cd_off:cd_off + cd_sz]).digest()[:20]
    finally:
        if prepared:
            lib.klyx_macho_free(prepared)


def run(work: Path) -> None:
    fixture = work / 'fixture'
    subprocess.run([str(TOOLS / 'make-signing-fixture.sh'), str(fixture)], check=True)

    shared = work / 'klyx_core.so'
    subprocess.run([
        'cc', '-std=c11', '-Wall', '-Wextra', '-Werror', '-shared', '-fPIC',
        f'-I{MACHO_DIR}',
        str(TOOLS / 'signing-fixture-harness.c'),
        str(MACHO_DIR / 'KlyxMachO.c'),
        str(MACHO_DIR / 'KlyxZip.c'),
        '-lz', '-o', str(shared)
    ], check=True)

    lib = c.CDLL(str(shared))
    lib.klyx_zip_extract.argtypes = [c.c_char_p, c.c_char_p, c.c_void_p, c.c_void_p, c.c_char_p, c.c_size_t]
    lib.klyx_zip_extract.restype = c.c_int
    lib.klyx_zip_create.argtypes = [c.c_char_p, c.c_char_p, c.c_int, c.c_void_p, c.c_void_p, c.c_char_p, c.c_size_t]
    lib.klyx_zip_create.restype = c.c_int
    lib.klyx_harness_prepare_file.argtypes = [
        c.c_char_p, c.c_size_t, c.POINTER(c.POINTER(c.c_uint8)), c.POINTER(c.c_size_t), c.POINTER(c.c_size_t)
    ]
    lib.klyx_harness_prepare_file.restype = c.c_int
    lib.klyx_harness_commit_file.argtypes = [
        c.c_char_p, c.POINTER(c.c_uint8), c.c_size_t, c.c_size_t, c.c_char_p, c.c_size_t
    ]
    lib.klyx_harness_commit_file.restype = c.c_int
    lib.klyx_macho_free.argtypes = [c.c_void_p]
    lib.klyx_macho_free.restype = None

    err = c.create_string_buffer(512)
    tree = work / 'tree'
    if lib.klyx_zip_extract(os.fsencode(fixture / 'input.ipa'), os.fsencode(tree), None, None, err, 512) != 0:
        raise RuntimeError(err.value.decode())

    key_pem = work / 'key.pem'
    subprocess.run([
        'openssl', 'pkcs12', '-in', str(fixture / 'fixture.p12'),
        '-nocerts', '-nodes', '-passin', 'pass:test-only', '-out', str(key_pem)
    ], check=True)
    key = key_pem
    leaf_der = (fixture / 'leaf.der').read_bytes()
    profile_bytes = (fixture / 'fixture.mobileprovision').read_bytes()

    app = tree / 'Payload' / 'Example.app'
    fw = app / 'Frameworks' / 'ExampleKit.framework'

    # 1. Sign nested framework inside-out
    fw_cr = seal_bundle_resources(fw, 'ExampleKit', {})
    fw_cdhash = sign_single_macho(
        lib, fw / 'ExampleKit', 'org.example.kit', 'TESTTEAM',
        (fw / 'Info.plist').read_bytes(), fw_cr, None, leaf_der, key
    )

    # 2. Embed mobileprovision, rewrite bundle ID, seal app resources, sign app
    (app / 'embedded.mobileprovision').write_bytes(profile_bytes)
    app_info = plistlib.loads((app / 'Info.plist').read_bytes())
    app_info['CFBundleIdentifier'] = 'org.example.fixture'
    app_plist_bytes = plistlib.dumps(app_info, fmt=plistlib.FMT_XML)
    (app / 'Info.plist').write_bytes(app_plist_bytes)

    start = profile_bytes.index(b'<?xml')
    end = profile_bytes.index(b'</plist>', start) + len(b'</plist>')
    prof_plist = plistlib.loads(profile_bytes[start:end])
    entitlements = dict(prof_plist['Entitlements'])
    entitlements['application-identifier'] = 'TESTTEAM.org.example.fixture'

    app_cr = seal_bundle_resources(app, 'Example', {'Frameworks/ExampleKit.framework': fw_cdhash})
    sign_single_macho(
        lib, app / 'Example', 'org.example.fixture', 'TESTTEAM',
        app_plist_bytes, app_cr, entitlements, leaf_der, key
    )

    ipa = work / 'signed.ipa'
    if lib.klyx_zip_create(os.fsencode(tree), os.fsencode(ipa), 6, None, None, err, 512) != 0:
        raise RuntimeError(err.value.decode())

    subprocess.run([sys.executable, str(TOOLS / 'verify-signing-fixture.py'), str(ipa), str(fixture)], check=True)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as directory:
        run(Path(directory))
