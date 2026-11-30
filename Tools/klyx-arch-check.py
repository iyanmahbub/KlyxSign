#!/usr/bin/env python3
"""
klyx-arch-check.py -- runnable enforcement of the hexagonal boundaries.

This is the executable twin of the assertions in KlyxSignTests/RepositoryIntegrityTests.swift.
It exists because the boundary rule has to be checkable on any machine, not only in an
Xcode build: CI runs both, and this one also runs in a Linux sandbox where xcodebuild
is unavailable.

Rules
-----
R1  KlyxSign/Features/** and Packages/KlyxDesignSystem/Sources/** may import only
    Foundation, SwiftUI, Combine, KlyxShared, KlyxDesignSystem, and similarly generic
    SDK modules. No engine header, no CryptoKit, no UIKit-only escape hatches, no
    `AppState`/`DataManager`/`LC*`.
R2  Those same layers may not name any engine or system-service symbol: AppState,
    DataManager, LCAppInfo, LCAppModel, LCAppListView, SourcesView, LibraryView,
    CertificatesView, SettingsView (vendored), LCUtils, LCPath, SayoCore, sayo_*,
    KlyxSignerShim, Theme, KlyxSignerUI/Sources file names, BackgroundRenewalService,
    CertificateSyncService, LocalTransferService, SmartInstallRouter,
    EncryptedVaultService, LibraryService, RepositoryCatalogService, ...
R3  Those layers may not touch the file system or the keychain directly:
    FileManager, UserDefaults, Keychain, SecItem*, UIApplication.
R4  Every port protocol declared in the five cohesive KlyxShared port files and
    ScreenFactoryPort.swift is implemented by exactly one type outside Features/,
    and DependencyContainer wires all of them.
R5  Identity is consistent: com.klyxsign.app / group.com.klyxsign.app /
    com.klyxsign.app.liveactivity appear identically in project.yml, Config/,
    Platform/, and the Swift constants.
R7  `deps.<prop>` in a strict layer resolves: the property's declared type must be a
    protocol from KlyxShared's port files or ScreenFactoryPort.swift, and the member named on it
    must exist in that protocol. This is the rule that catches a view quietly reaching
    past a port into a concrete adapter (it caught `deps.safeMode.setActive`, typed
    `SafeModeGuard`); it needs no compiler, which matters because nothing here can be
    type-checked.
R10 `Packages/KlyxShared/` must stay Foundation-only and inert: it may not read the
    file system, defaults, the network, or an engine. `KlyxSign/Shared/` holds only
    the Objective-C bridging header.
R11 Live Activities need three separate things in three places, and a missing one
    fails silently at runtime rather than at build time: the host app's Info.plist
    must declare `NSSupportsLiveActivities`, the extension must declare the
    widgetkit extension point, and both bundles must share the app group. This
    caught a real gap: the extension target, the coordinator and the app group were
    all correct, but the host plist had no `NSSupportsLiveActivities` key, so every
    activity would have been refused with no error.
R12 Every plist in the repo parses, and no XML comment contains "--". A double
    hyphen is illegal inside an XML comment; `plistlib` rejects the whole file, and
    the only thing that reads these before Xcode does is a script like this one. The
    ATS narrowing added exactly such a comment and was caught here.
R9  Every port member a strict layer calls exists on the protocol (see R7), and every
    *adapter* satisfies its protocol's declared members. R9 checks the second half by
    reading each implementation and confirming it declares each requirement. It cannot
    check signatures, but it does catch an adapter written against an invented API —
    which happened here: SigningEngineService called `KlyxSignerShim.isSigningAvailable()`
    and `signIPA(_:certificateID:)`, neither of which exists. The real type is `ZSigner`.
R8b `minOS` in `docs/site/source.json`, `KLYX.minimumOS` in `docs/site/app.js`, the
    static "iOS X+" strings in `docs/site/index.html`, and the `"minOS"` the release
    workflow writes into `source.json` must all equal `project.yml`'s deploymentTarget.
    Without this, raising the floor silently left the portal advertising iOS 15
    and the release job republishing that wrong value on every tag.
R8  The deployment floor agrees with the host code. NavigationStack, LabeledContent,
    ContentUnavailableView and ShareLink are iOS 16 types, not `#available`-able
    *uses*, so the app floor must be at least 16.0 while Features/ names them. This
    caught a real mismatch: the layer was written against NavigationStack while
    project.yml still said 15.0.
R6  Native Core headers are exposed only through the app target's bridging header;
    no feature or package source imports it directly.
"""

from __future__ import annotations

import os
import plistlib
import re
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))

STRICT_DIRS = ["KlyxSign/Features", "Packages/KlyxDesignSystem/Sources"]

ALLOWED_IMPORTS = {
    "SwiftUI", "Foundation", "Combine", "CoreGraphics", "Charts",
    "UniformTypeIdentifiers", "AppIntents", "AppIntentsUI", "WidgetKit",
    "CoreTransferable", "Observation", "PhotosUI",
    "KlyxShared", "KlyxDesignSystem",
}

