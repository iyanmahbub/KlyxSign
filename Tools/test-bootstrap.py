#!/usr/bin/env python3
"""Round-trip and contract tests for Tools/bootstrap.py (no pytest needed)."""

import glob
import os
import subprocess
import sys
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bootstrap as B  # noqa: E402

FAILED = []
ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
SHELL_HELPER = os.path.join(ROOT, "Tools", "vex-shell-bootstrap.sh")


def check(name, condition, detail=""):
    if condition:
        print(f"  ok   {name}")
    else:
        print(f"  FAIL {name}  {detail}")
        FAILED.append(name)


def query_value(link):
    return urllib.parse.parse_qs(urllib.parse.urlsplit(link).query).get("url", [None])[0]


def test_encoding():
    print("encoding")
    original = "https://example.com/a+b?d=1&e=2"
    encoded = B.encode(original)
    check("no raw scheme separator", "://" not in encoded, encoded)
    check("literal + is encoded", "%2B" in encoded, encoded)
    check("ampersand is encoded", "&" not in encoded, encoded)
    check("round-trips", urllib.parse.unquote(encoded) == original)


def test_documented_source_handlers():
    print("documented source handlers")
    custom_feed = "https://example.com/vex+feed.json?channel=beta&mirror=2"
    for scheme in B.SOURCE_SCHEMES:
        link = B.source_link(scheme, custom_feed)
        decoded = query_value(link)
        check(f"{scheme} source shape", link.startswith(f"{scheme}://source?url=https%3A%2F%2F"), link)
        check(f"{scheme} source round-trips", decoded == custom_feed, decoded or link)
        check(f"{scheme} source encoded once", "%253A" not in link and "%3A%2F%2F" in link, link)
        check(f"{scheme} source has no raw query delimiters", "&" not in link.split("?url=", 1)[1], link)

    try:
        B.source_link("unknownclient", custom_feed)
        check("does not invent an undocumented URI scheme", False, "no handler documented")
    except ValueError:
        check("does not invent an undocumented URI scheme", True)


def test_install_links():
    print("install links")
    ipa = "https://github.com/raynmahbub/VexSign/releases/latest/download/VexSign.ipa?mirror=a+b&platform=ios"
    for scheme in B.INSTALL_SCHEMES:
        link = B.install_link(ipa, scheme)
        decoded = query_value(link)
        check(f"{scheme} install shape", link.startswith(f"{scheme}://install?url=https%3A"), link)
        check(f"{scheme} install round-trips", decoded == ipa, decoded or link)
        check(f"{scheme} install encoded once", "%253A" not in link and "%3A%2F%2F" in link, link)

    for bad in ("http://example.com/app.ipa", "VexSign.ipa",
                "https://user:pass@example.com/app.ipa", "https://example.com/app.ipa#part"):
        try:
            B.install_link(bad, "vexsign")
            check(f"reject unsafe IPA URL {bad}", False, "no exception raised")
        except ValueError:
            check(f"reject unsafe IPA URL {bad}", True)

    try:
        B.install_link("https://example.com/app.ipa", "unknownclient")
        check("unknown source clients are not install destinations", False,
              "unexpected install handler")
    except ValueError:
        check("unknown source clients are not install destinations", True)


def test_first_party_handoffs():
    print("VexSign source/install handoffs")
    feed = "https://example.com/source+feed.json?channel=beta&mirror=2"
    ipa = "https://example.com/VexSign.ipa?mirror=1&token=public"

    for kind, route, value in (("source", "source", feed), ("ipa", "install", ipa)):
        link = B.handoff(kind, value)
        parts = urllib.parse.urlsplit(link)
        check(f"VexSign public-link handoff ({kind})",
              parts.scheme == "vexsign" and parts.netloc == route and query_value(link) == value,
              link)

    check("VexSign uses one source-agnostic credential-import route",
          B.credential_import_link() == "vexsign://import-cert")


def test_badges():
    print("copyable badges")
    badges = B.all_badges(ipa_url="https://example.com/VexSign.ipa")
    labels = {label for label, _markdown, _html in badges}
    check("VexSign install URI is described as a preflight handoff",
          "VexSign preflight handoff" in labels)
    check("credential import action is labeled with VexSign's own brand",
          "VexSign credential import" in labels)
    check("VexSign's own source handoff is offered alongside interoperable clients",
          "VexSign source handoff" in labels, labels)


