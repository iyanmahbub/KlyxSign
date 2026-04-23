#!/bin/bash
# Generate disposable material only in a test workspace. Never use production
# credentials or install this self-issued profile on a phone.
set -euo pipefail
out=$1
mkdir -p "$out"
out=$(cd "$out" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
app=Payload/Example.app
fw="$app/Frameworks/ExampleKit.framework"
mkdir -p "$fw"
printf 'int main(void) { return 0; }\n' > main.c
printf 'int example(void) { return 7; }\n' > example.c
if [[ $(uname -s) == Darwin ]]; then
    sdk=$(xcrun --sdk iphoneos --show-sdk-path)
    cc=(xcrun --sdk iphoneos clang -target arm64-apple-ios16.0 -isysroot "$sdk" -Wl,-no_adhoc_codesign)
    "${cc[@]}" main.c -o "$app/Example"
    "${cc[@]}" -dynamiclib -install_name @rpath/ExampleKit.framework/ExampleKit example.c -o "$fw/ExampleKit"
else
    cc=${MACHO_CLANG:-clang}; ld=${MACHO_LD:-ld64.lld}
    if command -v "$cc" >/dev/null 2>&1 && command -v "$ld" >/dev/null 2>&1; then
        "$cc" -target arm64-apple-ios16.0 -ffreestanding -c main.c -o main.o
        "$cc" -target arm64-apple-ios16.0 -ffreestanding -c example.c -o example.o
        "$ld" -arch arm64 -platform_version ios 16.0 16.0 -e _main -no_adhoc_codesign main.o -o "$app/Example"
        "$ld" -arch arm64 -platform_version ios 16.0 16.0 -dylib -no_adhoc_codesign -install_name @rpath/ExampleKit.framework/ExampleKit example.o -o "$fw/ExampleKit"
    else
        python3 - "$app/Example" "$fw/ExampleKit" <<'MACHO_PY'
from pathlib import Path
import os, struct, sys

def emit_arm64_macho(out_path: Path, is_dylib: bool) -> None:
    page = 0x4000
    cmds = []
    if not is_dylib:
        cmds.append(struct.pack('<II16sQQQQIIII', 0x19, 72, b'__PAGEZERO\x00\x00\x00\x00\x00\x00', 0, 0x100000000, 0, 0, 0, 0, 0, 0))
    text_vm = 0 if is_dylib else 0x100000000
    sect = struct.pack('<16s16sQQIIIIIIII', b'__text\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00', b'__TEXT\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00',
                       text_vm + 0x800, 8, 0x800, 2, 0, 0, 0x80000400, 0, 0, 0)
    cmds.append(struct.pack('<II16sQQQQIIII', 0x19, 72 + 80, b'__TEXT\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00',
                            text_vm, page, 0, page, 5, 5, 1, 0) + sect)
    cmds.append(struct.pack('<II16sQQQQIIII', 0x19, 72, b'__LINKEDIT\x00\x00\x00\x00\x00\x00',
                            text_vm + page, page, page, 16, 1, 1, 0, 0))
    if is_dylib:
        iname = b'@rpath/ExampleKit.framework/ExampleKit\x00'
        pad = (8 - ((24 + len(iname)) % 8)) % 8
        cmds.append(struct.pack('<IIIIII', 0x0D, 24 + len(iname) + pad, 24, 2, 0x10000, 0x10000) + iname + b'\x00' * pad)
    else:
        cmds.append(struct.pack('<IIQQ', 0x80000028, 24, 0x800, 0))
    cmd_blob = b''.join(cmds)
    hdr = struct.pack('<IIIIIIII', 0xFEEDFACF, 0x0100000C, 0, 6 if is_dylib else 2, len(cmds), len(cmd_blob), 0x00200085, 0)
    buf = bytearray(page + 16)
    buf[:32] = hdr
    buf[32:32 + len(cmd_blob)] = cmd_blob
    buf[0x800:0x808] = struct.pack('<II', 0x52800000, 0xD65F03C0)  # mov w0, #0; ret
    out_path.write_bytes(bytes(buf))
    os.chmod(out_path, 0o755)

emit_arm64_macho(Path(sys.argv[1]), False)
emit_arm64_macho(Path(sys.argv[2]), True)
MACHO_PY
    fi
fi
# Use a code-signing end-entity, not OpenSSL's default CA certificate.
# This is a disposable self-issued test leaf, not an Apple identity; never
# install a trust anchor or change system policy to make this test pass.
cat > fixture.cnf <<'EOF'
[req]
distinguished_name = subject
prompt = no
x509_extensions = leaf
[subject]
CN = Fixture
OU = TESTTEAM
O = KlyxSign tests
[leaf]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
EOF
openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 2 -config fixture.cnf \
    -keyout key.pem -out cert.pem >/dev/null 2>&1
openssl x509 -in cert.pem -outform DER -out "$out/leaf.der"
openssl pkcs12 -export -inkey key.pem -in cert.pem -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES \
    -macalg sha1 -passout pass:test-only -out "$out/fixture.p12"
python3 - "$out" <<'PY'
from datetime import datetime, timedelta, timezone
from pathlib import Path
import plistlib, sys, zipfile
out = Path(sys.argv[1]); app = Path('Payload/Example.app'); fw = app/'Frameworks/ExampleKit.framework'
for root, exe, bundle, kind in [(app, 'Example', 'org.example.fixture', 'APPL'), (fw, 'ExampleKit', 'org.example.kit', 'FMWK')]:
    (root/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleIdentifier=bundle, CFBundleExecutable=exe,
        CFBundlePackageType=kind, CFBundleShortVersionString='1.2', CFBundleVersion='42', CFBundleName=exe)))
(app/'message.txt').write_text('Original sealed content\n')
now = datetime.now(timezone.utc).replace(tzinfo=None)
Path('profile.plist').write_bytes(plistlib.dumps(dict(Name='Local fixture only', TeamIdentifier=['TESTTEAM'],
    CreationDate=now-timedelta(days=1), ExpirationDate=now+timedelta(days=1), ProvisionedDevices=['fixture-device'],
    Entitlements={'application-identifier':'TESTTEAM.*', 'com.apple.developer.team-identifier':'TESTTEAM', 'get-task-allow':True},
    DeveloperCertificates=[(out/'leaf.der').read_bytes()])))
with zipfile.ZipFile(out/'input.ipa', 'w', zipfile.ZIP_DEFLATED) as z:
    for path in app.rglob('*'):
        if path.is_file(): z.write(path)
    z.writestr('fixture-note.txt', 'Outside Payload; must survive routed signing.')
PY
openssl smime -sign -binary -nodetach -in profile.plist -signer cert.pem -inkey key.pem \
    -outform DER -out "$out/fixture.mobileprovision"
