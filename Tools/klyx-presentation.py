"""
klyx-presentation.py -- align user-facing strings and internal identifiers in the
engine trees with this app's identity.

Run after Tools/klyx-prepare.sh applies the structural patches, and again after any
re-vendor: `Engines/` is checked in verbatim, so every change this script makes is
lost when those directories are replaced. Idempotent; a second run reports "ok" for
every step and exits 0.

WHY THIS IS A SCRIPT AND NOT A MANUAL EDIT
------------------------------------------
Engines/README.md requires that deltas to third-party code are scripted and
documented, so a re-vendor can be reproduced and reviewed. This file is that record.

WHAT IT CHANGES
---------------
Only what a user can see, or what has to stay consistent with this app's own
identity:

  * Localizable.xcstrings values
  * InfoPlist.strings CFBundleName across the bundled bplists
  * signer-UI *Localizable.strings* key *and* value: there the key is the English
    source string, so patching one without the other breaks every lookup
  * signer-UI Swift string literals
  * two .loc strings with no catalogue entry
  * internal-but-invisible identifiers that would otherwise stay wrong:
    keychain service, security-framework key tags, profile identifiers,
    preference key, Notification.Name, GCD queue labels

WHAT IT DOES NOT CHANGE, ON PURPOSE
-----------------------------------
  * copyright headers, LICENSE files, author credits
  * upstream URLs -- attribution stays clickable
  * xcstrings *keys* and the `lc.*` namespace -- they are lookup identifiers and
    339 catalogued strings resolve through them
  * C symbols, ObjC class names, file names, directory layout
  * on-disk directory names and Info.plist keys such as "PrimaryLiveContainerTeamId"
  * "livecontainer-launch" URL host -- an internal routing token, not a brand
  * the upstream Cloudflare worker that is the default manifest service
"""

import glob
import json
import os
import plistlib
import re
import sys

BRAND = "KlyxSign"
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
APPLY = "--check" not in sys.argv

changed = []


def P(*parts):
    return os.path.join(ROOT, *parts)


def announce(kind, path, n):
    changed.append((kind, os.path.relpath(path, ROOT), n))


# ---------------------------------------------------------------- xcstrings
# Values only. Order matters: the numbered and plural forms must be handled
# before the bare name, or a second pass yields a doubled suffix.
def catalog_values():
    path = P("Engines/KlyxSandbox/Resources/Localizable.xcstrings")
    if not os.path.exists(path):
        return
    db = json.loads(open(path, encoding="utf-8").read())
    rules = [("LiveContainer2", BRAND + " 2"),
             ("LiveContainers", BRAND + "s"),
             ("LiveContainer", BRAND)]
    n = 0
    for entry in db.get("strings", {}).values():
        for unit in entry.get("localizations", {}).values():
            su = unit.get("stringUnit")
            if not su or "value" not in su:
                continue
            new = su["value"]
            for old, rep in rules:
                new = new.replace(old, rep)
            if new != su["value"]:
                su["value"] = new
                n += 1
    if n:
        announce("xcstrings values", path, n)
        if APPLY:
            # Byte-exact round trip for the file as shipped: 2-space indent,
            # " : " separator, no trailing newline. Verified, not assumed.
            with open(path, "w", encoding="utf-8") as fh:
                fh.write(json.dumps(db, indent=2, ensure_ascii=False,
                                    separators=(",", " : ")))


# ------------------------------------------- InfoPlist.strings (binary plists)
def bplist_names():
    for path in glob.glob(P("Engines/**/InfoPlist.strings"), recursive=True):
        try:
            db = plistlib.load(open(path, "rb"))
        except Exception:
            continue  # plain-text .strings, handled below
        n = 0
        # Keyed on CFBundleName deliberately: upstream only carries that key, and
        # blanking every string would also wipe the NSLocalNetworkUsageDescription
        # that merge_localizations adds for the eight shared languages.
        if isinstance(db.get("CFBundleName"), str) and db["CFBundleName"] != BRAND:
            db["CFBundleName"] = BRAND
            n += 1
        if n:
            announce("InfoPlist.strings (bplist)", path, n)
            if APPLY:
                with open(path, "wb") as fh:
                    plistlib.dump(db, fh, fmt=plistlib.FMT_BINARY)


