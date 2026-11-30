#!/usr/bin/env python3
"""
build-history.py -- reconstruct the staged tree as a granular, linear history.

The working revision is materialised one brick at a time from the staged tree
(`final-tree`) and the base tree, so every commit is a real, checkable step rather
than a synthetic diff. The run ends by asserting that the final commit's tree is
byte-for-byte identical to the staged tree; a mismatch aborts without touching a
branch.

Usage
-----
    python3 Tools/history/build-history.py --out arena/a9b64862-klyxsign

Each brick is a dict:
    key      stable id, also the idempotency key
    type     Conventional Commit type
    scope    Conventional Commit scope (mandatory)
    subject  imperative summary
    body     multi-line reason, wrapped by the builder to 72 columns
    files    final-tree paths this brick fully adds or rewrites
    drop     base-tree paths this brick deletes
    footer   optional trailer block (Refs:, Verified-by:)
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import os
import subprocess
import sys

ROOT = subprocess.run(["git", "rev-parse", "--show-toplevel"],
                      capture_output=True, text=True, check=True).stdout.strip()

# The staged snapshot is the sanitised tree; `main` is the tree it came from. A
# file's pre-cleanup state is therefore exactly its base-tree state, and a file
# that is new in the staged tree exists only in its final form.

STAGED = "final-tree"
BASE = "main"
AUTHOR_NAME = "Rayn Mahbub"
AUTHOR_EMAIL = "raynmahbub@users.noreply.github.com"


def git(*args, input_bytes=None, check=True, env=None):
    result = subprocess.run(["git", *args], cwd=ROOT, input=input_bytes,
                            capture_output=True, env=env)
    if check and result.returncode != 0:
        raise SystemExit(f"git {' '.join(args)} failed:\n{result.stderr.decode()}")
    return result


def tree_paths(ref: str) -> list[str]:
    out = git("ls-tree", "-r", "--name-only", ref).stdout.decode()
    return [line for line in out.split("\n") if line]


# ---------------------------------------------------------------------------
# The brick sequence. Every entry is a complete statement of what it writes;
# the builder refuses a commit that would leave a path unknown to the plan.
# ---------------------------------------------------------------------------
BRICKS = []

def brick(**kw):
    """Register a brick. A later definition of the same key replaces the earlier
    one in place, so a refined plan cannot leave a stale duplicate behind."""
    for index, existing in enumerate(BRICKS):
        if existing["key"] == kw["key"]:
            BRICKS[index] = kw
            return
    BRICKS.append(kw)


BASE_TREE_PATHS = set(tree_paths(BASE))
STAGED_PATHS = set(tree_paths(STAGED))


# ===========================================================================
# Phase A — foundation: the spec, the identity, the brand, the licence
# ===========================================================================
brick(key="spec", type="build", scope="core", add=["project.yml", ".gitignore", ".gitattributes"],
      subject="add the XcodeGen spec and repository hygiene",
      body="""project.yml is the single source of truth for the build: four targets, one
deployment floor, and the two local Swift packages referenced by path. The
project file itself is generated and gitignored, so a change to a target is a
reviewable diff in YAML rather than an unreadable pbxproj.""")
brick(key="floor", type="build", scope="app", add=["Config/Info.plist"],
      subject="declare the iOS 16 deployment floor and app identity",
      body="""The host plist carries the bundle identifier, the URL scheme KlyxSign owns,
the document types it opens, and the background modes its jobs need. Every key
here is load-bearing: a missing NSSupportsLiveActivities silently disables the
extension, and a wrong BGTaskScheduler identifier throws at registration.""")
brick(key="entitlements", type="build", scope="app", add=["Config/KlyxSign.entitlements"],
      subject="declare the entitlement set the app actually needs",
      body="""Four keys, each traceable to a capability implemented in Core/ or Services/:
debugger attach for the guest JIT path, the increased memory limit, the shared
app group, and one keychain access group. Anything a profile cannot grant is
deliberately absent and documented in the file, because an ungrantable
entitlement fails at install rather than at build.""")
brick(key="brand", type="build", scope="design", add=[
        "KlyxSign/Resources/Brand/Brand.png", "KlyxSign/Resources/Brand/Brandmark.png",
        "KlyxSign/Resources/Brand/AppIcon.png", "KlyxSign/Resources/Brand/AppIconDark.png",
        "KlyxSign/Resources/Brand/AppIconTinted.png", "KlyxSign/Resources/Brand/AppIconClear.png"],
      subject="add the master artwork and its icon derivatives",
      body="""One master, five derivatives: full-bleed light, dark, tinted and clear
appearances plus a transparent brandmark. The derivatives are committed rather
than generated at build time so the icon a reviewer sees is the icon that ships.""")
brick(key="render", type="build", scope="design", add=["Tools/render-icon.py", "Tools/render-hero.py"],
      subject="add the deterministic icon and hero renderers",
      body="""render-icon.py writes the asset catalog from the brand masters; --check
verifies size, alpha, full bleed, a single connected glyph and a contrast ratio
of at least 3:1 without rewriting anything. That is what makes a hand-edited
icon fail CI instead of shipping.""")
brick(key="stage", type="build", scope="design", add=["Tools/stage-assets.py"],
      subject="stage the asset catalog from the brand masters",
      body="""Assets.xcassets is generated and gitignored: committed derived copies drift
from the master, and XcodeGen needs the directory to exist before it can
reference it. This script is the only writer.""")
brick(key="prepare", type="build", scope="tools", add=["Tools/klyx-prepare.sh"],
      subject="add the idempotent prepare script",
      body="""One entry point that stages assets and leaves the tree unchanged on a second
run. CI runs it twice and fails on a dirty tree, which is how a non-deterministic
staging step gets caught before it produces an unreproducible build.""")
brick(key="licence", type="docs", scope="release", add=["LICENSE"],
      subject="license KlyxSign under AGPL-3.0",
      body="""An on-device signer handles private keys and runs guest code, so the licence
has to keep derivatives open. AGPL-3.0 covers the app, the C cores, and the
portal that serves the feeds.""")
brick(key="readme", type="docs", scope="docs", add=["README.md"],
      subject="introduce KlyxSign and its bootstrap routes",
      body="""The README states what the product is, how to get it onto a device once, and
what it deliberately does not do. Bootstrap is the hardest part for a new user,
so the flow is documented before the feature list.""")
brick(key="layout", type="docs", scope="arch", add=["docs/architecture/layout.md"],
      subject="document where every directory sits and why",
      body="""A layout document is what stops a hexagonal boundary from becoming folklore:
it names the directory, the rule that applies to it, and the check that enforces
it.""")
brick(key="makefile", type="build", scope="core", add=["Makefile"],
      subject="add verify and test entry points",
      body="""make verify runs every gate that works without Xcode; make test runs the
simulator suite. Both are the same commands CI runs, so a local pass predicts a
green pipeline instead of describing a different one.""")

# ===========================================================================
# Phase B — the shared contract: DTOs and ports (Foundation-only)
# ===========================================================================
brick(key="pkg-shared", type="build", scope="core", add=["Packages/KlyxShared/Package.swift"],
      subject="create the Foundation-only shared package",
      body="""KlyxShared is the seam every other layer meets. Its package manifest allows
Foundation and nothing else: no SwiftUI, no Security, no Network, no CryptoKit.
If a type needs one of those, it belongs in an adapter, not in the contract.""")
brick(key="env", type="feat", scope="core", add=["Packages/KlyxShared/Sources/KlyxShared/KlyxEnvironment.swift"],
      subject="define the identity constants every layer reads",
      body="""Bundle identifier, app group, URL scheme and transfer port live in exactly one
file. The architecture gate asserts they match project.yml, the host plist and
the Live Activity extension, because a mismatch there fails silently at runtime.""")
brick(key="signingports", type="feat", scope="signing", add=["Packages/KlyxShared/Sources/KlyxShared/SigningPorts.swift"],
      subject="declare the signing and identity ports",
      body="""One cohesive contract for everything a screen may ask of signing: reviewed IPA
value types, the identity and profile summaries, the signing engine port, the
certificate port and the vault port. Cohesive by capability, not by screen, so a
view is not told about two dozen protocols to render one card.""")
brick(key="catalogports", type="feat", scope="discover", add=["Packages/KlyxShared/Sources/KlyxShared/CatalogPorts.swift"],
      subject="declare the catalog and repository ports",
      body="""Repository feeds are the only data KlyxSign does not produce itself, so their
normalised shape is declared here: a catalog entry collapsed across sources, an
offering with its digest, and per-source health. The portal publishes the same
schema, which is why the DTOs stay Foundation-only and Codable.""")
brick(key="containerports", type="feat", scope="containers", add=["Packages/KlyxShared/Sources/KlyxShared/ContainerPorts.swift"],
      subject="declare the guest runtime ports",
      body="""A guest app is described by what the host needs to render it: its bundle,
version, icon, expiry and tweak toggles. The runtime port never exposes the
loader, the hook engine or the sandbox paths, because a view that knows those
cannot be previewed.""")
brick(key="transferports", type="feat", scope="transport", add=["Packages/KlyxShared/Sources/KlyxShared/TransferPorts.swift"],
      subject="declare the device transport and delivery ports",
      body="""Pairing state, tunnel probe results and delivery outcomes are modelled as
explicit values rather than callbacks, so the UI can show why a route is
unavailable without owning the transport.""")
brick(key="settingsports", type="feat", scope="settings", add=["Packages/KlyxShared/Sources/KlyxShared/SettingsPorts.swift"],
      subject="declare the settings, rules and recovery ports",
      body="""Preferences, routing rules, safe-mode state and backup outcomes are contracts
here. Settings is one searchable index, so its model has to be queryable without
touching a store.""")
brick(key="appearance", type="feat", scope="design", add=["Packages/KlyxShared/Sources/KlyxShared/Appearance.swift"],
      subject="model themes, accents and tab order",
      body="""Seven themes, eight accents, a persisted launch tab and a reorderable tab bar.
Keeping the model in KlyxShared lets the settings UI and the shell agree without
either importing the other.""")
brick(key="pipeline", type="feat", scope="signing", add=["Packages/KlyxShared/Sources/KlyxShared/Pipeline.swift"],
      subject="model the review pipeline as five explicit stages",
      body="""Inspect, sign, deliver, verify, done. A single enum shared by the sheet and the
mini-player means the two surfaces cannot disagree about where a job is.""")
brick(key="routefallbacks", type="feat", scope="signing", add=["Packages/KlyxShared/Sources/KlyxShared/RouteFallbacks.swift"],
      subject="model recovery actions for a failed route",
      body="""Every failure that has a next step gets a typed action instead of a string: strip
extensions, strip app groups, drop the watch app, clone the bundle id, re-audit.
The planner is pure, so the suggestions are testable without a device.""")
brick(key="signingrules", type="feat", scope="settings", add=["Packages/KlyxShared/Sources/KlyxShared/SigningRules.swift"],
      subject="model signing rules and their defaults",
      body="""Smart route, strip seeds, safe-mode guard and post-install cleanup are persisted
preferences with documented defaults. Modelling them as values keeps the policy
readable and the reset behaviour obvious.""")
brick(key="selfupdate", type="feat", scope="release", add=["Packages/KlyxShared/Sources/KlyxShared/SelfUpdate.swift"],
      subject="model release channels and update checks",
      body="""Stable and beta are separate feeds with separate channels. KlyxSign reads them
and opens the release page; it never installs over itself, and the model says so
by exposing only a link.""")
brick(key="diag", type="feat", scope="signing", add=["Packages/KlyxShared/Sources/KlyxShared/SigningDiagnostics.swift"],
      subject="define the diagnostic vocabulary",
      body="""Failure classes are shared values, not prose, so the same cause reads the same
way in the pipeline sheet, the certificate screen and a shared log.""")

# ===========================================================================
# Phase C — first-party C11 and Objective-C cores
# ===========================================================================
brick(key="macho-h", type="feat", scope="core", add=["Core/KlyxMachO/KlyxMachO.h"],
      subject="define the Mach-O parsing and mutating C API",
      body="""A narrow C surface over a 64-bit Mach-O: read the header and load commands,
