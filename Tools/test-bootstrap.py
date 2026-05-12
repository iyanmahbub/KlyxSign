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
SHELL_HELPER = os.path.join(ROOT, "Tools", "klyx-shell-bootstrap.sh")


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
    custom_feed = "https://example.com/klyx+feed.json?channel=beta&mirror=2"
    for scheme in B.SOURCE_SCHEMES:
        link = B.source_link(scheme, custom_feed)
        decoded = query_value(link)
        check(f"{scheme} source shape", link.startswith(f"{scheme}://source?url=https%3A%2F%2F"), link)
        check(f"{scheme} source round-trips", decoded == custom_feed, decoded or link)
        check(f"{scheme} source encoded once", "%253A" not in link and "%3A%2F%2F" in link, link)
        check(f"{scheme} source has no raw query delimiters", "&" not in link.split("?url=", 1)[1], link)

    try:
        B.source_link("baristore", custom_feed)
        check("does not invent a BariStore URI scheme", False, "baristore:// is not documented")
    except ValueError:
        check("does not invent a BariStore URI scheme", True)


def test_install_links():
    print("install links")
    ipa = "https://github.com/raynmahbub/KlyxSign/releases/latest/download/KlyxSign.ipa?mirror=a+b&platform=ios"
    for scheme in B.INSTALL_SCHEMES:
        link = B.install_link(ipa, scheme)
        decoded = query_value(link)
        check(f"{scheme} install shape", link.startswith(f"{scheme}://install?url=https%3A"), link)
        check(f"{scheme} install round-trips", decoded == ipa, decoded or link)
        check(f"{scheme} install encoded once", "%253A" not in link and "%3A%2F%2F" in link, link)

    for bad in ("http://example.com/app.ipa", "KlyxSign.ipa",
                "https://user:pass@example.com/app.ipa", "https://example.com/app.ipa#part"):
        try:
            B.install_link(bad, "klyxsign")
            check(f"reject unsafe IPA URL {bad}", False, "no exception raised")
        except ValueError:
            check(f"reject unsafe IPA URL {bad}", True)

    for external_scheme in ("sideinstaller", "baristore"):
        try:
            B.install_link("https://example.com/app.ipa", external_scheme)
            check(f"external source client is not an install destination ({external_scheme})", False,
                  "unexpected install handler")
        except ValueError:
            check(f"external source client is not an install destination ({external_scheme})", True)


def test_baristore_manual_and_klyx_handoffs():
    print("BariStore manual source and KlyxSign handoffs")
    feed = "https://example.com/source+feed.json?channel=beta&mirror=2"
    ipa = "https://example.com/KlyxSign.ipa?mirror=1&token=public"

    check("BariStore source is a pasteable HTTPS URL", B.baristore_source_url(feed) == feed)
    check("BariStore setup targets its official page", B.baristore_setup_url() == B.BARI_STORE_SITE)
    check("BariStore setup is HTTPS", B.baristore_setup_url().startswith("https://"))

    encoded_feed = B.encode(B.baristore_source_url(feed))
    encoded_ipa = B.encode(ipa)
    check("BariStore feed can be encoded into a handoff and decoded once",
          urllib.parse.unquote(encoded_feed) == feed)
    check("BariStore IPA can be encoded into a handoff and decoded once",
          urllib.parse.unquote(encoded_ipa) == ipa)

    for kind, route, value in (("source", "source", feed), ("ipa", "install", ipa)):
        link = B.handoff(kind, value)
        parts = urllib.parse.urlsplit(link)
        check(f"rootshell public-link handoff to KlyxSign ({kind})",
              parts.scheme == "klyxsign" and parts.netloc == route and query_value(link) == value,
              link)

    check("KlyxSign uses one source-agnostic credential-import route",
          B.credential_import_link() == "klyxsign://import-cert")