def test_self_consistency():
    print("self-consistency")
    ipa = "https://example.com/VexSign.ipa"
    links = B.all_links(ipa_url=ipa)
    expected = set(B.SOURCE_SCHEMES) | {
        "vexsign_source", "credential_import", "vexsign_install",
    }
    check("all documented source/install destinations present", set(links) == expected, sorted(links))

    check("every URL handoff encodes its nested URL exactly once",
          all("%253A" not in value or value == B.credential_import_link()
              for value in links.values()), sorted(links))
    check("VexSign's own source route round-trips the feed",
          query_value(links["vexsign_source"]) == B.FEED, links["vexsign_source"])
    check("plain Markdown link remains available",
          B.markdown("VexSign", "x") == "[Add to VexSign](x)")
    check("source badges cover every documented custom URI handler",
          len(B.all_badges()) == len(B.SOURCE_SCHEMES) + 2)
    check("IPA badges add only VexSign's own preflight handler",
          len(B.all_badges(ipa_url=ipa)) == len(B.SOURCE_SCHEMES) + 2 + 1)


def test_first_party_handoff_validation():
    print("VexSign handoff validation")
    for bad in ("file:///private", "https://user:pass@example.com", "http://example.com",
                "https://example.com/#", "not a URL"):
        try:
            B.handoff("ipa", bad)
            check("reject unsafe handoff", False, bad)
        except ValueError:
            check("reject unsafe handoff", True)


def run_shell_helper(*args, env=None):
    return subprocess.run(["sh", SHELL_HELPER, *args], text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          env=env, check=False)