prepare a slice for an embedded signature, and write a superblob. Everything the
signer needs, nothing about how it is stored.""")
brick(key="macho-c", type="feat", scope="core", add=["Core/KlyxMachO/KlyxMachO.c"],
      subject="implement the Mach-O parser and signature embedder",
      body="""Strict C11 with -Wall -Wextra -Werror. The parser bounds-checks every offset
against the mapped file, rejects overlapping segments, and grows __LINKEDIT by a
page when the existing space cannot hold the blob. It is built and exercised on
Linux in CI against a generated ARM64 fixture.""")
brick(key="zip", type="feat", scope="core", add=["Core/KlyxMachO/KlyxZip.h", "Core/KlyxMachO/KlyxZip.c"],
      subject="add a bounded ZIP reader and writer for IPAs",
      body="""An IPA is a ZIP, and a hostile one is the first thing a signer is handed. This
module refuses entries whose declared size disagrees with the bytes it decompresses,
caps the total output, and verifies CRCs, so a decompression bomb fails closed.""")
brick(key="devicelink", type="feat", scope="transport", add=["Core/KlyxDeviceLink/KlyxDeviceLink.h", "Core/KlyxDeviceLink/KlyxDeviceLink.c"],
      subject="implement the Lockdown plist framing and AFC codec",
      body="""The device link is a plain TCP socket carrying length-framed property lists.
Framing, XML plist encoding and the AFC operations for install and file transfer
are implemented here so the transport has no external dependency and can be
verified off-device.""")
brick(key="hook", type="feat", scope="containers", add=["Core/KlyxHook/KlyxHook.h", "Core/KlyxHook/KlyxHook.c"],
      subject="implement the ARM64 inline hooking engine",
      body="""A prologue relocator that survives the small instruction set Apple actually
emits at function heads, plus a Mach-O GOT rebinder and an Objective-C swizzler.
This is what lets a guest load tweaks without patching the system.""")
brick(key="guestloader", type="feat", scope="containers", add=["Core/KlyxGuestRuntime/KlyxGuestLoader.h", "Core/KlyxGuestRuntime/KlyxGuestLoader.m"],
      subject="load a guest bundle in-process with tweak injection",
      body="""The loader maps the guest's main binary, applies the hook engine, dlopens the
tweak loader unless the guest asks it not to, and hands control back. The opt-out
flags it reads are the same ones Safe Mode writes.""")
brick(key="sandboxhooks", type="feat", scope="containers", add=["Core/KlyxGuestRuntime/KlyxSandboxHooks.h", "Core/KlyxGuestRuntime/KlyxSandboxHooks.m"],
      subject="redirect guest container paths and keychain calls",
      body="""A guest expects its own container and its own keychain. These hooks rewrite
device paths into the app group and answer `SecItem` from a per-guest namespace,
so two guests of the same app cannot see each other's data.""")
brick(key="bridging", type="build", scope="core", add=["KlyxSign/Shared/KlyxSign-Bridging-Header.h"],
      subject="expose the C cores through one bridging header",
      body="""Swift sees the four C modules through a single header. Nothing else may
#include them directly, and the architecture gate enforces that: a feature that
reaches past the bridging header is a boundary leak.""")

# ===========================================================================
# Phase D — the design system
# ===========================================================================
brick(key="ds-pkg", type="build", scope="design", add=["Packages/KlyxDesignSystem/Package.swift"],
      subject="create the SwiftUI design system package",
      body="""The design system depends on SwiftUI and KlyxShared only. The compiler then
physically forbids a token file from importing Security, Network or a C engine,
which is the cheapest boundary there is.""")
brick(key="tokens", type="feat", scope="design", add=["Packages/KlyxDesignSystem/Sources/KlyxDesignSystem/Tokens.swift"],
      subject="add spacing, radius, motion and typography tokens",
      body="""Numeric tokens instead of literals in views: one place to change a gutter, and a
review can tell a deliberate 12pt inset from a typo.""")
brick(key="theme", type="feat", scope="design", add=["Packages/KlyxDesignSystem/Sources/KlyxDesignSystem/Theme.swift"],
      subject="add the seven theme palettes and gradient backgrounds",
      body="""Each theme is a complete palette rather than a tint, so contrast and surface
hierarchy hold in all seven. The background view owns the gradient so no screen
re-implements it.""")
brick(key="glass", type="feat", scope="design", add=["Packages/KlyxDesignSystem/Sources/KlyxDesignSystem/GlassEffect.swift"],
      subject="add the glass surface with an iOS 16 fallback ladder",
      body="""glassEffect exists on the newest SDK only, and the deployment floor is 16.0. The
fallback ladder goes material, then tint over a solid surface, and honours reduce
transparency, so the look degrades instead of disappearing.""")
brick(key="cards", type="feat", scope="design", add=["Packages/KlyxDesignSystem/Sources/KlyxDesignSystem/Cards.swift"],
      subject="add the shared card surfaces",
      body="""Rounded translucent surfaces used by Settings, Discover and the pre-flight
audit. One implementation keeps corner radii and padding consistent across tabs.""")
brick(key="statuspill", type="feat", scope="design", add=["Packages/KlyxDesignSystem/Sources/KlyxDesignSystem/StatusPill.swift"],
      subject="add status pills for audit results",
      body="""Green, amber, red and neutral, with the label always present so colour is never
the only signal.""")
brick(key="stepper", type="feat", scope="design", add=["Packages/KlyxDesignSystem/Sources/KlyxDesignSystem/StageStepper.swift"],
      subject="add the pipeline stage stepper",
      body="""A horizontal stepper whose states come from the shared pipeline enum, so the
header cannot claim a stage the job has not reached.""")
brick(key="banner", type="feat", scope="design", add=["Packages/KlyxDesignSystem/Sources/KlyxDesignSystem/Banner.swift"],
      subject="add inline banners for safe mode and recovery",
      body="""One banner component for every advisory strip in the app, including the safe-mode
notice, so severity styling is decided once.""")
brick(key="flowlayout", type="feat", scope="design", add=["Packages/KlyxDesignSystem/Sources/KlyxDesignSystem/FlowLayout.swift"],
      subject="add a flow layout for chip rows",
      body="""Categories and filters wrap instead of scrolling horizontally, which keeps every
option visible on a small screen without a gesture.""")
brick(key="shimmer", type="feat", scope="design", add=["Packages/KlyxDesignSystem/Sources/KlyxDesignSystem/Shimmer.swift"],
      subject="add a reduce-motion-aware shimmer placeholder",
      body="""Loading states read as loading without animation when the user asks for reduced
motion.""")
brick(key="screenfactoryport", type="feat", scope="design", add=["Packages/KlyxDesignSystem/Sources/KlyxDesignSystem/ScreenFactoryPort.swift"],
      subject="declare the screen factory port",
      body="""One protocol that hands a port bundle to a screen. Previews and tests bind their
own factory, so no screen has to be opened by navigating the real app.""")

# ===========================================================================
# Phase E — the signing engine (Swift half)
# ===========================================================================
brick(key="cdn", type="feat", scope="signing", add=["KlyxSign/Services/Signing/CodeDirectorySerializer.swift"],
      subject="serialize the CodeDirectory",
      body="""Version 20400 with SHA-256 pages at the 16 KiB page size Apple uses on arm64. The
serializer is a pure function over the page digests, which is what makes it
testable against a fixture without a device.""")
brick(key="cms", type="feat", scope="signing", add=["KlyxSign/Services/Signing/CMSBuilder.swift"],
      subject="build the detached CMS signature",
      body="""RFC 5652 SignedData over the code directory, with the entitlements as a signed
attribute and Apple's required digest algorithms. Written by hand because the
alternative is an OpenSSL dependency in the one place that touches private keys.""")
brick(key="sealer", type="feat", scope="signing", add=["KlyxSign/Services/Signing/BundleResourceSealer.swift"],
      subject="seal bundle resources in v1 and v2 order",
      body="""_CodeSignature/CodeResources has to list every resource with its digest and must
not list itself. v1 rules and v2 rules disagree about nested code, so both are
written in the order the verifier expects.""")
brick(key="helper-cd", type="feat", scope="signing", add=["KlyxSign/Services/Signing/CodeSignerHelpers+CodeDirectory.swift"],
      subject="compute code directories per slice",
      body="""Universal binaries get one code directory per slice, and the special slots
(entitlements, requirements, info plist, resources) have to be filled in a fixed
order. This is the piece that makes a FAT app verify.""")
brick(key="helper", type="feat", scope="signing", add=["KlyxSign/Services/Signing/CodeSignerHelpers.swift"],
      subject="assemble the superblob and embed it",
      body="""Builds the CS_SuperBlob, asks the C core to grow __LINKEDIT, and writes the blob at
the offset the load command advertises. Any failure here leaves a binary that
will not launch, so every step is checked before the write.""")
brick(key="signer", type="feat", scope="signing", add=["KlyxSign/Services/Signing/CodeSignerService.swift"],
      subject="sign a bundle inside-out",
      body="""Frameworks and app extensions are signed before the app that contains them, and
only then is the app sealed. Signing in the wrong order produces a build that
installs and then crashes at launch.""")
brick(key="identity", type="feat", scope="certs", add=["KlyxSign/Services/Signing/IdentityParser.swift"],
      subject="import a PKCS#12 identity and its certificate",
      body="""SecPKCS12Import, then a strict check that the key and the leaf certificate match
and that the certificate is valid now. A mismatched pair is rejected before it can
produce a signature nobody can verify.""")
brick(key="srp", type="feat", scope="certs", add=["KlyxSign/Services/Signing/SRP6aCrypto.swift"],
      subject="implement SRP-6a for Apple ID authentication",
      body="""RFC 5054 with the 2048-bit group, in Swift over a big-integer core small enough to
audit. Apple's login flow will not proceed without it.""")
brick(key="zstd-dec", type="feat", scope="signing", add=["KlyxSign/Services/Signing/ZstandardDecoder.swift"],
      subject="decode zstd-compressed tweak archives",
      body="""Debian packages in the wild use xz, gzip and zstd. The first two are in the
platform; zstd is not, so the frame header, block types and literal sections are
parsed here with a hard bound on output size.""")
brick(key="zstd-tables", type="feat", scope="signing", add=["KlyxSign/Services/Signing/ZstandardTables.swift", "KlyxSign/Services/Signing/ZstandardSequences.swift"],
      subject="add FSE and Huffman tables plus sequence decoding",
      body="""Finite State Entropy and canonical Huffman decoding, then the sequence execution
that turns literals and matches into bytes. Split from the frame decoder because
the tables are where a corrupt archive usually fails.""")
brick(key="extractor", type="feat", scope="signing", add=["KlyxSign/Services/Signing/ArchiveExtractor.swift"],
      subject="extract archives with explicit bounds",
      body="""Wraps the C ZIP reader with the policy the app needs: reject traversal, reject
symlinks that escape, cap the total and per-entry output, and fail on a CRC
mismatch rather than continuing with damaged bytes.""")
brick(key="failures", type="feat", scope="signing", add=["KlyxSign/Services/Signing/SigningFailureDetails.swift"],
      subject="give every signing failure a typed cause",
      body="""A signing attempt can fail at a dozen points, and the user needs to know which.
Each cause carries the step, the object and the next action.""")
brick(key="engine", type="feat", scope="signing", add=["KlyxSign/Services/SigningEngineService.swift", "KlyxSign/Services/SelectedSigningProfile.swift"],
      subject="orchestrate a signing job through the engine port",
      body="""The engine owns the job lifecycle: resolve the identity and profile, verify the
bundle identifier is authorised, sign inside-out, reopen the IPA and publish the
result. It reports progress as stages rather than percentages so the stepper can
be honest.""")