def test_badges():
    print("copyable badges")
    side_source = B.source_link("sideinstaller")
    markdown = B.markdown_badge("SideInstaller", side_source)
    html = B.html_badge("SideInstaller", side_source)
    check("SideInstaller Markdown badge links to its source handler",
          markdown.startswith("[![") and side_source in markdown, markdown)
    check("SideInstaller HTML badge links to its source handler",
          f'href="{side_source}"' in html and "<img" in html, html)

    badges = B.all_badges(ipa_url="https://example.com/KlyxSign.ipa")
    labels = {label for label, _markdown, _html in badges}
    check("KlyxSign install URI is described as a preflight handoff",
          "KlyxSign preflight handoff" in labels)
    check("credential import action is labeled with KlyxSign's own brand",
          "KlyxSign credential import" in labels)
    check("SideInstaller appears only as a source badge",
          "SideInstaller source" in labels and "SideInstaller install request" not in labels, labels)

    setup = B.baristore_setup_url()
    feed = B.baristore_source_url()
    check("BariStore setup badge links to official setup", setup in B.markdown_badge("BariStore", setup, "rootshell setup"))
    check("BariStore source badge is labelled as a feed", feed in B.html_badge("BariStore", feed, "view source feed"))


def test_self_consistency():
    print("self-consistency")
    ipa = "https://example.com/KlyxSign.ipa"
    links = B.all_links(ipa_url=ipa)
    expected = set(B.SOURCE_SCHEMES) | {
        B.FEATHER_SCHEME, "altdirect", "baristore_source_manual", "baristore_setup",
        "credential_import", "klyxsign_install",
    }
    check("all documented source/install/manual destinations present", set(links) == expected, sorted(links))

    path_form = {B.FEATHER_SCHEME, "altdirect", "baristore_source_manual", "baristore_setup"}
    encoded = {key: value for key, value in links.items() if key not in path_form}
    check("every query-form URL handoff encodes its nested URL once",
          all("%253A" not in value for value in encoded.values()), sorted(encoded))
    check("Feather keeps the feed as a path",
          links[B.FEATHER_SCHEME] == f"feather://source/{B.FEED}", links[B.FEATHER_SCHEME])
    check("Feather is not query-encoded", "%3A%2F%2F" not in links[B.FEATHER_SCHEME], links[B.FEATHER_SCHEME])
    check("AltDirect takes a plain query parameter",
          links["altdirect"] == f"{B.ALTDIRECT}?url={B.FEED}", links["altdirect"])
    check("plain Markdown link remains available",
          B.markdown("AltStore", "x") == "[Add to AltStore](x)")
    check("source badges cover all documented custom URI handlers",
          len(B.all_badges()) == len(B.SOURCE_SCHEMES) + 3)
    check("IPA badges include only KlyxSign's own preflight handler",
          len(B.all_badges(ipa_url=ipa)) == len(B.SOURCE_SCHEMES) + 3 + 1)
    check("generated links never claim a baristore:// handler",
          all("baristore://" not in value for value in links.values()))


