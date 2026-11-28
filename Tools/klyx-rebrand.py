#!/usr/bin/env python3
"""
klyx-rebrand.py -- user-facing brand pass over the vendored trees in Engines/.

Run after Tools/klyx-prepare.sh, and again after any re-vendor: `Engines/` is
checked in verbatim from upstream, so every change this script makes is lost
when you replace those directories. It is idempotent; a second run reports
"already" for every step and exits 0.

WHY THIS IS A SCRIPT AND NOT A MANUAL EDIT
------------------------------------------
Engines/README.md requires that deltas to vendored code are scripted and
documented, so a re-vendor can be reproduced and reviewed. This file is that
record. Every replacement below is listed in Engines/README.md.

WHAT IT CHANGES
---------------
Only what a user can see or that has to stay consistent with our own identity:

  * Localizable.xcstrings values            (LiveContainer -> KlyxSign)
  * InfoPlist.strings CFBundleName          (LiveContainer -> KlyxSign), 39 bplists
  * KlyxSignerUI *Localizable.strings*      key *and* value: there the key is the
                                            English source string, so patching one
                                            without the other breaks every lookup
  * KlyxSignerUI Swift string literals      (SayoSign -> KlyxSign)
  * KlyxSignerUI InfoPlist.strings          NSLocalNetworkUsageDescription
  * two KlyxSandbox .loc strings with no catalogue entry
  * internal-but-invisible identifiers that seed from the old brand:
    Keychain service, security-framework key tags, profile identifiers,
    preference key, Notification.Name, GCD queue labels

WHAT IT DOES NOT CHANGE, ON PURPOSE
-----------------------------------
  * copyright headers, LICENSE files, author credits, `Made by murk`
  * upstream URLs (github.com/LiveContainer/LiveContainer, murk-sus/SayoSign,
    their Pages sites) -- attribution stays clickable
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
# Values only. Order matters: "LiveContainer2" and the plural must be handled
# before the bare brand, or a second pass yields "KlyxSigns 2".
def rebrand_xcstrings():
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
def rebrand_bplists():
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


def rebrand_strings_files():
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


def rebrand_swift_literals():
    for path in glob.glob(P("Engines/KlyxSignerUI/Sources/*.swift")):
        if os.path.basename(path) in SKIP:
            continue
        src = open(path, encoding="utf-8").read()
        out, last, n = [], 0, 0
        for m in LITERAL.finditer(src):
            lit = m.group(1)
            # Never rewrite a URL: that is how the GPL/AGPL attribution stays
            # clickable, and licensing survives a rebrand.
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
# KlyxSandbox is not blanket-patched: "LiveContainer" is also an on-disk app-group
# subdirectory (Utilities/Shared.swift:28,31) and an Info.plist key
# ("PrimaryLiveContainerTeamId"). Renaming either breaks existing data.
EXPLICIT = [
    ("Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCUtilsExtensions.swift",
     "No free LiveContainer is available.", "No free KlyxSign is available."),
    ("Engines/KlyxSandbox/LiveContainerSwiftUI/Views/Settings/LCJITLessDiagnoseView.swift",
     'Text("LiveContainer Entitlements".loc)', 'Text("KlyxSign Entitlements".loc)'),
]


def rebrand_explicit():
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
# Each of these was found while rebranding, by following the brand into the code
# that consumes it. They are listed in README.md under Known gaps.
FIXES = [
    # The pre-rebrand UDID round trip posted sayosign://udid while handleOpen
    # still tested for that scheme. Both ends now use klyxsign://, which is what
    # Config/Info.plist registers.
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
    # Paths.support already ends in "KlyxSign"; a naive brand pass overlays a
    # second segment. Keep these relative to support.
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
        value = m.group(1)
        db = plistlib.load(open(sandbox, "rb"))
        if db.get("NSLocalNetworkUsageDescription") == value:
            continue
        db["NSLocalNetworkUsageDescription"] = value
        announce("InfoPlist.strings merge", sandbox, 1)
        if APPLY:
            with open(sandbox, "wb") as fh:
                plistlib.dump(db, fh, fmt=plistlib.FMT_BINARY)



# --------------------------------------------------------- internal identifiers
# Not visible to a user, but each one seeds from the old brand and would be wrong
# (or would lose data) if left alone. See NOTICE.md / README "Known gaps".
IDENTIFIERS = [
    # Keychain: rename the service, keep reading the old one so a device that
    # already imported a certificate does not lose its stored password.
    ("Engines/KlyxSignerUI/Sources/Services.swift",
     '''enum Keychain {
    static let service = "dev.murk.sayosign"
''',
     '''enum Keychain {
    static let service = "com.klyxsign.app"

    /// Pre-rebrand keychain service. Read once and migrated forward, so a device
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
]


def rebrand_identifiers():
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
    for step in (rebrand_xcstrings, rebrand_bplists, rebrand_strings_files,
                 rebrand_swift_literals, rebrand_explicit, apply_fixes,
                 stage_assets, merge_localizations, rebrand_identifiers):
        step()
    if not changed:
        print("ok: Engines/ already carries the KlyxSign brand")
        return 0
    for kind, path, n in changed:
        print(f"{kind:<30} {path:<64} {n}")
    print(f"\n{'applied' if APPLY else 'would apply'} "
          f"{sum(n for _, _, n in changed)} replacements")
    return 0




# ------------------------------------------------------------- asset catalog
# WHY THIS COPIES FILES
# ---------------------
# The app needs exactly ONE asset catalog. Two catalogs (KlyxSandbox's and
# KlyxSignerUI's) each define `AppIcon` and `AccentColor`; an .xcassets is a
# single file reference to XcodeGen, so individual assets cannot be excluded,
# and actool would have to pick a winner for a duplicated name. We therefore
# build from one catalog assembled here, and do not compile either upstream
# catalog. The upstream copies stay in Engines/ untouched.
#
# Copied verbatim, because compiled code looks them up by name:
#   AppIconGrey  LCAppInfo.m:235 wraps guest icons with imageNamed:@"AppIcon60x60@2x"
#                (sliced from the 1024 appiconset). This is why "Frameworks/" is
#                copied into the bundle: that code resolves the *app* icon.
#   FontColor, BadgeColor, 32BitBadgeColor, JITBadgeColor, AppBannerBG
#   GitHub, Twitter, DefaultIcon   (app-list badges and fallbacks)
#   Logo, LaunchBackground         KlyxSignerUI Theme.swift:168, Installer.swift:330
# AccentColor is our own coral and AppIcon is our own art; see NOTICE.
SB = "Engines/KlyxSandbox/Resources/Assets.xcassets"
SG = "Engines/KlyxSignerUI/Resources/Assets.xcassets"
CATALOG = "KlyxSign/Resources/Assets.xcassets"
ASSETS = [
    (SB, "AppIconGrey.appiconset"),
    (SB, "32BitBadgeColor.colorset"), (SB, "AppBannerBG.colorset"),
    (SB, "BadgeColor.colorset"), (SB, "FontColor.colorset"),
    (SB, "JITBadgeColor.colorset"),
    (SB, "DefaultIcon.imageset"), (SB, "GitHub.imageset"), (SB, "Twitter.imageset"),
    (SG, "AccentColor.colorset"), (SG, "LaunchBackground.colorset"),
    (SG, "Logo.imageset"),
]


def stage_assets():
    import shutil
    dst_root = P(CATALOG)
    os.makedirs(dst_root, exist_ok=True)
    contents = os.path.join(dst_root, "Contents.json")
    if not os.path.exists(contents):
        with open(contents, "w", encoding="utf-8") as fh:
            fh.write('{\n  "info" : {\n    "author" : "xcode",\n    "version" : 1\n  }\n}\n')
    # KlyxSign's own art is source, not generated: it lives in
    # KlyxSign/Resources/Brand/ and is copied into the catalog every run, so
    # deleting the catalog and re-staging it cannot lose the icon.
    #
    # ONE source file, two catalog destinations. The app icon and the in-app logo
    # were byte-identical PNGs stored under two names, which put four copies of the
    # same 971 KB image in the tree (two in Brand/, two staged into the catalog).
    # `Brand/AppIcon1024.png` is the single source of truth; both destinations are
    # copied from it. If the logo ever diverges, give it its own source file here
    # rather than reintroducing a duplicate.
    own = [
        ("AppIcon.appiconset", "AppIcon1024.png", "AppIcon1024.png", {
            "images": [{"filename": "AppIcon1024.png", "idiom": "universal",
                        "platform": "ios", "size": "1024x1024"}],
            "info": {"author": "xcode", "version": 1}}),
        ("Logo.imageset", "AppIcon1024.png", "logo.png", {
            "images": [{"filename": "logo.png", "idiom": "universal"}],
            "info": {"author": "xcode", "version": 1}}),
    ]
    n = 0
    for folder, source, filename, contents in own:
        src = P("KlyxSign/Resources/Brand", source)
        dst_dir = os.path.join(dst_root, folder)
        dst = os.path.join(dst_dir, filename)
        if not os.path.exists(src):
            print(f"  missing brand art: KlyxSign/Resources/Brand/{source}")
            continue
        if os.path.exists(dst):
            continue
        n += 1
        if APPLY:
            os.makedirs(dst_dir, exist_ok=True)
            shutil.copyfile(src, dst)
            with open(os.path.join(dst_dir, "Contents.json"), "w", encoding="utf-8") as fh:
                json.dump(contents, fh, indent=2)
                fh.write("\n")
    for src_dir, name in ASSETS:
        src = P(src_dir, name)
        dst = os.path.join(dst_root, name)
        if not os.path.exists(src):
            print(f"  missing upstream asset: {src_dir}/{name}")
            continue
        if os.path.exists(dst):
            continue
        if APPLY:
            shutil.copytree(src, dst)
        n += 1
    if n:
        announce("asset catalog staged", dst_root, n)

def _refuse_ad_hoc_edits():
    """Make this the only supported way to brand the vendored trees.

    Copying a snippet out of here into a shell or a scratch script is exactly how
    the fixes below were lost once: `git checkout -- Engines` restores upstream,
    the scratch edit is not re-run, and nothing fails loudly. If you are editing
    Engines/ by hand, add the rule here instead.
    """
    if os.environ.get("KLYX_ALLOW_SCRATCH") == "1":
        return
    if not os.environ.get("KLYX_FROM_PREPARE"):
        print("note: run via Tools/klyx-prepare.sh (or set KLYX_FROM_PREPARE=1);")
        print("      this is the only supported entry point for the Engines/ brand pass.")


if __name__ == "__main__":
    _refuse_ad_hoc_edits()
    sys.exit(main())