# --------------------------------------------- Localizable.strings / .strings
PRODUCT_RULES = [("SayoSign Desktop", BRAND + " Desktop"),
                 ("SayoSign", BRAND)]


def strings_files():
    for path in glob.glob(P("Engines/**/*.lproj/*.strings"), recursive=True):
        try:
            raw = open(path, encoding="utf-8").read()
        except UnicodeDecodeError:
            continue
        if "SayoSign" not in raw:
            continue
        out, n = [], 0
        for line in raw.split("\n"):
            if "SayoSign" in line and "://" not in line:
                for old, rep in PRODUCT_RULES:
                    line = line.replace(old, rep)
                n += 1
            out.append(line)
        if n:
            announce(".strings", path, n)
            if APPLY:
                with open(path, "w", encoding="utf-8") as fh:
                    fh.write("\n".join(out))


# ------------------------------------------------------------ Swift literals
LITERAL = re.compile(r'"([^"\\\n]*(?:\\.[^"\\\n]*)*)"')
SKIP = {"SayoSignApp.swift", "main.swift"}  # excluded from the app target


def swift_literals():
    for path in glob.glob(P("Engines/KlyxSignerUI/Sources/*.swift")):
        if os.path.basename(path) in SKIP:
            continue
        src = open(path, encoding="utf-8").read()
        out, last, n = [], 0, 0
        for m in LITERAL.finditer(src):
            lit = m.group(1)
            # Never rewrite a URL: that is how the GPL/AGPL attribution stays
            # clickable.
            if "SayoSign" not in lit or "://" in lit or "github.io" in lit:
                continue
            out.append(src[last:m.start(1)])
            out.append(lit.replace("SayoSign", BRAND))
            last = m.end(1)
            n += 1
        out.append(src[last:])
        if n:
            announce("Swift literals", path, n)
            if APPLY:
                with open(path, "w", encoding="utf-8") as fh:
                    fh.write("".join(out))


# ------------------------------------- two display strings with no catalogue key
# KlyxSandbox is not blanket-patched: the engine's name is also an on-disk
# app-group subdirectory (Utilities/Shared.swift:28,31) and an Info.plist key
# ("PrimaryLiveContainerTeamId"). Renaming either breaks existing data.
EXPLICIT = [
    ("Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCUtilsExtensions.swift",
     "No free LiveContainer is available.", "No free KlyxSign is available."),
    ("Engines/KlyxSandbox/LiveContainerSwiftUI/Views/Settings/LCJITLessDiagnoseView.swift",
     'Text("LiveContainer Entitlements".loc)', 'Text("KlyxSign Entitlements".loc)'),
]


def explicit_strings():
    for rel, old, new in EXPLICIT:
        path = P(rel)
        if not os.path.exists(path):
            continue
        src = open(path, encoding="utf-8").read()
        n = src.count(old)
        if n:
            announce("explicit display string", path, n)
            if APPLY:
                open(path, "w", encoding="utf-8").write(src.replace(old, new))