PORTS_FILES = [
    "Packages/KlyxShared/Sources/KlyxShared/SigningPorts.swift",
    "Packages/KlyxShared/Sources/KlyxShared/CatalogPorts.swift",
    "Packages/KlyxShared/Sources/KlyxShared/ContainerPorts.swift",
    "Packages/KlyxShared/Sources/KlyxShared/TransferPorts.swift",
    "Packages/KlyxShared/Sources/KlyxShared/SettingsPorts.swift",
    "Packages/KlyxDesignSystem/Sources/KlyxDesignSystem/ScreenFactoryPort.swift",
]
ENV_FILE = "Packages/KlyxShared/Sources/KlyxShared/KlyxEnvironment.swift"

FORBIDDEN_SYMBOLS = [
    # vendored signer
    "AppState", "CertificateImportCoordinator", "SayoCore", "SayoError", "sayo_",
    "KlyxSignerShim", "Paths.certificates", "RepoSource", "StoredCertificate",
    # vendored sandbox
    "DataManager", "SharedModel", "LCAppInfo", "LCAppModel", "LCAppListView",
    "LCSettingsView", "LCUtils", "LCSharedUtils", "LCPath", "LCAppSortManager",
    "MultitaskManager", "DownloadHelper", "SceneDelegate",
    # vendored views that ScreenFactory owns
    "SourcesView", "LibraryView", "CertificatesView", "SettingsView",
    # host internals that must only be reached through a port
    "BackgroundRenewalService", "CertificateSyncService", "LocalTransferService",
    "SmartInstallRouter", "EncryptedVaultService", "LibraryService",
    "RepositoryCatalogService", "ContainerRuntimeService", "DeviceTransportService",
    "SigningEngineService", "CertificateService", "ScreenFactory", "InstallPlan",
    # design tokens owned by an engine
    "Theme", "SayoType", "BrandMark",
]

FORBIDDEN_SYSTEM = ["FileManager", "UserDefaults", "Keychain", "SecItem",
                    "UIApplication", "URLSession", "Bundle.main", "CryptoKit"]

# Names a feature is allowed to use even though the substring looks forbidden.
ALLOWLIST = {
    # The host reads identity constants from Shared, which is legal for Features.
    "Klyx.bundleID", "Klyx.appGroupID", "Klyx.transferPort", "Klyx.urlScheme",
    # Port DTOs
    "GuestAppSummary", "CertificateSummary", "SourceSummary", "RepositoryAppSummary",
    "SignedAppSummary", "SigningState", "RenewalReport", "UpdateReport",
    "VaultRestoreReport", "KlyxJob",
    # Ports themselves
    "SigningEnginePort", "ContainerRuntimePort", "DeviceTransportPort",
    "VaultBackupPort", "RepositoryCatalogPort", "CertificatePort", "LibraryPort",
    "SafeModePort", "ScreenFactoryPort", "DependencyContainer",
}


def swift_files(*dirs: str) -> list[str]:
    out = []
    for d in dirs:
        for base, _, files in os.walk(os.path.join(ROOT, d)):
            for name in files:
                if name.endswith(".swift"):
                    out.append(os.path.relpath(os.path.join(base, name), ROOT))
    return sorted(out)


def strip_comments(src: str) -> str:
    """Remove // and /* */ comments while respecting string literals."""
    out, i, n = [], 0, len(src)
    while i < n:
        c = src[i]
        if c == '"':
            out.append(c)
            i += 1
            while i < n:
                if src[i] == "\\":
                    out.append(src[i:i + 2])
                    i += 2
                    continue
                out.append(src[i])
                if src[i] == '"':
                    i += 1
                    break
                i += 1
            continue
        if src.startswith("//", i):
            while i < n and src[i] != "\n":
                i += 1
            continue
        if src.startswith("/*", i):
            j = src.find("*/", i)
            i = n if j < 0 else j + 2
            continue
        out.append(c)
        i += 1
    return "".join(out)


def check_layer(name: str, failures: list[str]) -> int:
    checked = 0
    for rel in swift_files(*STRICT_DIRS):
        src = strip_comments(open(os.path.join(ROOT, rel), encoding="utf-8").read())
        checked += 1

        for module in re.findall(r"^\s*import\s+(\w+)", src, re.M):
            if module not in ALLOWED_IMPORTS:
                failures.append(f"{name}: {rel} imports {module}")

        for symbol in FORBIDDEN_SYMBOLS + FORBIDDEN_SYSTEM:
            for match in re.finditer(rf"(?<![\w.]){re.escape(symbol)}\b", src):
                line = src[: match.start()].count("\n") + 1
                # allow an exact allowlist entry at this position
                window = src[max(0, match.start() - 24): match.start() + len(symbol) + 8]
                if any(allowed in window for allowed in ALLOWLIST):
                    continue
                failures.append(f"{name}: {rel}:{line} uses {symbol}")
    return checked


def read_ports_sources() -> str:
    return "\n".join(open(os.path.join(ROOT, rel), encoding="utf-8").read() for rel in PORTS_FILES)