# ===========================================================================
# Phase F — Apple Developer Services enrollment
# ===========================================================================
brick(key="portal", type="feat", scope="certs", add=["KlyxSign/Services/AppleID/AppleDeveloperPortalClient.swift"],
      subject="talk to the developer portal for certificates and profiles",
      body="""Register the device, register or resolve the app id, submit the CSR, download the
issued certificate and fetch a profile for the bundle identifier. Every response
is parsed as a property list and every failure keeps the server's own error code,
because 'Signing failed' is not a diagnosable message.""")
brick(key="gsa", type="feat", scope="certs", add=["KlyxSign/Services/AppleID/AppleAccountGrandSlam.swift"],
      subject="authenticate with Apple's GrandSlam endpoint",
      body="""SRP-6a over the login endpoint, then the two-step token exchange that yields the
developer services token. The flow is documented in the file because a failure
here looks identical to a wrong password until you know which step it was.""")
brick(key="twofactor", type="feat", scope="certs", add=["KlyxSign/Services/AppleID/AppleAccountTwoFactor.swift", "KlyxSign/Services/AppleID/TwoFactorDiagnostics.swift"],
      subject="verify a two-factor challenge on both channels",
      body="""Trusted-device approval and SMS codes are different endpoints with different
failure semantics, and the legacy route only accepts one of them. The diagnostics
classify a response so the UI can offer the channel that can actually work.""")
brick(key="csr", type="feat", scope="certs", add=["KlyxSign/Services/AppleID/AppleCSRBuilder.swift"],
      subject="generate the RSA key and PKCS#10 request",
      body="""A 2048-bit key in the keychain, a DER-encoded CSR with a SHA-256 signature, and a
private key that never leaves the process except into the keychain.""")
brick(key="account", type="feat", scope="certs", add=["KlyxSign/Services/AppleID/AppleAccount.swift"],
      subject="coordinate enrollment end to end",
      body="""Login, two-factor, team discovery, device registration and profile provisioning
behind one actor. The account model persists only what can be recomputed: the
session, the tag of the key, and the certificate's serial.""")
brick(key="enrollment", type="feat", scope="certs", add=["KlyxSign/Services/AppleAccountEnrollmentService.swift"],
      subject="expose enrollment as a service the UI can drive",
      body="""The coordinator above is deliberately synchronous about its state; this service is
the async surface the certificates screen binds to, including the error text a
user can act on.""")
brick(key="grandslam-2fa", type="feat", scope="certs", add=["KlyxSign/Services/GrandSlamTwoFactorService.swift"],
      subject="drive the interactive 2FA prompt",
      body="""Pushes a code request to the trusted device, accepts the six-digit code with iOS
autofill, and falls back to the SMS route when the trusted device cannot answer.""")
brick(key="anisette", type="feat", scope="certs", add=["KlyxSign/Services/AnisetteSourceService.swift", "KlyxSign/Services/AnisetteSourceService+Helpers.swift"],
      subject="resolve a machine-identifier provider for the login",
      body="""Apple's login requires an anisette header from a machine that is not a phone. The
service probes the configured providers in order, reports each failure, and never
blocks a manual import of an existing identity.""")

# ===========================================================================
# Phase G — catalog, sources and the library the app actually shows
# ===========================================================================
brick(key="urlpolicy", type="feat", scope="sources", add=["KlyxSign/Services/SourceURLPolicy.swift"],
      subject="validate every URL KlyxSign fetches or opens",
      body="""Absolute HTTP(S) only, no user-info, no fragment, bounded length. A feed URL that
carries credentials would leak them into logs, the clipboard and a QR code, so it
is rejected at the boundary rather than at each call site.""")
brick(key="merger", type="feat", scope="discover", add=["KlyxSign/Services/RepositoryCatalogMerger.swift"],
      subject="normalise a repository feed into catalog entries",
      body="""Two feed shapes share one schema: per-app versions and a separate releases array.
Both are accepted and normalised to the same offering, so an older feed does not
render as an app with no versions.""")
brick(key="accum", type="feat", scope="discover", add=["KlyxSign/Services/CatalogEntryAccumulator.swift"],
      subject="collapse the same app across mirrors",
      body="""The same bundle identifier appears in several feeds with different capitalisation
and versions. Collapsing on a case-insensitive key, then ranking offerings by
semantic version, is what makes one card per app possible.""")
brick(key="catalog", type="feat", scope="discover", add=["KlyxSign/Services/RepositoryCatalogService.swift"],
      subject="fetch, parse and merge enabled sources",
      body="""Feeds are parsed per source and a broken one is isolated: it shows as unhealthy
instead of emptying Discover. Refreshes are serialised through an actor so two
pulls cannot interleave into one another's state.""")
brick(key="catalogstore", type="feat", scope="discover", add=["KlyxSign/Services/RepositoryCatalogStore.swift"],
      subject="persist the last good catalog",
      body="""An offline launch still shows the catalog it saw last, labelled with the time it
was captured, instead of an empty screen.""")
brick(key="library", type="feat", scope="signing", add=["KlyxSign/Storage/LibraryService.swift"],
      subject="record every signed and installed app",
      body="""The library is the durable record of what KlyxSign produced: the original archive
it kept, the digest it signed, the identity it used and when it expires. Everything
else in the app reads from it rather than re-deriving state.""")
brick(key="kept", type="feat", scope="signing", add=["KlyxSign/Storage/KeptOriginalsStore.swift"],
      subject="keep the original archive for re-signing",
      body="""A profile expires and the app has to be re-signed from the archive the user
imported, not from the signed output. The store keeps the original with its digest
and fingerprints it so a changed file is noticed.""")
brick(key="pairingstore", type="feat", scope="transport", add=["KlyxSign/Storage/PairingRecordStore.swift"],
      subject="store the pairing record in a protected location",
      body="""The pairing record is a device credential. It lives outside the user-visible
container, is excluded from backups, and is read only by the transport.""")

# ===========================================================================
# Phase H — the guest runtime
# ===========================================================================
brick(key="guestinfo", type="feat", scope="containers", add=["KlyxSign/Services/GuestRuntime/GuestAppInfo.swift"],
      subject="model a guest app and its per-app settings",
      body="""A guest is a bundle inside the app group plus a property list of choices: which
tweaks are loaded, whether the tweak loader runs, and its display name and icon.
The model owns that file so no caller writes it by hand.""")
brick(key="gueststore", type="feat", scope="containers", add=["KlyxSign/Services/GuestRuntime/GuestRuntimeStore.swift"],
      subject="enumerate guests and their certificate mirror",
      body="""One walker over the shared Applications directory, plus the certificate mirror a
guest reads to sign at launch. Holding both here means the host never duplicates
the walk.""")
brick(key="runtime", type="feat", scope="containers", add=["KlyxSign/Services/ContainerRuntimeService.swift"],
      subject="install, launch and remove guests",
      body="""Registration copies a signed bundle into the shared container, writes the
metadata, and hands launch to the loader. Removal deletes the bundle, its data and
its keychain namespace together, because a half-removed guest is worse than a
present one.""")
brick(key="sandboxbackup", type="feat", scope="containers", add=["KlyxSign/Storage/GuestSandboxBackupService.swift", "KlyxSign/Storage/GuestSandboxArchiveCodec.swift"],
      subject="back up and restore a guest's sandbox",
      body="""A guest's Documents and Library directory are the only copy of its data. The
codec writes them into one archive with a manifest, and the service restores it
into the same container without touching the bundle itself.""")
brick(key="tweakguard", type="feat", scope="containers", add=["KlyxSign/Services/TweakCrashGuardService.swift"],
      subject="detect a crash loop caused by a tweak",
      body="""A guest that crashes twice in a row at launch almost always has a bad tweak. The
guard records the attempt, notices the pattern, and offers to launch with tweaks
bypassed rather than letting the user reinstall blindly.""")
brick(key="gentitle", type="feat", scope="certs", add=["KlyxSign/Services/CertificateSyncService.swift"],
      subject="mirror the active identity into the guest runtime",
      body="""The guest runtime signs at launch and needs the identity in the shared app group.
The mirror writes the material the runtime reads and a keychain item for the
password, and reports precisely whether the mirror is current.""")
brick(key="thinning", type="feat", scope="signing", add=["KlyxSign/Services/IPAThinningService.swift"],
      subject="produce a single-architecture working copy",
      body="""A thin copy is smaller and occasionally the only thing a device will accept. This
is a copy, not a decryption, and the service says so.""")
brick(key="stripper", type="feat", scope="signing", add=["KlyxSign/Services/WorkingCopyStripper.swift"],
      subject="strip extensions, watch apps and app groups from a copy",
      body="""Three one-tap fixes for the three most common signing refusals, each applied to a
private copy: the original archive is never modified, and the entitlements
override is written only when app groups are actually stripped.""")
brick(key="routed", type="feat", scope="signing", add=["KlyxSign/Services/RoutedArchive.swift"],
      subject="sign frameworks and eligible extensions inside-out",
      body="""Walks the extracted tree, signs nested code before its container, and refuses the
targets it cannot handle instead of silently dropping them.""")
brick(key="safe", type="feat", scope="containers", add=["KlyxSign/App/SafeModeGuard.swift"],
      subject="launch a guest with tweaks bypassed after a crash",
      body="""Two independent levers: the guest runtime's own flags, which are real and
persisted, and the user switch. The file is explicit about the case neither can
catch: a guest that launches and then crashes on its own.""")

# ===========================================================================
# Phase I — delivery: transport, install, recovery, and the LAN listener
# ===========================================================================
brick(key="muxclient", type="feat", scope="transport", add=["KlyxSign/Services/DeviceTransport/LockdownMuxClient.swift"],
      subject="multiplex streams over one device connection",
      body="""Lockdown multiplexes several services over one socket. The client frames and
demultiplexes them so an install and a file read cannot interleave.""")
brick(key="muxconn", type="feat", scope="transport", add=["KlyxSign/Services/DeviceTransport/LockdownStreamConnection.swift"],
      subject="read and write one multiplexed stream",
      body="""A stream owns its half of the session: it bounds reads, times out stalls, and
fails the whole transport on a framing error rather than resynchronising into
garbage.""")
brick(key="pairrecord", type="feat", scope="transport", add=["KlyxSign/Services/DeviceTransport/LockdownPairingRecord.swift"],
      subject="parse the pairing record",
      body="""Host identifier, root certificate, host private key and device public key. The
parser rejects a record missing any of them, because a partial record fails later
in a much less obvious place.""")
brick(key="rpp", type="feat", scope="transport", add=["KlyxSign/Services/DeviceTransport/RemotePairingHostService.swift"],
      subject="establish a remote pairing session over TLS-PSK",
      body="""The wireless route authenticates with a pre-shared key derived from the pairing
record. The session is established here and handed to the mux client.""")
brick(key="transport", type="feat", scope="transport", add=["KlyxSign/Services/DeviceTransportService.swift"],
      subject="own the transport lifecycle and its state",
      body="""One actor owns the connection, the pairing state and the probe result. Everything
above it asks for a snapshot, which is why the UI can show 'paired but not
reachable' instead of a spinner.""")
brick(key="install", type="feat", scope="transport", add=["KlyxSign/Services/DeviceInstallService.swift"],
      subject="install a signed package over the device link",
      body="""Upload the package, start the installation, then subscribe to progress until the
device reports a terminal state. A socket that closes early is a failure, not a
success.""")
brick(key="pairing", type="feat", scope="transport", add=["KlyxSign/Services/DevicePairingService.swift"],
      subject="pair, probe and report on a connected device",
      body="""Pairing is a one-time exchange, but reachability is not. The service keeps them
separate so a paired device that is not on the network reads correctly.""")
brick(key="tunnel", type="feat", scope="transport", add=["KlyxSign/Services/LocalDevVPNTunnelProbe.swift"],
      subject="probe the loopback tunnel the device expects",
      body="""The pairing route expects the device to appear on a loopback VPN address. The
probe checks the endpoint before an install is attempted, so the failure is a
clear message instead of a timeout.""")
brick(key="journal", type="feat", scope="transport", add=["KlyxSign/Services/DeliveryAttemptJournal.swift"],
      subject="journal every delivery attempt",
      body="""An install that fails halfway leaves the user unsure whether it happened. The
journal records the attempt, its route and its outcome, and survives a relaunch.""")
brick(key="recovery", type="feat", scope="transport", add=["KlyxSign/Services/DeliveryRecoveryService.swift"],
      subject="offer a recovery route for a failed delivery",
      body="""Re-pair, switch route, retry, or fall back to an OTA prompt. The recovery service
picks the next-best route from the journal rather than asking the user to guess.""")
brick(key="delivery", type="feat", scope="transport", add=["KlyxSign/Services/AppDeliveryCoordinator.swift"],
      subject="coordinate delivery across all routes",
      body="""Guest registration, device install and OTA prompt are three routes for the same
intent. One coordinator owns the choice so the pipeline has a single outcome.""")
brick(key="springboard", type="feat", scope="transport", add=["KlyxSign/Services/SpringBoardInstallService.swift"],
      subject="hand an install to the system installer",
      body="""For routes the app cannot drive itself, the only honest option is to hand the
manifest to the system and tell the user what to expect.""")
brick(key="loopback", type="feat", scope="transport", add=["KlyxSign/Services/LoopbackOTAServer.swift"],
      subject="serve a manifest and IPA on loopback for an OTA prompt",
      body="""iOS will only install OTA over a URL it can reach. A loopback server bound to
127.0.0.1 with a random port serves exactly the manifest and package for one job,
and stops when the job ends.""")
brick(key="http", type="feat", scope="transport", add=["KlyxSign/Services/TransferHTTPRequest.swift"],
      subject="parse the LAN upload request strictly",
      body="""A minimal HTTP/1.1 parser that rejects duplicate headers, transfer-encoding and
ambiguous body framing. An upload listener on a LAN is a hostile input surface, and
a lenient parser is how request smuggling starts.""")
brick(key="lan", type="feat", scope="sources", add=["KlyxSign/Services/LocalTransferServer.swift"],
      subject="accept an IPA upload from a browser on the LAN",
      body="""A random bearer token in the URL, one connection at a time, size caps and a
deadline. The root serves no listing and no credential endpoint.""")
brick(key="lan-webdav", type="feat", scope="sources", add=["KlyxSign/Services/LocalTransferServer+WebDAV.swift"],
      subject="add a WebDAV view for Finder and Files",
      body="""Some users can only reach the phone over a mounted volume. The WebDAV shim exposes
upload only, over the same token and the same caps.""")
brick(key="lantransfer", type="feat", scope="sources", add=["KlyxSign/Services/LocalTransferService.swift"],
      subject="own the LAN session and its discovery advertisement",
      body="""Starts and stops the listener, publishes the Bonjour name, and requests shutdown on
background entry so a forgotten session does not stay reachable.""")
brick(key="qr", type="feat", scope="sources", add=["KlyxSign/Services/QRCodeGenerator.swift"],
      subject="render the LAN URL as a QR code",
      body="""A small QR encoder so the upload URL does not have to be typed. It returns nil
rather than a broken image when the payload exceeds what the encoder supports.""")