def test_shell_bootstrap():
    print("VexSign terminal helper")
    syntax = subprocess.run(["sh", "-n", SHELL_HELPER], text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    check("shell helper passes POSIX sh syntax check", syntax.returncode == 0,
          syntax.stderr.strip())
    check("shell helper is executable in the repository", os.access(SHELL_HELPER, os.X_OK))

    helper = open(SHELL_HELPER, encoding="utf-8").read()
    check("shell helper defaults to LocalDevVPN endpoint 10.7.0.1:49152",
          "VEX_DEFAULT_TUNNEL_HOST=10.7.0.1" in helper and
          "VEX_DEFAULT_TUNNEL_PORT=49152" in helper)
    check("tunnel doctor makes an actual TCP probe", "nc -z -w 3" in helper and
          "telnet://$VEX_TUNNEL_HOST:$VEX_TUNNEL_PORT" in helper)
    check("shell helper never evals downloaded or supplied code", "eval " not in helper and
          "curl | sh" not in helper and "sudo " not in helper)

    help_result = run_shell_helper("--help")
    check("shell helper exposes read-only help", help_result.returncode == 0 and
          "does not download or execute code" in help_result.stdout,
          help_result.stderr.strip())

    ipa = "https://example.com/releases/VexSign.ipa?channel=stable&v=1"
    source = "https://example.com/source.json?branch=main&v=2"
    for mode, route, original in (("--ipa", "install", ipa),
                                 ("--source", "source", source)):
        result = run_shell_helper(mode, original)
        links = [line for line in result.stdout.splitlines() if line.startswith("vexsign://")]
        link = links[0] if links else ""
        parsed = urllib.parse.urlsplit(link)
        check(f"{mode} prints a VexSign URI", result.returncode == 0 and
              parsed.scheme == "vexsign" and parsed.netloc == route, result.stderr.strip())
        check(f"{mode} URL is encoded and decoded exactly once",
              query_value(link) == original and "%253A" not in link,
              link)

    for bad in ("http://example.com/app.ipa", "file:///private/app.ipa",
                "https://user:pass@example.com/app.ipa", "https://example.com/app.ipa#fragment",
                "https://example.com/path with spaces.ipa"):
        result = run_shell_helper("--ipa", bad)
        check("shell helper rejects unsafe URL", result.returncode != 0, bad)

    invalid_host = run_shell_helper(
        "--doctor", env=dict(os.environ, VEX_TUNNEL_HOST="not-an-ip")
    )
    check("tunnel doctor rejects malformed endpoint before connecting",
          invalid_host.returncode != 0 and "must be an IPv4 address" in invalid_host.stderr)

    page = open(os.path.join(ROOT, "docs/site/terminal.html"), encoding="utf-8").read()
    workflow = open(os.path.join(ROOT, ".github/workflows/pages.yml"), encoding="utf-8").read()
    check("VexSign terminal endpoint links to the published helper",
          "href=\"vex-shell-bootstrap.sh\"" in page and "--doctor" in page and
          "10.7.0.1:49152" in page)
    check("Pages deploy republishes the single Tools helper and tracks it",
          "Tools/vex-shell-bootstrap.sh" in workflow and
          "cp Tools/vex-shell-bootstrap.sh docs/site/vex-shell-bootstrap.sh" in workflow)


def test_native_workflow_test_coverage():
    print("native workflow test coverage")
    pairing = open(os.path.join(ROOT, "VexSignTests/DevicePairingServiceTests.swift"),
                   encoding="utf-8").read()
    two_factor = open(os.path.join(ROOT, "VexSignTests/AppleIDTwoFactorDiagnosticsTests.swift"),
                      encoding="utf-8").read()
    fallback_test_files = sorted(glob.glob(os.path.join(
        ROOT, "VexSignTests", "GrandSlamTwoFactorFallbackTests.swift"
    )))
    fallback_tests = "\n".join(
        open(path, encoding="utf-8").read() for path in fallback_test_files
    )
    auth_view = open(os.path.join(ROOT, "VexSign/Features/Certificates/AppleIDAuthView.swift"),
                     encoding="utf-8").read()
    account_service_files = sorted(glob.glob(os.path.join(
        ROOT, "VexSign", "Services", "AppleID", "AppleAccount*.swift"
    )))
    two_factor_impl = "\n".join(
        open(path, encoding="utf-8").read() for path in account_service_files
    )
    two_factor_routes = open(os.path.join(ROOT, "VexSign/Services/GrandSlamTwoFactorService.swift"),
                              encoding="utf-8").read()
    two_factor_diag = open(os.path.join(ROOT, "VexSign/Services/AppleID/TwoFactorDiagnostics.swift"),
                           encoding="utf-8").read()
    check("pairing tests cover PIN, tunnel probe and protected storage",
          all(token in pairing for token in ("PairingCode", "probeTunnel", "ProtectedAfterCreation")))
    check("2FA tests cover diagnostics and channel recovery",
          all(token in two_factor for token in ("RateLimit", "DifferentRecoveryPaths", "NetworkTimeout")))
    check("legacy plist diagnostics cover nonzero and unknown error dictionaries",
          "legacyStringError" in two_factor and "unknownDictionary" in two_factor)
    check("trusted-device legacy fallback routes are tested offline",
          all(token in fallback_tests for token in (
              "URLProtocol", "testTrustedDeviceRequestFallsBackWhenJSONRouteIsUnavailable",
              "testTrustedDeviceUsesLegacyFlowWhenSessionHeadersAreMissing",
              "testTrustedDeviceSubmitFallsBackWhenJSONValidationRouteIsUnavailable")))
    check("first-party 2FA implementation includes SMS autofill and both verification channels",
          ".textContentType(.oneTimeCode)" in auth_view and
          ".trustedDeviceCode" in two_factor_impl and
          ".smsCode" in two_factor_impl and
          "shouldUseLegacyTrustedDeviceFallback" in two_factor_impl and
          "legacyValidateCodeBagKey" in two_factor_routes and
          "responseFailure(" in two_factor_diag)


def test_vexstore_identity():
    print("VexStore portal identity")
    app_js = open(os.path.join(ROOT, "docs/site/app.js"), encoding="utf-8").read()
    index_html = open(os.path.join(ROOT, "docs/site/index.html"), encoding="utf-8").read()
    check("VexStore owns a stable, lowercase store identifier",
          "storeID: 'vexstore'" in app_js and "storeName: 'VexStore'" in app_js)
    check("portal exports the VexStore namespace consumed by its pages",
          "window.VexStore = {" in app_js and "window.VexStore;" in index_html)
    check("portal metadata presents VexStore and retains VexSign app identity",
          "<title>VexStore — VexSign app portal</title>" in index_html and
          "com.vexsign.app" in app_js and "vexsign://" in app_js)


def main():
    test_encoding()
    test_documented_source_handlers()
    test_install_links()
    test_first_party_handoffs()
    test_badges()
    test_self_consistency()
    test_first_party_handoff_validation()
    test_shell_bootstrap()
    test_native_workflow_test_coverage()
    test_vexstore_identity()
    print()
    if FAILED:
        print(f"{len(FAILED)} check(s) failed")
        return 1
    print("bootstrap: all checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
