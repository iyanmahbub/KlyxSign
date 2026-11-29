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
    # Freestanding, no Apple SDK or framework dependency for these two symbols.
    cc=${MACHO_CLANG:-clang}; ld=${MACHO_LD:-ld64.lld}
    "$cc" -target arm64-apple-ios16.0 -ffreestanding -c main.c -o main.o
    "$cc" -target arm64-apple-ios16.0 -ffreestanding -c example.c -o example.o
    "$ld" -arch arm64 -platform_version ios 16.0 16.0 -e _main -no_adhoc_codesign main.o -o "$app/Example"
    "$ld" -arch arm64 -platform_version ios 16.0 16.0 -dylib -no_adhoc_codesign -install_name @rpath/ExampleKit.framework/ExampleKit example.o -o "$fw/ExampleKit"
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