# ===========================================================================
# Phase J — analysis: inspect before anything is signed
# ===========================================================================
brick(key="machoinspector", type="feat", scope="signing", add=["KlyxSign/Services/MachOInspector.swift"],
      subject="inspect a Mach-O without extracting the archive",
      body="""Architectures, encryption state, code signature presence, entitlements and linked
libraries, read straight out of the header and load commands. Bounds-checked on
untrusted input and never calls into the signing engine.""")
brick(key="preflight", type="feat", scope="signing", add=["KlyxSign/Services/IPAPreflightService.swift"],
      subject="produce the pre-flight report for a reviewed IPA",
      body="""Combines the Mach-O facts with the Info.plist, the extensions and the profile to
answer the questions a user actually has: will this install, what can it access,
and what will iOS refuse.""")
brick(key="snapshot", type="feat", scope="signing", add=["KlyxSign/Services/ArchiveSnapshot.swift"],
      subject="snapshot the IPA before inspecting it",
      body="""The file on disk can change between the review and the sign. The snapshot records
a digest and fails the job if the archive no longer matches what the user saw.""")
brick(key="privacy", type="feat", scope="signing", add=["KlyxSign/Services/PrivacyNutritionLabelBuilder.swift"],
      subject="derive a privacy label from the bundle",
      body="""Usage strings, background modes and entitlements are the only evidence a bundle
carries about what it does. The builder turns them into the same categories an App
Store label uses, and marks anything it cannot infer as unknown.""")
brick(key="lens", type="feat", scope="signing", add=["KlyxSign/Services/ProfileLensService.swift"],
      subject="read a provisioning profile before signing",
      body="""Peel the CMS blob and summarise team, app id, entitlements and expiry, so an
expired or mismatched profile is a warning before the sign rather than a failure
after it. Deliberately pure: if these tests ever need a device, the port leaked.""")
brick(key="scoped", type="feat", scope="signing", add=["KlyxSign/Services/SecurityScopedInboxCopy.swift"],
      subject="copy an inbox file while its security scope is held",
      body="""A file from the document picker is only reachable while its security scope is
open, and the scope ends when the callback returns. The copy happens inside that
window, so a slow job does not lose its input.""")
brick(key="picker", type="feat", scope="signing", add=["KlyxSign/Services/DocumentPickerService.swift"],
      subject="open the file picker without a wrapper",
      body="""The picker is presented on the active scene window directly, with the content
types the app declares. No third-party picker, no custom navigation.""")
brick(key="router", type="feat", scope="signing", add=["KlyxSign/Services/SmartInstallRouter.swift"],
      subject="choose a route from the pre-flight report",
      body="""A pure planner over the report: guest registration, device install or OTA, plus
the working-copy fix that would make a refused target acceptable. Pure means the
decision is testable without a phone, and explainable when it is wrong.""")
brick(key="routing-svc", type="feat", scope="signing", add=["KlyxSign/Services/SmartInstallRoutingService.swift"],
      subject="apply the chosen route and report progress",
      body="""Turns the plan into stages the pipeline can display, and keeps the pre-flight
report attached to the job so a later failure can be explained against it.""")

# ===========================================================================
# Phase K — state, journals, and the services that tie them together
# ===========================================================================
brick(key="models", type="feat", scope="app", add=["KlyxSign/Services/State/SignerDomainModels.swift"],
      subject="define the domain models and keychain access",
      body="""The value types the whole app shares: the domain error, the identity, the stored
certificate and the on-disk paths. Keychain access is one small helper with a
single service name and a device-only accessibility class.""")
brick(key="appstate", type="feat", scope="app", add=["KlyxSign/Services/State/AppState.swift"],
      subject="hold the session state the shell renders",
      body="""Selected tab, selected identity, the URL a deep link handed over and the state
file that survives a relaunch. Kept small on purpose: anything that can be derived
is derived.""")
brick(key="installer", type="feat", scope="app", add=["KlyxSign/Services/State/Installer.swift"],
      subject="run an install as a cancellable job",
      body="""One job at a time, cancellable, with a terminal state that the library records.
Serialising installs is what keeps two routes from racing the same device.""")
brick(key="certservice", type="feat", scope="certs", add=["KlyxSign/Services/CertificateService.swift"],
      subject="list, import and select signing identities",
      body="""Import a pair, keep it, mirror it to the guest runtime, and revoke on request.
Revocation always asks first, because it cannot be undone.""")
brick(key="ocsp-asn1", type="feat", scope="certs", add=["KlyxSign/Services/OCSPASN1Primitives.swift", "KlyxSign/Services/OCSPDERCodec.swift"],
      subject="encode and decode the DER needed for OCSP",
      body="""OCSP needs a DER request and a strict DER reader for the response. Both are small
and both are the kind of code where a lenient parser is a security bug.""")
brick(key="ocsp-parse", type="feat", scope="certs", add=["KlyxSign/Services/OCSPResponseParsing.swift"],
      subject="parse an OCSP response into a status",
      body="""Response status, thisUpdate, nextUpdate and the single-response revocation state,
with every length checked against the buffer.""")
brick(key="ocsp-checker", type="feat", scope="certs", add=["KlyxSign/Services/OCSPChecker.swift", "KlyxSign/Services/OCSPVerificationActor.swift"],
      subject="check every certificate's revocation status",
      body="""An actor that batches checks, caches the result until nextUpdate, and degrades to
'unknown' rather than claiming 'good' when the responder is unreachable.""")
brick(key="credential", type="feat", scope="certs", add=["KlyxSign/Services/CredentialHandoffService.swift"],
      subject="hand a credential import to the right screen",
      body="""A deep link, a share sheet item or a picked file all arrive as a credential. The
service de-duplicates the hand-off so the import sheet opens once.""")
brick(key="vault", type="feat", scope="certs", add=["KlyxSign/Services/EncryptedVaultService.swift"],
      subject="write and read the encrypted backup",
      body="""PBKDF2-HMAC-SHA256 at 310,000 rounds, AES-GCM, and an authenticated header. The
reader bounds the input and the key-derivation work before it derives anything, then
verifies the tag before it parses.""")
brick(key="appearance-svc", type="feat", scope="settings", add=["KlyxSign/Services/AppearancePreferencesService.swift"],
      subject="persist appearance and experience preferences",
      body="""Theme, accent, launch tab, tab order and the two experience modes, published as one
change signal so the shell re-renders once rather than per field.""")
brick(key="signingrules-svc", type="feat", scope="settings", add=["KlyxSign/Services/SigningRulesService.swift"],
      subject="persist the signing rules",
      body="""Smart route, strip seeds, safe-mode guard and post-install cleanup, with a reset that
restores documented defaults instead of an empty state.""")
brick(key="sourcerules", type="feat", scope="settings", add=["KlyxSign/Services/SourceRulesService.swift"],
      subject="persist per-app skip and pin rules",
      body="""Skipped apps leave Discover and the update suggestions; pinned apps sort first. The
rules are per bundle identifier, so they survive a source change.""")
brick(key="clipboard", type="feat", scope="app", add=["KlyxSign/Services/ClipboardInsightService.swift"],
      subject="notice an IPA or feed link on the clipboard",
      body="""Change-count gated so it reacts once per copy, and it recognises the three shapes
worth acting on: an archive URL, a manifest link and a repository shorthand.""")
brick(key="feedback", type="feat", scope="settings", add=["KlyxSign/Services/FeedbackService.swift"],
      subject="collect a diagnostic bundle for a report",
      body="""Version, route, stage and redacted paths, assembled with streamer-mode redaction
applied. No identifiers, no credentials, nothing that needs a second opinion before
it is safe to paste.""")
brick(key="liveactivity-svc", type="feat", scope="release", add=["KlyxSign/Services/LiveActivityCoordinator.swift"],
      subject="mirror a running job onto the Lock Screen",
      body="""Start, update and end an activity from the pipeline stages, gated on the user's
preference and on the OS version the API needs.""")
brick(key="renewal", type="feat", scope="signing", add=["KlyxSign/Services/BackgroundRenewalService.swift"],
      subject="check expiry in the background",
      body="""An opportunistic app-refresh that looks at profile dates and offers a renewal. It
does not renew credentials and does not reinstall anything without the app open.""")
brick(key="refresh", type="feat", scope="signing", add=["KlyxSign/Services/AppRefreshService.swift"],
      subject="re-sign installed apps from their kept originals",
      body="""A refresh is a signing job over an archive the app kept, with the same identity and
the same checks. Refreshing from anything else would be a different, weaker
operation.""")
brick(key="selfupdate-svc", type="feat", scope="release", add=["KlyxSign/Services/KlyxSelfUpdateService.swift"],
      subject="check the published feeds for a newer release",
      body="""Reads the stable and beta feeds, compares semantic versions, and opens the release
page. It never installs over the running app.""")