# ------------------------------------------------ correctness, not cosmetics
# Each of these was found by following an identity change into the code that
# consumes it. They are listed in README.md under Known gaps.
FIXES = [
    # The UDID round trip posted sayosign://udid while handleOpen still tested for
    # that scheme. Both ends now use klyxsign://, which is what Config/Info.plist
    # registers.
    ("Engines/KlyxSignerUI/Sources/AppState.swift",
     'if url.scheme == "sayosign" {', 'if url.scheme == "klyxsign" {'),
    ("Engines/KlyxSignerUI/Sources/Installer.swift",
     'URL(string: "sayosign://udid?value=\\(u)")', 'URL(string: "klyxsign://udid?value=\\(u)")'),
    ("Engines/KlyxSignerUI/Sources/Installer.swift",
     "href='sayosign://udid?value=\\(u)'", "href='klyxsign://udid?value=\\(u)'"),
    # +appUrlScheme trusted CFBundleURLTypes[0]. Only true while the app ships
    # exactly one scheme; match our bundle id instead.
    ("Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCUtils.m",
     '''+ (NSString *)appUrlScheme {
    return NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"][0][@"CFBundleURLSchemes"][0];
}''',
     '''+ (NSString *)appUrlScheme {
    // klyx: match on our own bundle id rather than assuming index 0 is ours.
    NSString *bundleID = NSBundle.mainBundle.bundleIdentifier;
    NSArray *urlTypes = NSBundle.mainBundle.infoDictionary[@"CFBundleURLTypes"];
    for (NSDictionary *type in urlTypes) {
        if (![type[@"CFBundleURLName"] isEqualToString:bundleID]) {
            continue;
        }
        NSString *scheme = [type[@"CFBundleURLSchemes"] firstObject];
        if (scheme.length > 0) {
            return scheme;
        }
    }
    return urlTypes.firstObject[@"CFBundleURLSchemes"][0];
}'''),
    # Paths.support already ends in "KlyxSign"; naively joining the display name
    # overlays a second segment. Keep these relative to support.
    ("Engines/KlyxSignerUI/Sources/Container.swift",
     'support.appendingPathComponent("KlyxSign/container-launch.plist")',
     'support.appendingPathComponent("container-launch.plist")'),
    ("Engines/KlyxSignerUI/Sources/Container.swift",
     'support.appendingPathComponent("KlyxSign/container-last-error.txt")',
     'support.appendingPathComponent("container-last-error.txt")'),
]


def apply_fixes():
    for rel, old, new in FIXES:
        path = P(rel)
        if not os.path.exists(path):
            continue
        src = open(path, encoding="utf-8").read()
        if new in src:
            continue
        n = src.count(old)
        if n:
            announce("correctness fix", path, n)
            if APPLY:
                open(path, "w", encoding="utf-8").write(src.replace(old, new))


# ------------------------------------- InfoPlist.strings encoding normalisation
# Xcode 16's CopyStringsFile sniffs the input encoding ("detected encoding of
# input file as Unicode (UTF-8)") and fails binary-plist members of a variant
# group that also contains text members ("no --inputencoding specified and could
# not detect encoding from input file"). The Traditional Chinese variants hit
# this against the signer's text InfoPlist.strings, one language at a time as
# earlier failures masked later ones. Store every sandbox InfoPlist.strings as
# UTF-8 text: uniform, and what the signer's own copies use. Idempotent: the
# text form is skipped on re-runs (plistlib cannot parse it), and a re-vendor
# re-converts from the upstream bplists (bplist_names has set CFBundleName by
# the time this runs).
TEXT_INFOPLIST_GLOB = "Engines/KlyxSandbox/Resources/*.lproj/InfoPlist.strings"
STRINGS_PAIR = re.compile(r'^\s*"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;')
STRINGS_ESCAPES = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\"}


def strings_unescape(value):
    return re.sub(r"\\(.)", lambda m: STRINGS_ESCAPES.get(m.group(1), m.group(0)), value)


def strings_escape(value):
    return str(value).replace("\\", "\\\\").replace('"', '\\"')


def read_strings_text(raw):
    db = {}
    for line in raw.splitlines():
        m = STRINGS_PAIR.match(line)
        if m:
            db[strings_unescape(m.group(1))] = strings_unescape(m.group(2))
    return db


def write_strings_text(path, db):
    lines = ["/* Localized versions of Info.plist keys */"]
    for key in sorted(db):
        lines.append(f'"{strings_escape(key)}" = "{strings_escape(db[key])}";')
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("\n".join(lines) + "\n")


def text_infoplist():
    for path in sorted(glob.glob(P(TEXT_INFOPLIST_GLOB))):
        raw = open(path, "rb").read()
        if not raw.startswith(b"bplist00"):
            continue
        announce("InfoPlist.strings to text", path, 1)
        if APPLY:
            write_strings_text(path, plistlib.loads(raw))


# ------------------------------------------------- localization reconciliation
# KlyxSandbox and KlyxSignerUI both ship an InfoPlist.strings for these eight
# languages, so two specs copying into the same bundle path is a "Multiple
# commands produce" build error. KlyxSandbox's file carries CFBundleName,
# KlyxSignerUI's carries NSLocalNetworkUsageDescription; rather than drop either
# translation, merge the permission string into the sandbox file, which is then
# the sole owner for that language (excluded in project.yml -- keep the two in
# sync, RepositoryIntegrityTests checks it).
MERGED_LANGUAGES = ["ar", "de", "es", "fr", "it", "ja", "ru", "tr"]