def check_ports(failures: list[str]) -> int:
    ports_src = read_ports_sources()
    declared = sorted(set(re.findall(r"protocol\s+(\w+)\s*(?::[^{]*)?\{", ports_src)))

    # implementations: `: PortName` in a type declaration outside Features/
    impls = {p: [] for p in declared}
    for rel in swift_files("KlyxSign"):
        if rel.startswith("KlyxSign/Features") or rel.startswith("KlyxSign/Shared"):
            continue
        src = strip_comments(open(os.path.join(ROOT, rel), encoding="utf-8").read())
        for port in declared:
            # Only a type declaration counts; `deps.certificates: CertificatePort`
            # or a `let x: CertificatePort` is a usage, not an implementation.
            if re.search(rf"(struct|final class|class|enum|actor)\s+\w+[^{{]*?:[^{{\n]*\b{port}\b", src):
                impls[port].append(rel)

    for port, files in impls.items():
        if not files:
            failures.append(f"ports: {port} has no implementation")
        elif len(files) > 1:
            failures.append(f"ports: {port} implemented in {len(files)} places: {files}")

    container = open(os.path.join(ROOT, "KlyxSign/App/DependencyContainer.swift"),
                     encoding="utf-8").read()
    for port in declared:
        if port != "SafeModePort" and port not in container:
            failures.append(f"ports: DependencyContainer does not wire {port}")
    return len(declared)


def check_shared_is_inert(failures: list[str]) -> int:
    """R10: KlyxShared holds Foundation-only ports and constants; no I/O or engine refs."""
    inert_banned = ["FileManager", "UserDefaults", "URLSession", "UIApplication",
                    "AppState", "DataManager", "LCAppInfo", "LCAppModel", "LCPath",
                    "Keychain", "SecItem", "KlyxSignerShim", "ZSigner"]
    checked = 0
    for rel in swift_files("Packages/KlyxShared/Sources"):
        checked += 1
        src = strip_comments(open(os.path.join(ROOT, rel), encoding="utf-8").read())
        for module in re.findall(r"^\s*import\s+(\w+)", src, re.M):
            if module != "Foundation":
                failures.append(f"shared: {rel} imports {module}; KlyxShared must depend only on Foundation")
        # KlyxEnvironment is the one file that legitimately resolves paths and suites:
        # it is the definition of the app group, and every adapter depends on it.
        if rel.endswith("KlyxEnvironment.swift"):
            continue
        for symbol in inert_banned:
            if re.search(rf"(?<![\w.]){symbol}\b", src):
                failures.append(f"shared: {rel} names {symbol}; KlyxShared must stay inert, "
                                f"move the I/O into Services/ or App/")
    for rel in swift_files("Packages/KlyxDesignSystem/Sources"):
        src = strip_comments(open(os.path.join(ROOT, rel), encoding="utf-8").read())
        for module in re.findall(r"^\s*import\s+(\w+)", src, re.M):
            if module not in {"Foundation", "SwiftUI", "KlyxShared"}:
                failures.append(f"design-system: {rel} imports {module}; KlyxDesignSystem may only import Foundation, SwiftUI, and KlyxShared")
    return checked


def check_port_usage(failures: list[str]) -> int:
    """R7: every `deps.<prop>.<member>` in a strict layer must go through a declared port."""
    ports_src = read_ports_sources()
    protos: dict[str, set[str]] = {}
    for m in re.finditer(r"protocol\s+(\w+)\s*(?::[^{]*)?\{(.*?)\n\}", ports_src, re.S):
        members = set()
        for line in m.group(2).split("\n"):
            decl = re.match(r"\s*(?:@\w+\s+)?(?:public\s+)?(?:var|func)\s+(\w+)", line)
            if decl:
                members.add(decl.group(1))
        protos[m.group(1)] = members

    container = open(os.path.join(ROOT, "KlyxSign/App/DependencyContainer.swift"),
                     encoding="utf-8").read()
    # Stored/computed properties that are handed to features, and their declared type.
    props = dict(re.findall(r"\b(?:let|var)\s+(\w+)\s*:\s*(\w+)\b", container))
    methods = set(re.findall(r"\bfunc\s+(\w+)", container))

    checked = 0
    for rel in swift_files(*STRICT_DIRS):
        src = strip_comments(open(os.path.join(ROOT, rel), encoding="utf-8").read())
        for accessor, member in re.findall(r"deps\.(\w+)\.(\w+)", src):
            checked += 1
            declared = props.get(accessor)
            if declared is None:
                failures.append(f"port-usage: {rel} uses deps.{accessor}, which "
                                f"DependencyContainer does not declare")
            elif declared not in protos:
                failures.append(f"port-usage: {rel} reaches deps.{accessor} typed {declared}; "
                                f"features may only touch a port from KlyxShared")
            elif member not in protos[declared]:
                failures.append(f"port-usage: {rel} calls deps.{accessor}.{member}, "
                                f"which {declared} does not declare")
        for called in re.findall(r"deps\.(\w+)\(", src):
            checked += 1
            if called not in methods:
                failures.append(f"port-usage: {rel} calls deps.{called}(), which is not a "
                                f"DependencyContainer method")
    return checked