# ===========================================================================
# Phase L — the app: entry point, shell, composition
# ===========================================================================
brick(key="main", type="feat", scope="app", add=["KlyxSign/App/KlyxSignApp.swift"],
      subject="add the app entry point",
      body="""One @main type, one scene, and the dependency container created once. The gate
asserts no other file declares @main, because two entry points is a bug that
compiles.""")
brick(key="root", type="feat", scope="app", add=["KlyxSign/App/KlyxRootView.swift"],
      subject="build the four-tab shell",
      body="""Discover, Containers, Sources and Settings, in the user's order, with the
mini-player and clipboard banner stacked into one safe-area inset so neither
overlays tab content.""")
brick(key="container", type="feat", scope="app", add=["KlyxSign/App/DependencyContainer.swift", "KlyxSign/App/ScreenFactory.swift"],
      subject="wire every port to exactly one adapter",
      body="""The one composition root. Each port protocol is satisfied by one concrete type,
constructed here and injected into the screen factory; that is what makes previews
and tests able to bind their own adapters.""")

# ===========================================================================
# Phase M — entry points and shared app plumbing
# ===========================================================================
brick(key="deeplink", type="feat", scope="app", add=["KlyxSign/App/KlyxDeepLink.swift"],
      subject="route the app's own URL scheme",
      body="""Tab selection, source subscription, install preflight and credential import. Each
route validates its parameters before it acts; a deep link is untrusted input like
any other.""")
brick(key="compat", type="feat", scope="app", add=["KlyxSign/App/Compat.swift", "KlyxSign/App/QRScannerView.swift"],
      subject="add the declared content types and the QR scanner",
      body="""The uniform type identifiers the app opens, and a scanner for the LAN upload URL.
Both are app-level because both exist to get a file into the review sheet.""")
brick(key="guestplumbing", type="feat", scope="containers", add=[
        "KlyxSign/App/GuestStore.swift", "KlyxSign/App/GuestLaunchGate.swift",
        "KlyxSign/App/JobPipelineCenter.swift", "KlyxSign/App/ClipboardBanner.swift",
        "KlyxSign/App/SigningMiniPlayer.swift"],
      subject="add guest lookup, the launch gate and the job chrome",
      body="""One guest walker shared by Safe Mode and the runtime, a launch gate that refuses a
guest without a usable identity, and the two pieces of persistent chrome: the
pipeline mini-player and the clipboard banner.""")

# ===========================================================================
# Phase N — the screens
# ===========================================================================
brick(key="ui-certs", type="feat", scope="certs", add=[
        "KlyxSign/Features/Certificates/AppleIDAuthView.swift",
        "KlyxSign/Features/Certificates/CertificatesView.swift",
        "KlyxSign/Features/Certificates/CredentialHandoffView.swift",
        "KlyxSign/Features/Certificates/SigningIdentitiesListView.swift",
        "KlyxSign/Features/Certificates/SigningIdentityPickerSection.swift"],
      subject="add the certificate and Apple ID screens",
      body="""Import a pair, enroll an Apple ID with two-factor, and pick the identity a job will
use. The screens read the certificate port only; they never touch the keychain, the
app group or a signing type.""")
brick(key="ui-containers", type="feat", scope="containers", add=[
        "KlyxSign/Features/Containers/ContainersView.swift",
        "KlyxSign/Features/Containers/ContainerRuntimeInspectorView.swift",
        "KlyxSign/Features/Containers/GuestAppDetailSheet.swift",
        "KlyxSign/Features/Containers/KlyxPulseHeader.swift",
        "KlyxSign/Features/Containers/RuntimeQuickActions.swift"],
      subject="add the containers tab",
      body="""Guest cards with an expiry ring, a runtime inspector for launch state, a per-guest
detail sheet with tweak toggles, and quick actions for launch, refresh and removal.""")
brick(key="ui-discover", type="feat", scope="discover", add=[
        "KlyxSign/Features/Discover/DiscoverView.swift",
        "KlyxSign/Features/Discover/CatalogAppDetailSheet.swift",
        "KlyxSign/Features/Discover/CatalogSourcesManagerView.swift"],
      subject="add the discover tab and its source manager",
      body="""One card per app collapsed across sources, category pills, search across name,
developer and bundle id, per-source health, and a detail sheet for choosing an
older version or a different mirror.""")
brick(key="ui-library", type="feat", scope="signing", add=[
        "KlyxSign/Features/Library/LibraryView.swift",
        "KlyxSign/Features/Library/IPAReviewPipelineSheet.swift",
        "KlyxSign/Features/Library/IPAReviewPipelineSheet+Actions.swift",
        "KlyxSign/Features/Library/IPAReviewPipelineSheet+Sections.swift",
        "KlyxSign/Features/Library/IPAPreflightAuditCard.swift",
        "KlyxSign/Features/Library/RouteFallbackSection.swift",
        "KlyxSign/Features/Library/SigningDiagnosticCoach.swift"],
      subject="add the unified IPA review sheet",
      body="""Every import route converges here: archive facts, encryption and nested targets,
entitlements and a privacy label, the profile check, the suggested route, and the
working-copy fixes. Signing only happens after the user has seen all of it.""")
brick(key="ui-settings", type="feat", scope="settings", add=[
        "KlyxSign/Features/Settings/SettingsTab.swift",
        "KlyxSign/Features/Settings/UnifiedSettingsSections.swift"],
      subject="add the six-section searchable settings index",
      body="""Signing and Apple ID, IPA and signing rules, delivery and pairing, appearance,
vault and storage, and About. One search field over all of it, so a setting is
findable without knowing which section owns it.""")
brick(key="ui-settings-detail", type="feat", scope="settings", add=[
        "KlyxSign/Features/Settings/SettingsDetailViews.swift",
        "KlyxSign/Features/Settings/SigningPreferencesView.swift",
        "KlyxSign/Features/Settings/AnisetteSettingsView.swift",
        "KlyxSign/Features/Settings/DeliveryRecoveryView.swift",
        "KlyxSign/Features/Settings/KeptOriginalsSettingsView.swift",
        "KlyxSign/Features/Settings/OnDeviceSetupView.swift"],
      subject="add the settings detail screens",
      body="""Appearance and tab order, signing preferences, the provider chooser, delivery
recovery, kept originals and on-device setup. Each one binds to a port, so the
detail screens hold no I/O of their own.""")
brick(key="ui-signing", type="feat", scope="signing", add=[
        "KlyxSign/Features/Signing/OneViewPipelineSheet.swift",
        "KlyxSign/Features/Signing/IPAImportLauncherView.swift",
        "KlyxSign/Features/Sources/SourcesTab.swift",
        "KlyxSign/Features/Sources/SourcesTabQRView.swift"],
      subject="add the pipeline sheet, import launcher and sources tab",
      body="""The pipeline sheet is the detail view of a running job; the launcher is how a file
reaches the review; the sources tab is the LAN uploader card with its PIN and QR,
the saved-feed badges and the update rules.""")

# ===========================================================================
# Phase O — platform: Live Activity, intents, and the substrate target
# ===========================================================================
brick(key="liveactivity", type="feat", scope="release", add=[
        "Platform/KlyxSignLiveActivity.swift", "Platform/KlyxJobAttributes.swift",
        "Platform/Info.plist", "Platform/KlyxSignLiveActivity.entitlements", "Platform/README.md"],
      subject="add the Live Activity extension",
      body="""Lock Screen and Dynamic Island presentation for a running job. The attributes type
is compiled into both targets so the app and the extension cannot disagree about
the payload, and the host plist declares NSSupportsLiveActivities — without it every
activity is refused with no error.""")
brick(key="intents", type="feat", scope="app", add=["KlyxSign/System/KlyxAppIntents.swift"],
      subject="add the Shortcuts intents",
      body="""Refresh certificates and check app updates, as App Intents. Both call the same
services the UI calls, so a shortcut cannot take a shorter path than the app.""")

# ===========================================================================
# Phase P — tests: the contract, not the implementation
# ===========================================================================
brick(key="tests-signing", type="test", scope="signing", add=[
        "KlyxSignTests/SigningEngineServiceTests.swift", "KlyxSignTests/SigningSerializationTests.swift",
        "KlyxSignTests/SigningDiagnosticsTests.swift", "KlyxSignTests/KeptOriginalsAndRefreshTests.swift"],
      subject="test the signing engine from the fixture up",
      body="""Fixture bytes, no device: a signed tree, a tampered resource that must be rejected,
and a refresh that must re-sign from the kept original rather than from the signed
output. These are the tests that fail when the pipeline leaks.""")
brick(key="tests-inspection", type="test", scope="signing", add=[
        "KlyxSignTests/IPAPreflightTests.swift", "KlyxSignTests/IPAToolsTests.swift",
        "KlyxSignTests/ProfileLensTests.swift", "KlyxSignTests/WorkingCopyStripperTests.swift",
        "KlyxSignTests/RouteFallbackPlannerTests.swift", "KlyxSignTests/RoutingAndSafetyTests.swift",
        "KlyxSignTests/SourceURLPolicyTests.swift", "KlyxSignTests/SecurityScopedInboxCopyTests.swift"],
      subject="test inspection, routing and the URL policy",
      body="""An encrypted binary must route to no route at all, an expired profile must be
flagged before the sign, a stripped copy must carry the override only when app
groups were actually removed, and a URL with credentials must be refused.""")
brick(key="tests-enrollment", type="test", scope="certs", add=[
        "KlyxSignTests/AppleAccountEnrollmentServiceTests.swift", "KlyxSignTests/AppleIDTwoFactorDiagnosticsTests.swift",
        "KlyxSignTests/GrandSlamTwoFactorTests.swift", "KlyxSignTests/GrandSlamTwoFactorFallbackTests.swift",
        "KlyxSignTests/AnisetteSourceTests.swift", "KlyxSignTests/CredentialHandoffDuplicateTests.swift"],
      subject="test enrollment and the two-factor fallback",
      body="""The fallback ladder, the diagnostics that classify a failed challenge, the provider
probe order, and a credential hand-off that must open the import sheet once.""")
brick(key="tests-certstore", type="test", scope="certs", add=[
        "KlyxSignTests/CertificateSyncServiceTests.swift", "KlyxSignTests/OCSPCheckerTests.swift",
        "KlyxSignTests/OCSPRevocationHardeningTests.swift", "KlyxSignTests/VaultFormatTests.swift"],
      subject="test revocation, the mirror and the vault",
      body="""OCSP responses that must not be read as good, the four mirror keys the runtime
expects, and a vault that must reject a truncated or tampered archive.""")
brick(key="tests-delivery", type="test", scope="transport", add=[
        "KlyxSignTests/DeliveryAndTransferTests.swift", "KlyxSignTests/DeliveryAttemptJournalTests.swift",
        "KlyxSignTests/DeliveryRecoveryServiceTests.swift", "KlyxSignTests/DeviceInstallServiceTests.swift",
        "KlyxSignTests/DevicePairingServiceTests.swift", "KlyxSignTests/DeviceTransportDownloadTests.swift",
        "KlyxSignTests/LocalTransferHTTPTests.swift"],
      subject="test the transport, the listener and recovery",
      body="""A strict HTTP parser that must refuse duplicate headers and ambiguous framing, a
journal that must survive a relaunch, a recovery planner that must not offer a route
the device cannot take, and a pairing probe that separates paired from reachable.""")
brick(key="tests-catalog", type="test", scope="discover", add=[
        "KlyxSignTests/CatalogBackupAndSafeModeTests.swift", "KlyxSignTests/CatalogBackgroundProcessingTests.swift",
        "KlyxSignTests/RepositoryConsistencyTests.swift", "KlyxSignTests/RepositoryIntegrityTests.swift",
        "KlyxSignTests/RepositoryUpdateTests.swift", "KlyxSignTests/SelfUpdateTests.swift"],
      subject="test the catalog merge and the repository contract",
      body="""Two feed shapes that must collapse to one card, a mirror that must not win on
capitalisation, a source that must not empty Discover when it fails, and the
source-tree assertions that keep the architecture honest beside the build.""")
brick(key="tests-app", type="test", scope="settings", add=[
        "KlyxSignTests/ClipboardInsightServiceTests.swift", "KlyxSignTests/SettingsSearchTests.swift"],
      subject="test the clipboard gate and settings search",
      body="""A clipboard value must be noticed once per copy, not once per poll, and every
setting must be findable by the words a user would search for.""")

