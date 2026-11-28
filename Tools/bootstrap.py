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
  klyxsign://        Our own. Installs a specific .ipa through KlyxSign's own
                     pairing tunnel (DeviceLink -> sayo_idev_install), which is the
                     no-computer path from iOS 27: the device pairs with itself.

The first three add a *catalogue*. `klyxsign://install` acts on a *file*, so it
points at the release asset rather than the feed -- which is why it takes its own
argument, and why it is the only scheme here that is first-party.

The three catalogue schemes belong to other apps and cannot be reimplemented: only
AltStore can add an AltStore source. `klyxsign://` is the opposite case -- the
receiver, the pairing tunnel and the installer all already live in this repository,
so this is not a dependency on anyone.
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
    """`klyxsign://install?url=<ipa>` -- our own one-tap, no-computer install."""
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
    main()