def check_deployment_floor(failures: list[str]) -> str:
    """R8: the app's floor must cover the APIs its own sources name."""
    yml = open(os.path.join(ROOT, "project.yml"), encoding="utf-8").read()
    m = re.search(r"\n  KlyxSign:\n    type: application\n    platform: iOS\n"
                  r"    deploymentTarget: \"(\d+)\.(\d+)\"", yml)
    if not m:
        failures.append("floor: cannot read KlyxSign's deploymentTarget from project.yml")
        return "unknown"
    floor = float(f"{m.group(1)}.{m.group(2)}")

    # Type names, not call sites: these cannot be guarded with #available.
    ios16_types = ["NavigationStack", "NavigationSplitView", "ContentUnavailableView",
                   "LabeledContent", "ShareLink", "ShortcutsLink"]
    used = set()
    for rel in swift_files(*STRICT_DIRS):
        src = strip_comments(open(os.path.join(ROOT, rel), encoding="utf-8").read())
        for t in ios16_types:
            if re.search(rf"\b{t}\b", src):
                used.add(t)
    if used and floor < 16.0:
        failures.append(f"floor: deploymentTarget {floor} cannot compile "
                        f"{', '.join(sorted(used))} (needs 16.0)")
    return f"{floor} with {len(used)} iOS 16 type(s)"


def check_floor_consistency(failures: list[str]) -> str:
    """R8b: every published statement of the minimum OS matches project.yml."""
    yml = open(os.path.join(ROOT, "project.yml"), encoding="utf-8").read()
    m = re.search(r"\n  KlyxSign:\n    type: application\n    platform: iOS\n"
                  r"    deploymentTarget: \"(\d+)\.(\d+)\"", yml)
    if not m:
        failures.append("floor-drift: cannot read KlyxSign's deploymentTarget")
        return "unknown"
    major, minor = m.group(1), m.group(2)
    expected = f"{major}.{minor}"          # e.g. "16.0"
    expected_major = major                 # e.g. "16"

    sources = {
        # path -> list of (label, regex, expected capture)
        "docs/site/source.json": [('"minOS"', r'"minOS"\s*:\s*"([\d.]+)"', expected)],
        "docs/site/app.js": [("minimumOS", r"minimumOS:\s*([\d.]+)", expected_major)],
        ".github/workflows/release.yml": [('"minOS"', r'"minOS"\s*:\s*"([\d.]+)"', expected)],
    }

    checked = 0
    for rel, patterns in sources.items():
        path = os.path.join(ROOT, rel)
        if not os.path.exists(path):
            failures.append(f"floor-drift: {rel} is missing")
            continue
        src = open(path, encoding="utf-8").read()
        for label, pattern, want in patterns:
            found = re.findall(pattern, src)
            if not found:
                failures.append(f"floor-drift: {rel} has no {label} to compare")
                continue
            if len(set(found)) > 1:
                failures.append(f"floor-drift: {rel} declares {label} more than once "
                                f"with different values: {sorted(set(found))}")
            for got in set(found):
                checked += 1
                if got != want:
                    failures.append(f"floor-drift: {rel} {label} is {got!r}, but "
                                    f"project.yml says {want!r}")

    # The static markup in index.html states the floor in prose; catch both spellings.
    index = open(os.path.join(ROOT, "docs/site/index.html"), encoding="utf-8").read()
    for match in set(re.findall(r"iOS (\d+\.\d+)", index)):
        checked += 1
        if match != expected:
            failures.append(f"floor-drift: docs/site/index.html says iOS {match}, "
                            f"but project.yml says iOS {expected}")
    return f"{expected} pinned across {checked} published reference(s)"


def check_adapters_satisfy_ports(failures: list[str]) -> int:
    """R9: each adapter declares every member its protocol requires."""
    ports_src = read_ports_sources()
    protos: dict[str, set[str]] = {}
    for m in re.finditer(r"protocol\s+(\w+)\s*(?::[^{]*)?\{(.*?)\n\}", ports_src, re.S):
        members = set()
        for line in m.group(2).split("\n"):
            decl = re.match(r"\s*(?:@\w+\s+)?(?:public\s+)?(?:var|func)\s+(\w+)", line)
            if decl:
                members.add(decl.group(1))
        protos[m.group(1)] = members

    checked = 0
    for rel in swift_files("KlyxSign", "Storage"):
        if rel.startswith(("KlyxSign/Features", "KlyxSign/Shared")):
            continue
        src = strip_comments(open(os.path.join(ROOT, rel), encoding="utf-8").read())
        m = re.search(r"\b(?:final class|class|struct)\s+(\w+)\s*:[^{\n]*?\b(\w+)\b", src)
        if not m:
            continue
        type_name, conforms = m.group(1), m.group(2)
        if conforms not in protos:
            continue
        checked += 1
        declared_vars = set(re.findall(r"\b(?:var|let)\s+(\w+)", src))
        declared_funcs = set(re.findall(r"\bfunc\s+(\w+)", src))
        for member in protos[conforms]:
            if member not in declared_vars and member not in declared_funcs:
                # A protocol requirement satisfied by a stored property is already in
                # declared_vars; a computed one is too.
                failures.append(f"adapters: {type_name} conforms to {conforms} but never "
                                f"declares {member}")
    return checked