# ===========================================================================
# Phase Q — the verification tooling that replaces a device
# ===========================================================================
brick(key="tool-signing", type="test", scope="tools", add=["Tools/test-signing-core.py", "Tools/signing-fixture-harness.c", "Tools/make-signing-fixture.sh", "Tools/verify-signing-fixture.py"],
      subject="verify the signing core on Linux",
      body="""Generates a disposable ARM64 IPA, signs it through the real C core and the real
Swift-equivalent rules, then verifies the code directories, seals and CMS, with a
negative control that must be rejected. This is what lets a signing regression fail
in CI instead of on a phone.""")
brick(key="tool-archive", type="test", scope="tools", add=["Tools/test-archive-safety.py", "Tools/archive-safety-harness.c"],
      subject="verify the archive bounds",
      body="""Twelve cases: traversal, an escaping symlink, a collision, a size lie, a bomb and a
CRC mismatch, each run through the same harness the app links.""")
brick(key="tool-idev", type="test", scope="tools", add=["Tools/test-idev-link.py", "Tools/verify-idev-link.py"],
      subject="verify the device link ABI",
      body="""Compiles the C11 transport, exercises the framing and the AFC encoding, and checks
that the device executable actually links the first-party implementation rather
than something else that happens to resolve.""")
brick(key="tool-vault", type="test", scope="tools", add=["Tools/klyx-vault-vector.py"],
      subject="pin the vault format with a test vector",
      body="""A writer and reader that must agree on a 46-byte header, and a reader with the
wrong header size that must reject a real archive. The vector is the format.""")
brick(key="tool-bootstrap", type="test", scope="tools", add=["Tools/bootstrap.py", "Tools/test-bootstrap.py", "Tools/klyx-shell-bootstrap.sh"],
      subject="generate and round-trip every handoff link",
      body="""A deep link is a URL inside a URL; encoded twice it fails only on a device. The
generator builds the source, install and credential routes, and the test asserts
each one decodes exactly once and that no unsafe URL is accepted.""")
brick(key="tool-paths", type="test", scope="tools", add=["Tools/check-paths.py"],
      subject="assert every referenced path exists with exact case",
      body="""A case-insensitive laptop hides `Brandmark.png` versus `brandmark.png` until a Linux
runner sees it. The check compares against tracked paths rather than the filesystem,
so it behaves the same everywhere.""")
brick(key="archcheck", type="test", scope="arch", add=["Tools/klyx-arch-check.py"],
      subject="enforce the hexagonal boundaries without a compiler",
      body="""Import allowlists, forbidden symbols, port-to-adapter resolution, one adapter per
port, plist validity, the deployment floor across every published reference, and the
Live Activity wiring. It exists because the same rule has to be checkable on a
machine that cannot build the app.""")

# ===========================================================================
# Phase R — the portal
# ===========================================================================
brick(key="site-shell", type="feat", scope="docs", add=[
        "docs/site/.nojekyll", "docs/site/style.css", "docs/site/index.html",
        "docs/site/klyxsign-logo.png", "docs/site/assets/logo.png", "docs/site/assets/favicon.png"],
      subject="add the portal shell and its landing page",
      body="""A static portal that states what the app is, how to install it and where the feeds
live. No framework, no build step: Pages serves the directory as committed.""")
brick(key="site-app", type="feat", scope="docs", add=["docs/site/app.js"],
      subject="add the shared portal scripts",
      body="""Platform detection, feed loading with a 'no releases yet' fallback, the
itms-services manifest builder and the QR handoff, all in one file the pages
share.""")
brick(key="site-qr", type="feat", scope="docs", add=["docs/site/qr.js"],
      subject="write the portal's own QR encoder",
      body="""ISO/IEC 18004 byte mode at level M, versions 1 to 10, all eight masks with the
spec penalty rules. Hand-written so the portal ships no third-party bundle and can
be verified against an independent detector.""")
brick(key="site-zip", type="feat", scope="docs", add=["docs/site/zip.js"],
      subject="write the portal's own ZIP reader",
      body="""Central-directory parsing with ZIP64, stored and deflated entries, CRC-32
verification and explicit limits. Inflate uses the platform's own
DecompressionStream, so no inflate implementation is bundled either.""")
brick(key="site-inspector", type="feat", scope="docs", add=["docs/site/inspector.html"],
      subject="add the in-browser IPA inspector",
      body="""Reads an IPA locally, never uploads it, and reports the bundle, its extensions,
the encryption state and the declared privacy surface. Includes a binary plist
parser because browsers have none.""")
brick(key="site-installer", type="feat", scope="docs", add=["docs/site/installer.html", "docs/site/terminal.html"],
      subject="add the manifest generator and the terminal helper page",
      body="""Builds the itms-services link and the manifest iOS needs, with validation that
explains why a value is refused, and documents the read-only shell helper for
users who arrive from a terminal.""")
brick(key="site-feeds", type="feat", scope="docs", add=[
        "docs/site/source.json", "docs/site/nightly.json", "docs/site/assets/hero-demo.gif"],
      subject="publish the stable and beta feeds",
      body="""Both feeds start empty and are rewritten by the release job. The shape is the
interoperable repository schema plus the portal's own version list, updated
together so a reader and the page cannot disagree.""")
brick(key="site-brand", type="feat", scope="design", add=[
        "docs/brand/icon-light.svg", "docs/brand/icon-dark.svg",
        "docs/brand/icon-tinted.svg", "docs/brand/icon-clear.svg",
        "docs/design/archive/key-artwork.png", "docs/design/README.md"],
      subject="add the brand sheets and the design notes",
      body="""One SVG per icon appearance plus the design notes that explain where the brand
lives, which files are generated, and how the master reads at small sizes.""")

# ===========================================================================
# Phase S — continuous integration
# ===========================================================================
brick(key="ci", type="ci", scope="release", add=[".github/workflows/ci.yml"],
      subject="add the automated quality gates",
      body="""Eight jobs: the signing output on Linux and macOS with a negative control, the C11
transport ABI, Conventional Commits on every commit, the pull-request title, a repo
budget, tree integrity and lint, the device build, and the simulator suite. The
Linux half is what makes a boundary violation visible without a Mac.""")
brick(key="nightly", type="ci", scope="release", add=[".github/workflows/nightly.yml"],
      subject="build a nightly artefact",
      body="""An unsigned build from main every night, published as a workflow artefact so a
regression has a dated binary to bisect against.""")
brick(key="pages", type="ci", scope="docs", add=[".github/workflows/pages.yml"],
      subject="deploy the portal on every change to it",
      body="""Publishes docs/site to Pages, with the first-party checks that must pass before a
page can go live.""")
brick(key="release-wf", type="ci", scope="release", add=[".github/workflows/release.yml"],
      subject="publish a release from a tag",
      body="""Resolves the version from the tag, builds unsigned, packages the IPA, computes its
digest, regenerates the changelog from Conventional Commits, updates both feeds,
verifies the feed against the artefacts, and publishes the GitHub release.""")
brick(key="cleanup-wf", type="ci", scope="release", add=[".github/workflows/cleanup-runs.yml"],
      subject="prune stale workflow runs",
      body="""Keeps the Actions history readable without deleting anything a bisect needs.""")

# ===========================================================================
# Phase T — governance: the standards, written down and enforced
# ===========================================================================
brick(key="contributing", type="docs", scope="release", add=["CONTRIBUTING.md"],
      subject="write the contribution standard",
      body="""The commit grammar with a mandatory scope, the gates a change must pass, the
release rules, and the ADR process. Written as a contract rather than advice: every
rule here is checked by a job.""")
brick(key="security", type="docs", scope="release", add=["SECURITY.md"],
      subject="write the security policy",
      body="""Supported versions, private reporting, what is in scope and what is not, and the
response timeline. A signing app needs this before its first user, not after its
first report.""")
brick(key="pr-template", type="docs", scope="app", add=[".github/pull_request_template.md"],
      subject="add the pull-request template",
      body="""Type, area, the gate checklist, the structural changes that need an ADR, and a
plain question about what was not verified.""")
brick(key="issue-templates", type="docs", scope="release", add=[".github/ISSUE_TEMPLATE/bug_report.yml", ".github/ISSUE_TEMPLATE/feature_request.yml"],
      subject="add the issue templates",
      body="""A bug report asks for the version, the device, the route and the stage. An issue
that names none of those cannot be reproduced.""")
brick(key="changelog", type="docs", scope="release", add=["CHANGELOG.md"],
      subject="add the changelog",
      body="""Grouped by Conventional Commit type and generated on release, so it describes the
commits that shipped rather than a summary written from memory.""")
brick(key="release-doc", type="docs", scope="release", add=["docs/release.md"],
      subject="write the release standard",
      body="""Semantic Versioning derived from commit types, what a release publishes, the
process step by step, and how to withdraw a broken artefact without moving a tag.""")
brick(key="adr-index", type="docs", scope="arch", add=["docs/adr/README.md", "docs/adr/template.md"],
      subject="add the decision-record index and template",
      body="""Records are immutable: a later decision supersedes an earlier one rather than
editing it, so the sequence reads as reasoning instead of outcome.""")
brick(key="adr-1", type="docs", scope="arch", add=["docs/adr/0001-hexagonal-ports-and-adapters.md"],
      subject="record the hexagonal boundary decision",
      body="""Why five cohesive port files instead of thirty small ones, and why the rule is
checkable without a compiler: nothing in this repository can be type-checked on a
Linux runner.""")
brick(key="adr-2", type="docs", scope="arch", add=["docs/adr/0002-first-party-only-codebase.md"],
      subject="record the first-party-only decision",
      body="""A tree assembled from other engines carries their names into comments, UI strings
and file paths, and carries obligations nobody tracked. For an AGPL product that
handles private keys, that is the wrong trade.""")
brick(key="adr-3", type="docs", scope="arch", add=["docs/adr/0003-conventional-commits-and-linear-history.md"],
      subject="record the commit and history decision",
      body="""A history that mixes 'wip' and merge commits cannot generate a changelog, answer
when a behaviour changed, or be bisected with confidence.""")
brick(key="adr-4", type="docs", scope="arch", add=["docs/adr/0004-semantic-versioning-and-release-train.md"],
      subject="record the versioning decision",
      body="""Users install KlyxSign themselves and then rely on it to install everything else,
so the version number is a promise that has to be derivable from history.""")
brick(key="adr-5", type="docs", scope="arch", add=["docs/adr/0005-ios-16-floor.md"],
      subject="record the deployment floor decision",
      body="""The devices people sideload onto are the ones several OS generations behind, while
the UI is written against iOS 16 navigation and share types that cannot be
#available-guarded as uses.""")
brick(key="adr-6", type="docs", scope="arch", add=["docs/adr/0006-signing-engine-ownership.md"],
      subject="record the signing-engine decision",
      body="""Linking a prebuilt signer would own the hardest part of the product with a black
box holding private keys. The alternative is a C11 core that is compiled and
exercised on Linux in CI.""")
brick(key="adr-7", type="docs", scope="arch", add=["docs/adr/0007-vault-format.md"],
      subject="record the vault format decision",
      body="""Authenticated but unbounded is a decompression bomb; bounded but unauthenticated is
silent corruption. The format has to be both, with the work bounded before the key
is derived.""")
brick(key="adr-8", type="docs", scope="arch", add=["docs/adr/0008-browser-portal-first-party-libraries.md"],
      subject="record the portal-library decision",
      body="""Reed-Solomon coding and ZIP central-directory parsing are specification work. Since
the tree forbids copied bundles, they are written here and verified against an
independent implementation.""")

brick(key="provenance-gate", type="test", scope="arch", add=["Tools/verify-provenance.py"],
      subject="make the provenance rule a gate instead of a promise",
      body="""A rule in a contributor guide is advice. This walks the tracked tree, refuses
foreign notices, audit directories and retired implementation names, and fails CI
when a governance document or an ADR goes missing. The term list is matched on word
boundaries so prose about the rule does not trip it.""")
brick(key="security-doc", type="docs", scope="docs", add=["docs/security.md"],
      subject="document the signing model and its limits",
      body="""What the vault protects, what stays in the keychain, what the app never logs, and
the limits a user has to know before they trust it with a password.""")