def test_first_party_handoff_validation():
    print("KlyxSign handoff validation")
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
    print("KlyxSign terminal helper")
    syntax = subprocess.run(["sh", "-n", SHELL_HELPER], text=True,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    check("shell helper passes POSIX sh syntax check", syntax.returncode == 0,
          syntax.stderr.strip())
    check("shell helper is executable in the repository", os.access(SHELL_HELPER, os.X_OK))

    helper = open(SHELL_HELPER, encoding="utf-8").read()
    check("shell helper defaults to LocalDevVPN endpoint 10.7.0.1:49152",
          "KLYX_DEFAULT_TUNNEL_HOST=10.7.0.1" in helper and
          "KLYX_DEFAULT_TUNNEL_PORT=49152" in helper)
    check("tunnel doctor makes an actual TCP probe", "nc -z -w 3" in helper and
          "telnet://$KLYX_TUNNEL_HOST:$KLYX_TUNNEL_PORT" in helper)
    check("shell helper never evals downloaded or supplied code", "eval " not in helper and
          "curl | sh" not in helper and "sudo " not in helper)

    help_result = run_shell_helper("--help")
    check("shell helper exposes read-only help", help_result.returncode == 0 and
          "does not download or execute code" in help_result.stdout,
          help_result.stderr.strip())

    ipa = "https://example.com/releases/KlyxSign.ipa?channel=stable&v=1"
    source = "https://example.com/source.json?branch=main&v=2"
    for mode, route, original in (("--ipa", "install", ipa),
                                 ("--source", "source", source)):
        result = run_shell_helper(mode, original)
        links = [line for line in result.stdout.splitlines() if line.startswith("klyxsign://")]
        link = links[0] if links else ""
        parsed = urllib.parse.urlsplit(link)
        check(f"{mode} prints a KlyxSign URI", result.returncode == 0 and
              parsed.scheme == "klyxsign" and parsed.netloc == route, result.stderr.strip())
        check(f"{mode} URL is encoded and decoded exactly once",
              query_value(link) == original and "%253A" not in link,
              link)

    for bad in ("http://example.com/app.ipa", "file:///private/app.ipa",
                "https://user:pass@example.com/app.ipa", "https://example.com/app.ipa#fragment",
                "https://example.com/path with spaces.ipa"):
        result = run_shell_helper("--ipa", bad)
        check("shell helper rejects unsafe URL", result.returncode != 0, bad)

    invalid_host = run_shell_helper(
        "--doctor", env=dict(os.environ, KLYX_TUNNEL_HOST="not-an-ip")
    )
    check("tunnel doctor rejects malformed endpoint before connecting",
          invalid_host.returncode != 0 and "must be an IPv4 address" in invalid_host.stderr)

    page = open(os.path.join(ROOT, "docs/site/terminal.html"), encoding="utf-8").read()
    workflow = open(os.path.join(ROOT, ".github/workflows/pages.yml"), encoding="utf-8").read()
    check("KlyxSign terminal endpoint links to the published helper",
          "href=\"klyx-shell-bootstrap.sh\"" in page and "--doctor" in page and
          "10.7.0.1:49152" in page)
    check("Pages deploy republishes the single Tools helper and tracks it",
          "Tools/klyx-shell-bootstrap.sh" in workflow and
          "cp Tools/klyx-shell-bootstrap.sh docs/site/klyx-shell-bootstrap.sh" in workflow)


def test_native_workflow_test_coverage():
    print("native workflow test coverage")
    pairing = open(os.path.join(ROOT, "KlyxSignTests/DevicePairingServiceTests.swift"),
                   encoding="utf-8").read()
    two_factor = open(os.path.join(ROOT, "KlyxSignTests/AppleIDTwoFactorDiagnosticsTests.swift"),
                      encoding="utf-8").read()
    fallback_test_files = sorted(glob.glob(os.path.join(
        ROOT, "KlyxSignTests", "GrandSlamTwoFactorFallbackTests.swift"
    )))
    fallback_tests = "\n".join(
        open(path, encoding="utf-8").read() for path in fallback_test_files
    )
    auth_view = open(os.path.join(ROOT, "KlyxSign/Features/Certificates/AppleIDAuthView.swift"),
                     encoding="utf-8").read()
    account_service_files = sorted(glob.glob(os.path.join(
        ROOT, "KlyxSign", "Services", "AppleID", "AppleAccount*.swift"
    )))
    two_factor_impl = "\n".join(
        open(path, encoding="utf-8").read() for path in account_service_files
    )
    two_factor_routes = open(os.path.join(ROOT, "KlyxSign/Services/GrandSlamTwoFactorService.swift"),
                              encoding="utf-8").read()
    two_factor_diag = open(os.path.join(ROOT, "KlyxSign/Services/AppleID/TwoFactorDiagnostics.swift"),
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


def main():
    test_encoding()
    test_documented_source_handlers()
    test_install_links()
    test_baristore_manual_and_klyx_handoffs()
    test_badges()
    test_self_consistency()
    test_first_party_handoff_validation()
    test_shell_bootstrap()
    test_native_workflow_test_coverage()
    print()
    if FAILED:
        print(f"{len(FAILED)} check(s) failed")
        return 1
    print("bootstrap: all checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