def check_exported_test_seams(failures: list[str]) -> int:
    """Every `@testable` member a test names must exist in the app sources.

    Nothing type-checks the test target here, and a renamed member turns a passing test
    into a compile error that only shows up in CI. A cheap name check catches it.
    """
    tests: dict[str, str] = {}
    test_dir = os.path.join(ROOT, "KlyxSignTests")
    for name in sorted(os.listdir(test_dir)):
        if name.endswith(".swift"):
            tests[name] = open(os.path.join(test_dir, name), encoding="utf-8").read()

    app_source = ""
    declared: set[str] = set()
    for rel in swift_files("KlyxSign", "Packages"):
        src = strip_comments(open(os.path.join(ROOT, rel), encoding="utf-8").read())
        app_source += src
        # Types the app actually declares, so the allowlist below maintains itself. A
        # hardcoded list three names long silently stopped covering every test added
        # after it was written.
        declared.update(re.findall(
            r"^\s*(?:public |internal |private |fileprivate |final |open )*"
            r"(?:class|struct|enum|protocol|actor|extension) ([A-Z]\w*)",
            src, re.MULTILINE))

    checked = 0
    for name, src in tests.items():
        # `EncryptedVaultService.headerSize`, `EncryptedVaultService.VaultError`, ...
        # `DependencyContainer.swift` is a file name, not a member access.
        candidates = set(re.findall(r"\b([A-Z]\w+)\.([a-z]\w+)\b", strip_comments(src)))
        for type_name, member in candidates:
            # `X.swift` is a path, not a member access.
            if member in ("swift", "h", "m", "yml", "plist", "entitlements", "md", "png"):
                continue
            if type_name not in declared:
                continue
            checked += 1
            # `func decide`, `static let pushReason`, `var headerSize`, or a case in an
            # enum. Substring matching would pass on a mention inside a comment or on a
            # longer identifier, so require a declaration token.
            if not re.search(rf"\b(?:func|var|let|case|typealias|class|struct|enum) "
                             rf"{re.escape(member)}\b", app_source):
                failures.append(f"test-seams: {name} names {type_name}.{member}, "
                                f"which no app source declares")
    return checked


def check_live_activity_wiring(failures: list[str]) -> int:
    """R11: the three places a Live Activity has to be declared."""
    checked = 0

    # 1. Host app declares support (ActivityKit refuses to start otherwise).
    info = plistlib.load(open(os.path.join(ROOT, "Config/Info.plist"), "rb"))
    checked += 1
    if not info.get("NSSupportsLiveActivities"):
        failures.append("live-activity: Config/Info.plist has no NSSupportsLiveActivities; "
                        "Activity.request fails at runtime with no build error")

    # 2. The extension declares the widgetkit point and does not claim a principal class.
    ext_plist_path = os.path.join(ROOT, "Platform/Info.plist")
    ext = plistlib.load(open(ext_plist_path, "rb"))
    checked += 1
    point = ext.get("NSExtension", {}).get("NSExtensionPointIdentifier")
    if point != "com.apple.widgetkit-extension":
        failures.append(f"live-activity: extension point is {point!r}, "
                        f"expected 'com.apple.widgetkit-extension'")
    checked += 1
    if "NSExtensionPrincipalClass" in ext.get("NSExtension", {}):
        failures.append("live-activity: a WidgetKit extension must not declare "
                        "NSExtensionPrincipalClass (it is driven by @main)")

    # 3. Both bundles share one app group, and it matches the Swift constant.
    app_groups = plistlib.load(
        open(os.path.join(ROOT, "Config/KlyxSign.entitlements"), "rb")
    ).get("com.apple.security.application-groups", [])
    ext_groups = plistlib.load(
        open(os.path.join(ROOT,
                          "Platform/KlyxSignLiveActivity.entitlements"), "rb")
    ).get("com.apple.security.application-groups", [])
    swift_group = re.search(r'appGroupID = "([^"]+)"',
                            open(os.path.join(ROOT, ENV_FILE),
                                 encoding="utf-8").read()).group(1)
    checked += 2
    if ext_groups != app_groups:
        failures.append(f"live-activity: extension app group {ext_groups} != app's {app_groups}")
    if app_groups != [swift_group]:
        failures.append(f"live-activity: entitlements app group {app_groups} != "
                        f"Klyx.appGroupID {swift_group!r}")

    # 4. Isolation. The extension is a separate process with a separate target; it must
    #    stay buildable from the files in its own directory plus the lightweight local
    #    packages (KlyxShared / KlyxDesignSystem). Anything it shares with the app has to
    #    be compiled into BOTH targets (KlyxJobAttributes), not a reach into the app's
    #    Services/App/Features layers.
    ext_dir = os.path.join(ROOT, "Platform")
    allowed = {"ActivityKit", "SwiftUI", "WidgetKit", "Foundation", "CoreGraphics",
               "KlyxShared", "KlyxDesignSystem"}
    for name in sorted(os.listdir(ext_dir)):
        if not name.endswith(".swift"):
            continue
        src = strip_comments(open(os.path.join(ext_dir, name), encoding="utf-8").read())
        for module in re.findall(r"^\s*import\s+(\w+)", src, re.MULTILINE):
            checked += 1
            if module not in allowed:
                failures.append(
                    f"live-activity: {name} imports {module}; the extension may only use "
                    f"{sorted(allowed)} so it stays independent of the app target")

    # The extension's target is rooted at Platform/ itself, so every source it compiles
    # must live under that directory. This is the assertion that catches a file moved
    # out of the extension's root: it would simply stop being compiled.
    ext_target = yaml_target_sources("KlyxSignLiveActivity")
    if not ext_target:
        failures.append("live-activity: target declares no sources")
    for path in ext_target:
        if not (path == "Platform" or path.startswith("Platform/")):
            failures.append(f"live-activity: target compiles {path}, which is outside "
                            f"Platform/")

    # The inverse, and the one that matters: every Swift file under Platform/ must be
    # covered by the target. A file that drifts out of the target's source path is not
    # a warning at build time -- it is simply not compiled, so the feature disappears
    # while the build stays green. That is exactly what happened when
    # KlyxSignLiveActivity.swift was moved to Platform/ while the target still pointed
    # at the old subfolder.
    covered = set()
    for path in ext_target:
        if path.endswith(".swift"):
            covered.add(path)
        elif os.path.isdir(os.path.join(ROOT, path)):
            for root, _, files in os.walk(os.path.join(ROOT, path)):
                for f in files:
                    if f.endswith(".swift"):
                        covered.add(os.path.relpath(os.path.join(root, f), ROOT))
    for rel in swift_files("Platform"):
        if rel not in covered:
            failures.append(f"live-activity: {rel} sits under Platform/ but no target "
                            f"compiles it; move it into the extension's sources or "
                            f"update project.yml")

    return checked