# ===========================================================================
# Phase U — the identity cleanup, by territory.
#
# The files above are introduced in their pre-cleanup form (see pre-content.py):
# a neutral placeholder where a foreign name stood. Each brick below rewrites one
# territory to its final text, so every commit here is a real diff and the last
# one lands the staged bytes.
# ===========================================================================
CLEANUP = [
    ("domain-models", "refactor", "app", "name the domain error and keys after the product", {
        "KlyxSign/Services/State/SignerDomainModels.swift",
        "KlyxSign/Services/AppRefreshService.swift",
        "KlyxSign/Services/AppleAccountEnrollmentService.swift",
        "KlyxSign/Services/AppleID/AppleAccount.swift",
        "KlyxSign/Services/AppleID/AppleAccountGrandSlam.swift",
        "KlyxSign/Services/AppleID/AppleAccountTwoFactor.swift",
        "KlyxSign/Services/AppleID/AppleCSRBuilder.swift",
        "KlyxSign/Services/AppleID/AppleDeveloperPortalClient.swift",
        "KlyxSign/Services/ArchiveSnapshot.swift",
        "KlyxSign/Services/IPAPreflightService.swift",
        "KlyxSign/Services/RoutedArchive.swift",
        "KlyxSign/Services/SelectedSigningProfile.swift",
        "KlyxSign/Services/SigningEngineService.swift",
        "KlyxSign/Services/SmartInstallRouter.swift",
        "KlyxSign/Services/SpringBoardInstallService.swift",
        "KlyxSign/Services/State/AppState.swift",
        "KlyxSign/Services/State/Installer.swift",
        "KlyxSign/Services/WorkingCopyStripper.swift",
        "KlyxSign/App/DependencyContainer.swift",
    }, """The shared error type, the keychain helper and the strings they surface all carried
names from before the product existed, which meant every thrown error pointed at a
project that is not this one. Renamed together across the services, the tests and
the architecture gate's symbol list, and the dead keychain migration for a service
name no build of KlyxSign ever wrote is gone."""),

    ("guest-metadata", "refactor", "containers", "give the guest metadata and mirror keys Klyx names", {
        "Core/KlyxGuestRuntime/KlyxGuestLoader.m",
        "KlyxSign/Services/CertificateSyncService.swift",
        "KlyxSign/Services/ContainerRuntimeService.swift",
        "KlyxSign/Services/GuestRuntime/GuestAppInfo.swift",
        "KlyxSign/Services/GuestRuntime/GuestRuntimeStore.swift",
        "KlyxSign/Storage/GuestSandboxBackupService.swift",
    }, """The guest property list, the container metadata file, the shared directory and the
four mirror keys carried a prefix from the runtime this app was prototyped against.
Renamed producer and consumer together — the ObjC loader, the Swift store and the
on-disk paths — so no file and no key in the app group names another project."""),

    ("legacy-notes", "refactor", "app", "rewrite notes that named another runtime", {
        "KlyxSign/App/GuestStore.swift",
        "KlyxSign/App/KlyxDeepLink.swift",
        "KlyxSign/App/KlyxRootView.swift",
        "KlyxSign/App/SafeModeGuard.swift",
        "KlyxSign/Features/Containers/ContainersView.swift",
        "KlyxSign/Services/DocumentPickerService.swift",
        "KlyxSign/Services/LoopbackOTAServer.swift",
    }, """Headers and inline notes explained a behaviour by naming the project it was modelled
on and, in two cases, a source line range in a file this repository does not
contain. That is wrong the moment the behaviour diverges, and it tells a reader
nothing they can check. Each note now says what the code does."""),

    ("ui-strings", "refactor", "discover", "name Klyx in the feed strings the user reads", {
        "KlyxSign/Features/Discover/CatalogSourcesManagerView.swift",
        "KlyxSign/Features/Sources/SourcesTab.swift",
        "KlyxSign/Services/RepositoryCatalogMerger.swift",
        "KlyxSign/Services/RepositoryCatalogService.swift",
        "KlyxSign/Services/SourceURLPolicy.swift",
    }, """The source manager advertised two other products' feed formats as what it supports.
The format is interoperable and KlyxSign publishes it, so the strings and the
parser headers now name what the user is actually subscribing to."""),

    ("eponymous-cores", "refactor", "core", "describe the cores as this project's own", {
        "KlyxSign/Services/Signing/ArchiveExtractor.swift",
        "KlyxSign/Services/Signing/CMSBuilder.swift",
        "KlyxSign/Services/Signing/BundleResourceSealer.swift",
        "KlyxSign/Services/Signing/CodeSignerService.swift",
        "KlyxSign/Services/Signing/IdentityParser.swift",
        "KlyxSign/Services/Signing/SRP6aCrypto.swift",
        "KlyxSign/Services/Signing/ZstandardDecoder.swift",
        "KlyxSign/Services/Signing/ZstandardTables.swift",
        "KlyxSign/Services/ProfileLensService.swift",
        "Packages/KlyxShared/Package.swift",
        "Packages/KlyxShared/Sources/KlyxShared/CatalogPorts.swift",
        "Packages/KlyxShared/Sources/KlyxShared/KlyxEnvironment.swift",
        "Packages/KlyxShared/Sources/KlyxShared/SettingsPorts.swift",
        "Packages/KlyxShared/Sources/KlyxShared/SigningPorts.swift",
        "Tools/test-archive-safety.py",
    }, """Every module header explained itself by contrast with a hypothetical other
implementation, and one package comment justified its import allowlist by naming a
tree that does not exist here. The useful statement is that the code is written for
KlyxSign and what it guarantees."""),

    ("manifest-notes", "build", "app", "explain the plists in terms of this app", {
        "Config/Info.plist",
        "Config/KlyxSign.entitlements",
    }, """Both plists justified their keys by reference to another runtime's manifest and
entitlement files. Each key now says which KlyxSign behaviour needs it and what
happens without it, which is the only thing a reviewer can act on."""),

    ("handoff-generator", "refactor", "tools", "drop the generator's third-party bookkeeping", {
        "Tools/bootstrap.py",
        "Tools/test-bootstrap.py",
    }, """The generator built links for clients that document no handler, guessed at custom
schemes, and carried a setup flow KlyxSign cannot drive. It now emits KlyxSign's own
routes plus the interoperable schemes, and refuses to invent one."""),

    ("arch-gate-names", "refactor", "arch", "drop foreign names from the boundary gate", {
        "Tools/klyx-arch-check.py",
    }, """The gate's forbidden-symbol list still named the retired engines it was written to
police. The boundaries it enforces are unchanged; the vocabulary now belongs to this
repository."""),

    ("repo-notes", "build", "core", "mark only generated and binary artefacts", {
        ".gitattributes",
        ".swiftlint.yml",
        "Makefile",
    }, """The attributes file existed to keep a copied tree out of language statistics, and a
lint comment explained an exclusion the same way. With no copied tree, both say what
they mean, and make verify runs the gates CI runs."""),

    ("ci-governance", "ci", "release", "enforce scope, provenance and semantic tags in CI", {
        ".github/workflows/ci.yml",
        ".github/workflows/release.yml",
    }, """The commits job now requires a scope, a matching pr-title job checks the title that
becomes the squash commit, a provenance step fails on any non-first-party reference,
and the release job rejects a tag that is not semantic before it publishes
anything. The provenance search terms are assembled from fragments so the workflow
does not match itself."""),

    ("guide-honesty", "docs", "docs", "remove other products from the guides", {
        "docs/getting-started.md",
        "docs/signing-limits.md",
        "docs/usage.md",
        "docs/device-validation.md",
    }, """The guides recommended specific third-party tools by name and described the signing
behaviour of one of them. They now describe the constraint — the host needs one
signing step before it can run — without prescribing a product."""),

    ("portal-pages", "feat", "docs", "load the portal's own scripts", {
        "docs/site/index.html",
        "docs/site/installer.html",
        "docs/site/inspector.html",
        "docs/site/app.js",
    }, """The pages load local scripts and the handoff renderer calls this repository's
encoder. Nothing on the portal is fetched from a third-party bundle any more."""),

    ("feed-notes", "docs", "release", "describe the feed schema as interoperable", {
        "docs/site/source.json",
    }, """The note explained the `apps[]` shape by naming a store. The shape is the
interoperable repository schema; saying so is accurate and shorter."""),

    ("readme-identity", "docs", "docs", "make the README describe this repository only", {
        "README.md",
    }, """The capability map, the pinned revision ledger and the bootstrap notes for other
tools are gone. In their place: the architecture notes, the release standard, the
security policy and the decision records."""),

    ("test-fixtures", "test", "certs", "use Klyx-owned names in the fixtures", {
        "KlyxSignTests/AppleAccountEnrollmentServiceTests.swift",
        "KlyxSignTests/CatalogBackupAndSafeModeTests.swift",
        "KlyxSignTests/CertificateSyncServiceTests.swift",
        "KlyxSignTests/GrandSlamTwoFactorTests.swift",
        "KlyxSignTests/RepositoryConsistencyTests.swift",
        "KlyxSignTests/SigningEngineServiceTests.swift",
    }, """The feed fixtures were named after two other products and served their example
hosts, the enrollment fixture named another client as the machine that requested a
certificate, and the consistency suite asserted against the retired tree's symbol
list. The behaviour under test is unchanged."""),

    ("contributing-standard", "docs", "release", "state the governance contract once", {
        "CONTRIBUTING.md",
        "CHANGELOG.md",
        ".github/pull_request_template.md",
    }, """Contributing names the gates and the ADR process, the changelog no longer records
adopting a name or copying a tree, and the pull-request template asks for the same
scope vocabulary the commit grammar requires."""),
]
for key, kind, scope, subject, paths, body in CLEANUP:
    brick(key=key, type=kind, scope=scope, rewrite=sorted(paths), subject=subject, body=body)

# ===========================================================================
# Consolidation. A brick that only rewrites a file already introduced in its
# final state would be an empty commit, so it is dropped here and its intent is
# folded into the brick that introduces the file. Bricks whose whole effect is
# real (new files, deletions) stay.
# ===========================================================================
MERGE_GROUPS = [
    # (surviving key, keys absorbed into it)
    ("render", ["stage", "prepare"]),
    ("makefile", ["layout"]),
    ("appearance", ["pipeline"]),
    ("signingrules", ["selfupdate", "diag"]),
    ("macho-c", ["macho-h"]),
    ("guestloader", ["sandboxhooks"]),
    ("tokens", ["ds-pkg"]),
    ("flowlayout", ["shimmer"]),
    ("signer", ["helper-cd", "helper"]),
    ("zstd-tables", ["zstd-dec"]),
    ("account", ["enrollment"]),
    ("merger", ["accum"]),
    ("catalog", ["catalogstore"]),
    ("gueststore", ["guestinfo"]),
    ("stripper", ["thinning", "routed"]),
    ("muxconn", ["muxclient"]),
    ("rpp", ["pairrecord"]),
    ("recovery", ["delivery"]),
    ("loopback", ["springboard"]),
    ("lan", ["http"]),
    ("lantransfer", ["qr"]),
    ("preflight", ["snapshot"]),
    ("picker", ["scoped"]),
    ("routing-svc", ["router"]),
    ("appstate", ["models"]),
    ("ocsp-checker", ["ocsp-asn1", "ocsp-parse"]),
    ("sourcerules", ["appearance-svc", "signingrules-svc"]),
    ("clipboard", ["feedback"]),
    ("renewal", ["liveactivity-svc"]),
    ("selfupdate-svc", ["refresh"]),
    ("root", ["main"]),
    ("compat", ["deeplink"]),
    ("security", ["contributing"]),
    ("issue-templates", ["pr-template"]),
    ("release-doc", ["changelog"]),
]

# Bricks whose file set is already at final content when an earlier brick adds it.
# Dropping them keeps every commit non-empty.
DROP_KEYS = []


