#!/usr/bin/env python3
"""
test-bootstrap.py -- tests for Tools/bootstrap.py.

Run bare (no pytest needed): the repository's other gates are plain scripts, and a
test that needs an unlisted dependency is a test nobody runs.

The cases that matter are the encoding ones. A deep link is a URL inside a URL, so
every one of these can be "almost right" in a way that fails only on a device.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bootstrap as B  # noqa: E402

FAILED = []


def check(name, condition, detail=""):
    if condition:
        print(f"  ok   {name}")
    else:
        print(f"  FAIL {name}  {detail}")
        FAILED.append(name)


# --------------------------------------------------------------- encoding

def test_encoding():
    print("encoding")
    encoded = B.encode("https://example.com/a b+c?d=1&e=2")
    check("no raw scheme separator", "://" not in encoded, encoded)
    check("space becomes %20, not +", " " not in encoded and "+" not in encoded, encoded)
    check("literal + is encoded", "%2B" in encoded, encoded)
    check("ampersand is encoded", "&" not in encoded, encoded)
    # Decoding must return exactly the input: a lossy encoding breaks the handoff.
    check("round-trips", B.encode.__module__ and
          __import__("urllib.parse").parse.unquote(encoded)
          == "https://example.com/a b+c?d=1&e=2")


def test_source_links():
    print("source links")
    link = B.source_link("altstore")
    check("scheme shape", link.startswith("altstore://source?url=https%3A%2F%2F"), link)
    check("feed encoded once", link.count("%3A%2F%2F") == 1, link)
    check("no double encoding", "%253A" not in link, link)
    # The regression this file exists for: encodeURIComponent over an already
    # encoded string, which yields https%253A%252F%252F and a dead link.
    check("decodes back to the feed",
          __import__("urllib.parse").parse.unquote(link.split("url=", 1)[1]) == B.FEED)
    for scheme in B.SOURCE_SCHEMES:
        check(f"{scheme} builds", B.source_link(scheme).startswith(f"{scheme}://source?url="))

    print("install link")
    ipa = "https://github.com/raynmahbub/KlyxSign/releases/download/v1.0.0/KlyxSign.ipa"
    link = B.install_link(ipa)
    check("scheme shape", link.startswith("klyxsign://install?url=https%3A"), link)
    check("no double encoding", "%253A" not in link, link)
    check("decodes back to the ipa",
          __import__("urllib.parse").parse.unquote(link.split("url=", 1)[1]) == ipa)

    print("rejected input")
    for bad, why in ((("altstore"), "unknown scheme"),
                     (("http://example.com/x.ipa"), "plain http"),
                     (("KlyxSign.ipa"), "local path")):
        try:
            if bad == "altstore":
                B.source_link("bogus")
            else:
                B.install_link(bad)
            check(f"rejects {why}", False, "no exception raised")
        except ValueError:
            check(f"rejects {why}", True)


def test_self_consistency():
    print("self-consistency")
    links = B.all_links(ipa_url="https://example.com/KlyxSign.ipa")
    check("all schemes present",
          set(links) == set(B.SOURCE_SCHEMES) | set(B.INSTALL_SCHEMES)
          | {B.FEATHER_SCHEME, "altdirect"},
          sorted(links))
    # Feather is the exception: it takes the feed in the path, so the URL inside it is
    # deliberately not percent-encoded. Encoding it produces `feather://source/https%3A
    # %2F%2F...`, which Feather does not parse as a URL at all.
    path_form = {B.FEATHER_SCHEME, "altdirect"}
    encoded = {k: v for k, v in links.items() if k not in path_form}
    check("every ?url= link encodes its argument once",
          all("%3A%2F%2F" in v for v in encoded.values()), sorted(encoded))
    check("feather keeps the feed as a path",
          links[B.FEATHER_SCHEME] == f"feather://source/{B.FEED}", links[B.FEATHER_SCHEME])
    check("feather is not query-encoded",
          "%3A%2F%2F" not in links[B.FEATHER_SCHEME], links[B.FEATHER_SCHEME])
    check("altdirect takes a plain query parameter",
          links["altdirect"] == f"{B.ALTDIRECT}?url={B.FEED}", links["altdirect"])
    check("markdown wraps the link", B.markdown("AltStore", "x") == "[Add to AltStore](x)")


def main():
    test_encoding()
    test_source_links()
    for kind, route in [('source', 'source'), ('ipa', 'install')]:
        url = 'https://example.com/public?a=b&x=y'
        parts = __import__('urllib.parse').parse.urlsplit(B.handoff(kind, url))
        check('handoff ' + kind, parts.scheme == 'klyxsign' and parts.netloc == route
              and __import__('urllib.parse').parse.parse_qs(parts.query) == {'url': [url]})
    for bad in ['file:///private', 'https://user:pass@example.com', 'http://example.com']:
        try:
            B.handoff('ipa', bad)
        except ValueError:
            check('reject unsafe handoff', True)
        else:
            check('reject unsafe handoff', False)
    test_self_consistency()
    print()
    if FAILED:
        print(f"{len(FAILED)} check(s) failed")
        return 1
    print("bootstrap: all checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