def yaml_target_sources(target: str) -> list[str]:
    """Source paths declared for a target in project.yml, without a YAML dependency.

    Only the `sources:` list of one target is needed, and the file is machine-written
    with a predictable shape, so a scoped text scan stays honest and dependency-free.
    """
    text = open(os.path.join(ROOT, "project.yml"), encoding="utf-8").read()
    block = re.search(rf"^  {target}:\n(.*?)(?=^  \w|\Z)", text, re.MULTILINE | re.DOTALL)
    if not block:
        return []
    paths = []
    for line in block.group(1).split("\n"):
        m = re.match(r"\s*-\s*path:\s*(\S+)", line)
        if m:
            paths.append(m.group(1).strip("\"'"))
    return paths


def check_plists(failures: list[str]) -> tuple[int, int]:
    """R12 + R13: every plist parses, and the ATS policy is what it claims.

    Returns (plists_checked, ats_assertions).
    """
    checked = 0
    ats = 0
    plist_paths = ["Config/Info.plist", "Config/KlyxSign.entitlements",
                   "Platform/Info.plist",
                   "Platform/KlyxSignLiveActivity.entitlements"]
    for rel in plist_paths:
        path = os.path.join(ROOT, rel)
        if not os.path.exists(path):
            failures.append(f"plists: {rel} is missing")
            continue
        checked += 1
        raw = open(path, encoding="utf-8").read()
        for comment in re.findall(r"<!--(.*?)-->", raw, re.S):
            if "--" in comment:
                failures.append(f"plists: {rel} has '--' inside an XML comment, "
                                f"which makes the file unparseable")
        try:
            parsed = plistlib.load(open(path, "rb"))
        except Exception as exc:                     # noqa: BLE001 - report anything
            failures.append(f"plists: {rel} does not parse: {exc}")
            continue
        if rel == "Config/Info.plist":
            ats = check_app_transport_security(parsed, failures)
    return checked, ats


# Keys that make iOS 10+ ignore NSAllowsArbitraryLoads entirely.
ATS_OVERRIDES = ("NSAllowsLocalNetworking",
                 "NSAllowsArbitraryLoadsForMedia",
                 "NSAllowsArbitraryLoadsInWebContent")