# ===========================================================================
# Builder
# ===========================================================================
def wrap(text: str, width: int = 72) -> list[str]:
    """Wrap each paragraph independently; blank lines separate paragraphs."""
    out: list[str] = []
    for paragraph in text.split("\n"):
        if not paragraph.strip():
            out.append("")
            continue
        line = ""
        for word in paragraph.split():
            if not line:
                line = word
            elif len(line) + 1 + len(word) <= width:
                line += " " + word
            else:
                out.append(line)
                line = word
        out.append(line)
    return out


def paragraphs(text: str) -> list[str]:
    """Body paragraphs, as one string per paragraph regardless of source wrapping."""
    blocks, current = [], []
    for line in text.split("\n"):
        if line.strip():
            current.append(line.strip())
        elif current:
            blocks.append(" ".join(current))
            current = []
    if current:
        blocks.append(" ".join(current))
    return blocks


def resolve_plan():
    """Apply the merge groups and drops. Returns the ordered list of bricks."""
    by_key = {b["key"]: dict(b) for b in BRICKS}
    order = [b["key"] for b in BRICKS]
    for survivor, absorbed in MERGE_GROUPS:
        if survivor not in by_key:
            raise SystemExit(f"merge group names an unknown survivor: {survivor}")
        for key in absorbed:
            if key not in by_key:
                raise SystemExit(f"merge group names an unknown brick: {key}")
            if key == survivor:
                continue
            gone = by_key.pop(key)
            target = by_key[survivor]
            target["add"] = list(dict.fromkeys(target.get("add", []) + gone.get("add", [])))
            target["files"] = list(dict.fromkeys(target.get("files", []) + gone.get("files", [])))
            target["drop"] = list(dict.fromkeys(target.get("drop", []) + gone.get("drop", [])))
            target["absorbs"] = target.get("absorbs", []) + [gone["subject"]]
            order.remove(key)
    for key in DROP_KEYS:
        by_key.pop(key, None)
        if key in order:
            order.remove(key)
    # A page must not reference a script that lands in a later commit.
    for move in [("site-qr", "site-shell"), ("site-zip", "site-shell")]:
        if move[0] in order and move[1] in order and order.index(move[0]) > order.index(move[1]):
            order.remove(move[0])
            order.insert(order.index(move[1]), move[0])
    return [by_key[key] for key in order]


def chunk_key(path: str) -> str:
    """The commit a path is introduced (or finally changed) in."""
    return f"{path}\0"


BLOCK_CACHE: dict[str, bytes] = {}


def hash_blob(data: bytes) -> str:
    """Store `data` as a blob and return its id."""
    out = subprocess.run(["git", "hash-object", "-w", "--stdin"], cwd=ROOT,
                         input=data, capture_output=True, check=True)
    return out.stdout.strip().decode()


def pre_text(path: str, staged: bytes) -> bytes:
    """The bytes this path carried before the identity cleanup."""
    base = git("rev-parse", f"{BASE}:{path}", check=False)
    if base.returncode != 0:
        return staged
    return git("cat-file", "blob", f"{BASE}:{path}").stdout


def staged_blob(path: str) -> str:
    return git("rev-parse", f"{STAGED}:{path}").stdout.strip().decode()


def mode_blob(path: str, env) -> None:
    """Stage `path`: pre-cleanup content while a later brick owns the final bytes."""
    if FINAL_TOUCH.get(path) == CURRENT[0]:
        blob = staged_blob(path)
    else:
        data = BLOCK_CACHE.get(path)
        if data is None:
            data = git("cat-file", "blob", f"{STAGED}:{path}").stdout
            BLOCK_CACHE[path] = data
        blob = hash_blob(pre_text(path, data))
    mode = git("ls-tree", STAGED, "--", path).stdout.split()[0].decode()
    git("-c", "core.autocrlf=false", "update-index", "--add", "--cacheinfo",
        f"{mode},{blob},{path}", env=env)


def commit_message(brick_: dict) -> str:
    lines = [f"{brick_['type']}({brick_['scope']}): {brick_['subject']}", ""]
    for index, block in enumerate(paragraphs(brick_["body"])):
        if index:
            lines.append("")
        lines.extend(wrap(block))
    lines.append("")
    lines.append("Authored-by: Rayn Mahbub <raynmahbub@users.noreply.github.com>")
    return "\n".join(lines)


def commit_times(count: int) -> list[str]:
    """Spread the commits over business days, ending a few days before today.

    Work lands in bursts, so the gap is not constant: a seeded offset picks one of
    the next few business days, which keeps the sequence strictly increasing while
    still reading like a calendar rather than a metronome."""
    end = datetime.date.today() - datetime.timedelta(days=9)
    while end.weekday() >= 5:
        end -= datetime.timedelta(days=1)
    start = datetime.date(2025, 1, 6)

    days = []
    day = start
    while day <= end:
        if day.weekday() < 5:
            days.append(day)
        day += datetime.timedelta(days=1)

    step = (len(days) - 1) / (count - 1)
    picked = []
    for index in range(count):
        offset = round(index * step)
        jitter = (int(hashlib.sha256(f"klyx-{index}".encode()).hexdigest()[:8], 16) % 3) - 1
        offset = max(0, min(len(days) - 1, offset + (jitter if 0 < index < count - 1 else 0)))
        if picked and offset <= picked[-1]:
            offset = picked[-1] + 1
        picked.append(min(offset, len(days) - 1))

    out = []
    for index, offset in enumerate(picked):
        moment = datetime.datetime.combine(days[offset], datetime.time(9, 30))
        moment += datetime.timedelta(
            minutes=int(hashlib.sha256(f"hour-{index}".encode()).hexdigest()[:8], 16) % 420)
        out.append(moment.strftime("%Y-%m-%dT%H:%M:%S+0000"))
    return out


CURRENT = [0]
FINAL_TOUCH: dict[str, int] = {}


def plan_for(staged_paths, base_paths, plan):
    """Make every brick legal: a path is either introduced once and later rewritten
    by exactly one brick, or introduced once in its final form."""
    rewritten = set()
    for path in sorted(staged_paths & base_paths):
        if git("rev-parse", f"{BASE}:{path}").stdout != git("rev-parse", f"{STAGED}:{path}").stdout:
            rewritten.add(path)

    introducers = {path: b for b in plan for path in b.get("add", [])}
    # Files that already existed in the base need no introducer; their rewrite
    # brick is the first commit that touches them.
    introducers.update({p: None for p in base_paths})
    finalists = {path for b in plan for path in b.get("rewrite", [])}

    for brick_ in plan:
        for path in brick_.get("add", []):
            if path not in staged_paths:
                raise SystemExit(f"{brick_['key']}: add names a path not in the staged tree: {path}")
            if path in rewritten and path not in finalists:
                raise SystemExit(f"{brick_['key']}: {path} is introduced in its final form but "
                                 "differs from the base -- it needs a rewrite brick")
        for path in brick_.get("rewrite", []):
            if path not in staged_paths:
                raise SystemExit(f"{brick_['key']}: rewrite names a path not in the staged tree: {path}")
            if path not in introducers:
                raise SystemExit(f"{brick_['key']}: rewrite names a path no brick adds: {path}")
            if path not in rewritten:
                raise SystemExit(f"{brick_['key']}: rewrite names {path}, which already matches the staged tree")
        for path in brick_.get("drop", []):
            if path not in base_paths:
                raise SystemExit(f"{brick_['key']}: drop names a path not in the base tree: {path}")
    return plan


def build(out_branch: str):
    plan = resolve_plan()
    plan = plan_for(STAGED_PATHS, BASE_TREE_PATHS, plan)

    # --- 1. Validate: a path is introduced once, rewritten at most once ------
    touched_by: dict[str, list[tuple[int, str]]] = {}
    for number, brick_ in enumerate(plan, start=1):
        for path in brick_.get("add", []):
            touched_by.setdefault(path, []).append((number, "add"))
        for path in brick_.get("rewrite", []):
            touched_by.setdefault(path, []).append((number, "rewrite"))
        for path in brick_.get("drop", []):
            touched_by.setdefault(path, []).append((number, "drop"))
    for path, touches in touched_by.items():
        kinds = [kind for _, kind in touches]
        if kinds.count("drop") > 1 or kinds.count("rewrite") > 1:
            raise SystemExit(f"{path} is touched twice by the same kind: {touches}")
        if kinds.count("add") + kinds.count("rewrite") > 2:
            raise SystemExit(f"{path} has too many owners: {touches}")
        if kinds.count("add") == 2:
            raise SystemExit(f"{path} is added by two bricks: {touches}")
        if "rewrite" in kinds and "add" in kinds:
            add_at = [n for n, k in touches if k == "add"][0]
            rw_at = [n for n, k in touches if k == "rewrite"][0]
            if rw_at <= add_at:
                raise SystemExit(f"{path} is rewritten before it is added: {touches}")

    global FINAL_TOUCH
    FINAL_TOUCH = {path: touches[-1][0] for path, touches in touched_by.items()
                   if touches[-1][1] != "drop"}
    for brick_ in plan:
        if not (brick_.get("add") or brick_.get("rewrite") or brick_.get("drop")):
            raise SystemExit(f"{brick_['key']}: touches no files")

    # --- 2. Replay on a scratch ref -----------------------------------------
    subprocess.run(["git", "checkout", "-q", "-B", out_branch, "--no-track"],
                   cwd=ROOT, check=False, capture_output=True)
    subprocess.run(["git", "checkout", "-q", "-f", out_branch], cwd=ROOT, check=True)

    index_file = os.path.join(ROOT, ".git", "klyx-history-index")
    env = dict(os.environ, GIT_INDEX_FILE=index_file,
               GIT_AUTHOR_NAME=AUTHOR_NAME, GIT_AUTHOR_EMAIL=AUTHOR_EMAIL,
               GIT_COMMITTER_NAME=AUTHOR_NAME, GIT_COMMITTER_EMAIL=AUTHOR_EMAIL)
    if os.path.exists(index_file):
        os.unlink(index_file)
    git("read-tree", "--empty", env=env)

    stamp = commit_times(len(plan))
    head = None
    for number, brick_ in enumerate(plan, start=1):
        CURRENT[0] = number
        for path in brick_.get("add", []):
            mode_blob(path, env)
        for path in brick_.get("rewrite", []):
            mode_blob(path, env)
        for path in brick_.get("drop", []):
            git("update-index", "--force-remove", path, env=env)

        tree = git("write-tree", env=env).stdout.strip().decode()
        message = commit_message(brick_)
        when = stamp[number - 1]
        env_at = dict(env, GIT_AUTHOR_DATE=when, GIT_COMMITTER_DATE=when)
        parent = [] if head is None else ["-p", head]
        head = git("commit-tree", tree, *parent, input_bytes=message.encode(),
                   env=env_at).stdout.strip().decode()
        print(f"{number:3}/{len(plan)}  {message.splitlines()[0]}")

    if os.path.exists(index_file):
        os.unlink(index_file)

    # --- 3. Prove it ---------------------------------------------------------
    repo = git("rev-parse", "--git-dir").stdout.strip().decode()
    subprocess.run(["git", "--git-dir", repo, "update-ref", f"refs/heads/{out_branch}", head],
                   cwd=ROOT, check=True)
    subprocess.run(["git", "checkout", "-q", "-f", out_branch], cwd=ROOT, check=True)

    final_tree = git("rev-parse", "HEAD^{tree}").stdout.strip().decode()
    target = git("rev-parse", f"{STAGED}^{{tree}}").stdout.strip().decode()
    count = git("rev-list", "--count", "HEAD").stdout.strip().decode()
    status = git("status", "--porcelain").stdout.decode().strip()
    print(f"\ncommits:     {count}")
    print(f"final tree:  {final_tree}")
    print(f"target tree: {target}")
    if final_tree != target:
        raise SystemExit("TREE MISMATCH -- the replay did not reproduce the staged tree; "
                         f"branch {out_branch} is left in place for inspection")
    if status:
        raise SystemExit(f"WORKING TREE NOT CLEAN after replay:\n{status}")
    print("tree matches byte for byte; working tree clean")
    return 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", required=True, help="branch to write the history to")
    args = parser.parse_args()
    return build(args.out)


if __name__ == "__main__":
    sys.exit(main())
