#!/usr/bin/env python3
"""
bootstrap.py -- the one-tap install links, in one place.

Why this file exists
--------------------
The project publishes install links for four schemes across three surfaces (README,
the web portal, source.json). Written out by hand, each surface drifted: a link that
worked in the README was percent-encoded differently in app.js, and a scheme added to
one was missing from the others. Encoding is the specific hazard -- the feed URL is
itself a query parameter value, so `https://` inside it truncates the argument unless
it is encoded exactly once.

Here the rules are stated once and tested. `Tools/test-bootstrap.py` covers them,
including the double-encoding bug that a naive `encodeURIComponent` over an already
encoded string produces.

What each scheme is for
-----------------------
  altstore://        AltStore adds this repo as a source, then installs from it.
  sidestore://       Same, for SideStore.
  livecontainer://   LiveContainer reuses the shape for its repository list.
  klyxsign://        Our foreground receiver: request a source subscription or
                     download an IPA for inspection and user confirmation. URL
                     dispatch by another app is not a signing/install receipt.
"""

import urllib.parse

REPO = "raynmahbub/KlyxSign"
PAGES = "https://raynmahbub.github.io/KlyxSign/"
FEED = PAGES + "source.json"

# Schemes that add a source catalogue.
SOURCE_SCHEMES = {
    "altstore": "AltStore",
    "sidestore": "SideStore",
    "livecontainer": "LiveContainer",
}

# Feather takes the feed in the *path*, not a `?url=` parameter:
#   feather://source/<url>
# Treating it like the others produces a link that silently does nothing, so it is a
# separate shape rather than another entry in the dict above.
FEATHER_SCHEME = "feather"

# AltDirect is not a store; it is a redirector page that offers every store at once.
# It is the honest answer to "I do not know which sideloader you use", and it takes the
# feed as a query parameter, unencoded by us because it parses the whole query string.
ALTDIRECT = "https://altdirect.app/"

# Schemes that install one .ipa. Argument is the IPA URL, not the feed.
# `klyxsign` is first-party: KlyxDeepLink routes it, DeviceLink performs the install.
INSTALL_SCHEMES = {
    "klyxsign": "KlyxSign",
}


def encode(url):
    """Percent-encode a URL for use as a query parameter.

    `quote` with an empty safe set, not `quote_plus`: `+` is legal and unambiguous in
    a path but means space in a query, so encoding it loses information. `urllib`
    would leave `+` alone and the receiving app would decode it as a space.
    """
    return urllib.parse.quote(url, safe="")


def source_link(scheme, feed=FEED):
    """`altstore://source?url=<feed>` with the feed encoded exactly once."""
    if scheme not in SOURCE_SCHEMES:
        raise ValueError(f"{scheme!r} is not a source scheme; have "
                         f"{sorted(SOURCE_SCHEMES)}")
    return f"{scheme}://source?url={encode(feed)}"


def feather_link(feed=FEED):
    """`feather://source/<feed>` -- note the path form, not `?url=`."""
    return f"{FEATHER_SCHEME}://source/{feed}"


def altdirect_link(feed=FEED):
    """AltDirect's redirector, which then offers AltStore, Feather, SideStore, ..."""
    return f"{ALTDIRECT}?url={feed}"


def install_link(ipa_url, scheme="klyxsign"):
    """Request inspection of an IPA already available at an HTTPS URL."""
    if scheme not in INSTALL_SCHEMES:
        raise ValueError(f"{scheme!r} is not an install scheme; have "
                         f"{sorted(INSTALL_SCHEMES)}")
    if not ipa_url.startswith("https://"):
        raise ValueError("the IPA must be served over https; iOS refuses plain http "
                         "for an install and a local path means nothing to the phone")
    return f"{scheme}://install?url={encode(ipa_url)}"


def handoff(kind, url):
    """Public-data-only link for an external host. Never runs a shell command."""
    parsed = urllib.parse.urlsplit(url)
    if (parsed.scheme != "https" or not parsed.hostname or parsed.username is not None
            or parsed.password is not None or parsed.fragment):
        raise ValueError("Use a public HTTPS URL without credentials or fragments")
    if kind not in ("source", "ipa"):
        raise ValueError("Choose source or ipa")
    return f"klyxsign://{'source' if kind == 'source' else 'install'}?url={encode(url)}"


def markdown(store_name, link):
    """The snippet a user pastes into a README or a chat message."""
    return f"[Add to {store_name}]({link})"


def all_links(feed=FEED, ipa_url=None):
    """Every link the project publishes, keyed by scheme."""
    out = {s: source_link(s, feed) for s in SOURCE_SCHEMES}
    out[FEATHER_SCHEME] = feather_link(feed)
    out["altdirect"] = altdirect_link(feed)
    if ipa_url:
        out.update({s: install_link(ipa_url, s) for s in INSTALL_SCHEMES})
    return out


def main():
    print(f"feed    {FEED}")
    print()
    for scheme, name in SOURCE_SCHEMES.items():
        print(f"{name:<14}{source_link(scheme)}")
    print(f"{'Feather':<14}{feather_link()}")
    print(f"{'AltDirect':<14}{altdirect_link()}")
    print()
    for scheme, name in INSTALL_SCHEMES.items():
        example = (f"https://github.com/{REPO}/releases/latest/download/KlyxSign.ipa")
        print(f"{name:<14}{install_link(example, scheme)}")
        print(f"{'':<14}(first-party; needs a release that ships that .ipa name)")


if __name__ == "__main__":
    import sys
    if len(sys.argv) == 1:
        main()
    elif len(sys.argv) == 4 and sys.argv[1] == "handoff":
        try:
            print(handoff(sys.argv[2], sys.argv[3]))
        except ValueError as exc:
            sys.exit(str(exc))
    else:
        sys.exit("usage: bootstrap.py [handoff source|ipa PUBLIC_HTTPS_URL]")