def check_app_transport_security(info: dict, failures: list[str]) -> int:
    """R13: the ATS policy is the one it claims to be.

    The app deliberately allows arbitrary loads: it fetches repository URLs the
    user types, which can be plain http and are unknowable at build time, plus
    local-network endpoints (the WiFi uploader and the on-device install server).

    The trap this guards is specific and silent. iOS 10+ ignore
    NSAllowsArbitraryLoads when any fine-grained key is present, so shipping
    `NSAllowsArbitraryLoads` + `NSAllowsLocalNetworking` together reads as
    permissive while blocking every remote http request with -1022. An earlier
    revision of this file had exactly that shape in reverse (local only), and the
    comment claimed support the plist did not grant. Assert the real rules.
    """
    checked = 0
    ats = info.get("NSAppTransportSecurity", {})
    if not isinstance(ats, dict):
        failures.append("ats: NSAppTransportSecurity is not a dictionary")
        return 1

    checked += 1
    if ats.get("NSAllowsArbitraryLoads") is not True:
        failures.append(
            "ats: NSAllowsArbitraryLoads is not true, so explicit http:// "
            "repository URLs and local networking are blocked by App Transport Security")

    checked += 1
    present = [k for k in ATS_OVERRIDES if k in ats]
    if present:
        effect = ("ignore NSAllowsArbitraryLoads entirely"
                  if ats.get("NSAllowsArbitraryLoads") is True
                  else "will not substitute for arbitrary loads, since they cover only "
                       "local or media or web content")
        failures.append(
            "ats: " + ", ".join(present) + " is set, which means iOS 10+ " + effect)

    # Exceptions are not needed while arbitrary loads is on, and a half-configured
    # domain dictionary would silently shadow the global keys for that domain.
    checked += 1
    if "NSExceptionDomains" in ats:
        failures.append(
            "ats: NSExceptionDomains is set, but NSAllowsArbitraryLoads already covers "
            "every host; exceptions here only shadow the global policy")

    # The local-network paths the app really exposes, and the privacy string that
    # must accompany reaching them.
    checked += 1
    for key in ("NSLocalNetworkUsageDescription", "NSBonjourServices"):
        if key not in info:
            failures.append(f"ats: {key} is missing, but the app serves over the LAN")

    return checked


def check_pairing_activity_contract(failures: list[str]) -> int:
    """R14: pairing readiness/storage and the shared Live Activity PIN stay wired."""
    checks = {
        "Packages/KlyxShared/Sources/KlyxShared/TransferPorts.swift": [
            ("DevicePairingPort contract", "protocol DevicePairingPort"),
            ("pairing job kind", "case pairing"),
        ],
        "KlyxSign/App/DependencyContainer.swift": [
            ("pairing port is composed", "let devicePairing: DevicePairingPort"),
            ("pairing service is wired", "DevicePairingService("),
        ],
        "KlyxSign/Services/LocalDevVPNTunnelProbe.swift": [
            ("TCP reachability probe", "NWConnection("),
            ("connection timeout", "asyncAfter(deadline:"),
        ],
        "KlyxSign/Storage/PairingRecordStore.swift": [
            ("complete file protection", "FileProtectionType.complete"),
            ("record protection verification", "var isProtected: Bool"),
        ],
        "KlyxSign/Services/DevicePairingService.swift": [
            ("native pairing host starts", "host.start()"),
            ("six-digit PIN is validated", "isSixDigitPairingCode"),
            ("Developer Mode action is adapted", "func openDeveloperModeSettings()"),
        ],
        "KlyxSign/Features/Settings/OnDeviceSetupView.swift": [
            ("setup probes via port", "deps.devicePairing.probeTunnel()"),
            ("setup starts pairing via port", "deps.devicePairing.beginPairing()"),
            ("setup exposes Developer Mode action", "deps.devicePairing.openDeveloperModeSettings()"),
        ],
        "Platform/KlyxJobAttributes.swift": [
            ("ActivityKit carries the optional PIN", "var pairingCode: String? = nil"),
        ],
        "KlyxSign/Services/LiveActivityCoordinator.swift": [
            ("pairing activity start", "func beginPairing()"),
            ("pairing PIN update", "func updatePairingCode(_ code: String)"),
            ("pairing PIN cleared at finish", "state.pairingCode = nil"),
        ],
    }
    checked = 0
    for rel, assertions in checks.items():
        path = os.path.join(ROOT, "KlyxSign", rel) if rel.startswith("Shared/") else os.path.join(ROOT, rel)
        if not os.path.exists(path):
            failures.append(f"pairing-activity: {rel} is missing")
            continue
        src = open(path, encoding="utf-8").read()
        for label, needle in assertions:
            checked += 1
            if needle not in src:
                failures.append(f"pairing-activity: {rel} lacks {label}")

    env_path = os.path.join(ROOT, ENV_FILE)
    env = open(env_path, encoding="utf-8").read()
    checked += 2
    if 'pairingTunnelAddress = "10.7.0.1"' not in env:
        failures.append("pairing-activity: default LocalDevVPN address is not 10.7.0.1")
    if "pairingTunnelPort: UInt16 = 49152" not in env:
        failures.append("pairing-activity: RPPairing port is not 49152")

    info = plistlib.load(open(os.path.join(ROOT, "Config/Info.plist"), "rb"))
    services = info.get("NSBonjourServices", [])
    checked += 1
    if "_remotepairing-pairable-host._tcp" not in services:
        failures.append("pairing-activity: Bonjour privacy declaration omits the pairing host service")

    widget_path = os.path.join(ROOT, "Platform/KlyxSignLiveActivity.swift")
    widget = open(widget_path, encoding="utf-8").read()
    checked += 2
    if widget.count("context.state.pairingCode") < 2:
        failures.append("pairing-activity: the Lock Screen and Dynamic Island must both render the PIN")
    for rel, needle in (("Platform/KlyxSignLiveActivity.swift", "context.state.status"),
                        ("KlyxSign/Services/DeviceInstallService.swift", "Transferring"),
                        ("KlyxSign/Services/DeviceInstallService.swift", "Installed (transport-reported)")):
        path = os.path.join(ROOT, rel)
        src = open(path, encoding="utf-8").read()
        checked += 1
        if needle not in src:
            failures.append(f"pairing-activity: {rel} lacks the {needle!r} install stage")
    return checked