def merge_localizations():
    pattern = re.compile(r'"NSLocalNetworkUsageDescription"\s*=\s*"((?:[^"\\]|\\.)*)";')
    for lang in MERGED_LANGUAGES:
        signer = P(f"Engines/KlyxSignerUI/Resources/{lang}.lproj/InfoPlist.strings")
        sandbox = P(f"Engines/KlyxSandbox/Resources/{lang}.lproj/InfoPlist.strings")
        if not (os.path.exists(signer) and os.path.exists(sandbox)):
            continue
        m = pattern.search(open(signer, encoding="utf-8").read())
        if not m:
            continue
        value = strings_unescape(m.group(1))
        raw = open(sandbox, "rb").read()
        if raw.startswith(b"bplist00"):
            db = plistlib.loads(raw)
        else:
            db = read_strings_text(raw.decode("utf-8"))
        if db.get("NSLocalNetworkUsageDescription") == value:
            continue
        db["NSLocalNetworkUsageDescription"] = value
        announce("InfoPlist.strings merge", sandbox, 1)
        if APPLY:
            # The text form: text_infoplist has converted these files already.
            write_strings_text(sandbox, db)



# --------------------------------------------------------- internal identifiers
# Not visible to a user, but each one seeds from the previous identity and would
# be wrong (or would lose data) if left alone. See NOTICE / README "Known gaps".
IDENTIFIERS = [
    # Keychain: rename the service, keep reading the old one so a device that
    # already imported a certificate does not lose its stored password.
    ("Engines/KlyxSignerUI/Sources/Services.swift",
     '''enum Keychain {
    static let service = "dev.murk.sayosign"
''',
     '''enum Keychain {
    static let service = "com.klyxsign.app"

    /// The previous keychain service. Read once and migrated forward, so a device
    /// that already imported a certificate keeps its password.
    private static let legacyService = "dev.murk.sayosign"
'''),
    ("Engines/KlyxSignerUI/Sources/Services.swift",
     '''    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }''',
     '''    static func get(_ key: String) -> String? {
        if let current = read(key, service: service) { return current }
        guard let legacy = read(key, service: legacyService) else { return nil }
        set(legacy, for: key)
        return legacy
    }

    private static func read(_ key: String, service: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }'''),
    ("Engines/KlyxSignerUI/Sources/Services.swift",
     '''    static func delete(_ key: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
    }''',
     '''    static func delete(_ key: String) {
        for service in [service, legacyService] {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: key]
            SecItemDelete(q as CFDictionary)
        }
    }'''),
    # Key tags for the local CA and install-server leaf key.
    ("Engines/KlyxSignerUI/Sources/Installer.swift",
     'static let caTag = "dev.murk.sayosign.localca"', 'static let caTag = "com.klyxsign.app.localca"'),
    ("Engines/KlyxSignerUI/Sources/Installer.swift",
     'static let leafTag = "dev.murk.sayosign.localhost"', 'static let leafTag = "com.klyxsign.app.localhost"'),
    ("Engines/KlyxSignerUI/Sources/Installer.swift",
     'DispatchQueue(label: "dev.murk.sayosign.server")', 'DispatchQueue(label: "com.klyxsign.app.server")'),
    # Profile identifiers, both visible in Settings > VPN & Device Management.
    ("Engines/KlyxSignerUI/Sources/Installer.swift",
     '"dev.murk.sayosign.localca.cert"', '"com.klyxsign.app.localca.cert"'),
    ("Engines/KlyxSignerUI/Sources/Installer.swift",
     '"dev.murk.sayosign.localca"', '"com.klyxsign.app.localca"'),
    ("Engines/KlyxSignerUI/Sources/Installer.swift",
     '"dev.murk.sayosign.udid"', '"com.klyxsign.app.udid"'),
    # Apple ID keychain key tags and one in-process notification name.
    ("Engines/KlyxSignerUI/Sources/AppleID.swift",
     'Data("dev.murk.sayosign.appleid.\\(id.uuidString)".utf8)',
     'Data("com.klyxsign.app.appleid.\\(id.uuidString)".utf8)'),
    ("Engines/KlyxSignerUI/Sources/AppleID.swift",
     '"dev.murk.sayosign.appleid.key." + h', '"com.klyxsign.app.appleid.key." + h'),
    ("Engines/KlyxSignerUI/Sources/AppleID.swift",
     'Notification.Name("dev.murk.sayosign.udid")', 'Notification.Name("com.klyxsign.app.udid")'),
    # Our own preference key. Pre-release, so a one-time language reset is fine.
    ("Engines/KlyxSignerUI/Sources/Localization.swift",
     'static let storageKey = "sayosign.language"', 'static let storageKey = "klyxsign.language"'),
    # The signer's localization table. Xcode 16 refuses to compile
    # Localizable.xcstrings beside .strings tables of the same name, so
    # Tools/klyx-prepare.sh renames the signer's per-language tables to
    # Signer.strings and LocalizationManager.string(_:) must read the table by
    # that name. One pattern covers both lookup call sites in the method.
    ("Engines/KlyxSignerUI/Sources/Localization.swift",
     'localizedString(forKey: key, value: "\\u{0}", table: nil)',
     'localizedString(forKey: key, value: "\\u{0}", table: "Signer")'),
    # `UserDefaults.lcShared()` is ambiguous to Swift's importer (two
    # NSUserDefaults(LiveContainer) category declarations are visible). The
    # alias stays for RepositoryIntegrityTests; call the canonical
    # +lcSharedDefaults directly instead.
    ("Engines/KlyxSandbox/LiveContainerSwiftUI/Views/AppList/LCAppListView.swift",
     "UserDefaults.lcShared()", "UserDefaults.lcSharedDefaults()"),
    ("Engines/KlyxSandbox/LiveContainerSwiftUI/Views/LCTabView.swift",
     "UserDefaults.lcShared()", "UserDefaults.lcSharedDefaults()"),
    ("Engines/KlyxSandbox/LiveContainerSwiftUI/MultitaskSupport/MultitaskDockView.swift",
     "UserDefaults.lcShared()", "UserDefaults.lcSharedDefaults()"),
    ("Engines/KlyxSandbox/LiveContainerSwiftUI/App/LiveContainerSwiftUIApp.swift",
     "UserDefaults.lcShared()", "UserDefaults.lcSharedDefaults()"),
]


