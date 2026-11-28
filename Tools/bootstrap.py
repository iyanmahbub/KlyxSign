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
  sideinstaller://   SideInstaller installs a specific .ipa in one step. This is the
                     no-computer path: from iOS 27 the device can pair with itself,
                     so pairing, signing and installing all happen on the phone.

The first three add a *catalogue*. The fourth installs a *file*, so it points at the
release asset rather than the feed -- which is why it takes its own argument.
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

# Schemes that install one .ipa. Argument is the IPA URL, not the feed.
INSTALL_SCHEMES = {
    "sideinstaller": "SideInstaller",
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


def install_link(ipa_url, scheme="sideinstaller"):
    """`sideinstaller://install?url=<ipa>` for a one-tap, no-computer install."""
    if scheme not in INSTALL_SCHEMES:
        raise ValueError(f"{scheme!r} is not an install scheme; have "
                         f"{sorted(INSTALL_SCHEMES)}")
    if not ipa_url.startswith("https://"):
        raise ValueError("the IPA must be served over https; iOS refuses plain http "
                         "for an install and a local path means nothing to the phone")
    return f"{scheme}://install?url={encode(ipa_url)}"


def markdown(store_name, link):
    """The snippet a user pastes into a README or a chat message."""
    return f"[Add to {store_name}]({link})"


def all_links(feed=FEED, ipa_url=None):
    """Every link the project publishes, keyed by scheme."""
    out = {s: source_link(s, feed) for s in SOURCE_SCHEMES}
    if ipa_url:
        out.update({s: install_link(ipa_url, s) for s in INSTALL_SCHEMES})
    return out


def main():
    print(f"feed    {FEED}")
    print()
    for scheme, name in SOURCE_SCHEMES.items():
        print(f"{name:<14}{source_link(scheme)}")
    print()
    for scheme, name in INSTALL_SCHEMES.items():
        example = (f"https://github.com/{REPO}/releases/latest/download/KlyxSign.ipa")
        print(f"{name:<14}{install_link(example, scheme)}")
        print(f"{'':<14}(needs a release that ships that .ipa name)")


if __name__ == "__main__":
    main()