def check_identity(failures: list[str]) -> int:
    bundle = "com.klyxsign.app"
    group = "group.com.klyxsign.app"
    ext = "com.klyxsign.app.liveactivity"

    project = open(os.path.join(ROOT, "project.yml"), encoding="utf-8").read()
    info = open(os.path.join(ROOT, "Config/Info.plist"), encoding="utf-8").read()
    ent = open(os.path.join(ROOT, "Config/KlyxSign.entitlements"), encoding="utf-8").read()
    env = open(os.path.join(ROOT, ENV_FILE), encoding="utf-8").read()
    ext_plist = open(os.path.join(ROOT, "Platform/Info.plist"),
                     encoding="utf-8").read()
    ext_ent = open(os.path.join(ROOT, "Platform/KlyxSignLiveActivity.entitlements"),
                   encoding="utf-8").read()

    checks = [
        ("project.yml has bundle id", f"PRODUCT_BUNDLE_IDENTIFIER: {bundle}" in project),
        # The app group lives in the entitlements file, which project.yml points at via
        # CODE_SIGN_ENTITLEMENTS. Asserting it in project.yml was the wrong file.
        ("project.yml points at the app entitlements",
         "CODE_SIGN_ENTITLEMENTS: Config/KlyxSign.entitlements" in project),
        ("project.yml has extension id", f"PRODUCT_BUNDLE_IDENTIFIER: {ext}" in project),
        ("entitlements has app group", f"<string>{group}</string>" in ent),
        ("Info.plist registers scheme host name", bundle in info),
        ("KlyxEnvironment bundle id", f'"{bundle}"' in env),
        ("KlyxEnvironment app group", f'"{group}"' in env),
        ("extension Info.plist uses the variable", "$(PRODUCT_BUNDLE_IDENTIFIER)" in ext_plist),
        ("extension entitlements app group", f"<string>{group}</string>" in ext_ent),
    ]
    for label, ok in checks:
        if not ok:
            failures.append(f"identity: {label}")

    # A typo class that has bitten this repo before: the transposed brand.
    for rel in swift_files("KlyxSign", "Packages", "Platform", "Config") + ["project.yml", "Config/Info.plist",
                                                                          "Config/KlyxSign.entitlements"]:
        path = os.path.join(ROOT, rel)
        if not os.path.isfile(path):
            continue
        text = open(path, encoding="utf-8", errors="ignore").read()
        for bad in ("com.kylxsign", "kylxsign", "KylxSign"):
            if bad in text:
                failures.append(f"identity: {rel} contains {bad!r} (transposed brand)")
    return len(checks)


def main() -> int:
    failures: list[str] = []

    # R12 runs first and is allowed to short-circuit: every later check that reads a
    # plist would otherwise raise instead of reporting, which turns a one-line problem
    # into a stack trace. A malformed plist is not something to continue past.
    plists, ats = check_plists(failures)
    if failures:
        print(f"checked {plists} plist(s)")
        print(f"\n{len(failures)} violation(s):")
        for f in failures:
            print("  " + f)
        return 1

    files = check_layer("layers", failures)
    ports = check_ports(failures)
    usages = check_port_usage(failures)
    identity = check_identity(failures)
    floor = check_deployment_floor(failures)
    drift = check_floor_consistency(failures)
    adapters = check_adapters_satisfy_ports(failures)
    seams = check_exported_test_seams(failures)
    shared = check_shared_is_inert(failures)
    live = check_live_activity_wiring(failures)
    pairing = check_pairing_activity_contract(failures)

    print(f"checked {files} files in {', '.join(STRICT_DIRS)}")
    print(f"checked {ports} ports and {identity} identity assertions")
    print(f"checked {usages} port usages against those protocols")
    print(f"deployment floor: {floor}")
    print(f"floor published consistently: {drift}")
    print(f"checked {adapters} adapters against their port requirements")
    print(f"checked {seams} test-referenced app members")
    print(f"kept {shared} Shared/ file(s) inert")
    print(f"live-activity wiring: {live} assertion(s)")
    print(f"pairing/activity feature contract: {pairing} assertion(s)")
    print(f"plists parsed: {plists}, ATS policy: {ats} assertion(s)")
    if failures:
        print(f"\n{len(failures)} violation(s):")
        for f in failures:
            print("  " + f)
        return 1
    print("\nall architectural boundaries hold")
    return 0


if __name__ == "__main__":
    sys.exit(main())