def identifiers():
    for rel, old, new in IDENTIFIERS:
        path = P(rel)
        if not os.path.exists(path):
            continue
        src = open(path, encoding="utf-8").read()
        if new in src:
            continue
        n = src.count(old)
        if n:
            announce("internal identifier", path, n)
            if APPLY:
                open(path, "w", encoding="utf-8").write(src.replace(old, new))

def main():
    for step in (catalog_values, bplist_names, text_infoplist, strings_files,
                 swift_literals, explicit_strings, apply_fixes,
                 merge_localizations, identifiers):
        step()
    if not changed:
        print("ok: Engines/ strings and identifiers already match this app")
        return 0
    for kind, path, n in changed:
        print(f"{kind:<30} {path:<64} {n}")
    print(f"\n{'applied' if APPLY else 'would apply'} "
          f"{sum(n for _, _, n in changed)} replacements")
    return 0


def _refuse_ad_hoc_edits():
    """Make this the only supported way to edit the engine trees by script.

    Copying a snippet out of here into a shell or a scratch file is exactly how the
    fixes below were lost once: `git checkout -- Engines` restores the pristine
    tree, the scratch edit is not re-run, and nothing fails loudly. If you are
    editing Engines/ by hand, add the rule here instead.
    """
    if os.environ.get("KLYX_ALLOW_SCRATCH") == "1":
        return
    if not os.environ.get("KLYX_FROM_PREPARE"):
        print("note: run via Tools/klyx-prepare.sh (or set KLYX_FROM_PREPARE=1);")
        print("      this is the only supported entry point for the Engines/ patch pass.")


if __name__ == "__main__":
    _refuse_ad_hoc_edits()
    sys.exit(main())
