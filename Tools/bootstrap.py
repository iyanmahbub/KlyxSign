#!/usr/bin/env python3
"""
bootstrap.py -- verified one-tap links and copyable badges for KlyxSign.

Query-form values that contain a nested URL are percent-encoded exactly once. SideInstaller
has a documented `sideinstaller://source` handler and appears here only as an optional source
client. BariStore's current rootshell build has no documented `baristore://` handler, so the
generator provides its official setup page and plain HTTPS feed URL for manual entry instead
of inventing a custom URL scheme.
"""

import html
import urllib.parse

REPO = "raynmahbub/KlyxSign"
PAGES = "https://raynmahbub.github.io/KlyxSign/"
FEED = PAGES + "source.json"
BARI_STORE_SITE = "https://barismd.github.io/BariStore/"
ROOTSHELL_APP_STORE = "https://apps.apple.com/app/id6755794662"
LOCALDEVVPN_APP_STORE = "https://apps.apple.com/app/id6755608044"

# These apps document the `<scheme>://source?url=<feed>` route.
SOURCE_SCHEMES = {
    "altstore": "AltStore",
    "sidestore": "SideStore",
    "livecontainer": "LiveContainer",
    "sideinstaller": "SideInstaller",
}

# KlyxSign's own URI can request a foreground preflight. External source clients
# are intentionally not exposed as install-flow destinations here.
INSTALL_SCHEMES = {
    "klyxsign": "KlyxSign",
}

FEATHER_SCHEME = "feather"
ALTDIRECT = "https://altdirect.app/"


def encode(url):
    """Percent-encode a URL as one query parameter value, preserving no delimiters."""
    return urllib.parse.quote(url, safe="")


def _public_https_url(url):
    try:
        parsed = urllib.parse.urlsplit(url)
        return (
            parsed.scheme.lower() == "https"
            and bool(parsed.hostname)
            and parsed.username is None
            and parsed.password is None
            and not parsed.fragment
            and "#" not in url
            and not any(character.isspace() for character in url)
        )
    except (TypeError, ValueError):
        return False


def source_link(scheme, feed=FEED):
    """Return `<scheme>://source?url=<encoded feed>` for documented handlers."""
    if scheme not in SOURCE_SCHEMES:
        raise ValueError(f"{scheme!r} is not a documented source scheme; have "
                         f"{sorted(SOURCE_SCHEMES)}")
    if not _public_https_url(feed):
        raise ValueError("the source feed must be a public HTTPS URL")
    return f"{scheme}://source?url={encode(feed)}"


def feather_link(feed=FEED):
    """`feather://source/<feed>` -- Feather intentionally takes the feed in the path."""
    if not _public_https_url(feed):
        raise ValueError("the source feed must be a public HTTPS URL")
    return f"{FEATHER_SCHEME}://source/{feed}"


def altdirect_link(feed=FEED):
    """AltDirect's public redirect page accepts the feed as a plain query parameter."""
    if not _public_https_url(feed):
        raise ValueError("the source feed must be a public HTTPS URL")
    return f"{ALTDIRECT}?url={feed}"


def install_link(ipa_url, scheme="klyxsign"):
    """Request installation/inspection of an IPA hosted at a public HTTPS URL."""
    if scheme not in INSTALL_SCHEMES:
        raise ValueError(f"{scheme!r} is not a documented install scheme; have "
                         f"{sorted(INSTALL_SCHEMES)}")
    if not _public_https_url(ipa_url):
        raise ValueError("the IPA must use a public HTTPS URL without credentials, "
                         "whitespace or a fragment")
    return f"{scheme}://install?url={encode(ipa_url)}"


def baristore_source_url(feed=FEED):
    """HTTPS feed URL to paste into BariStore's source manager (not a URI handler)."""
    if not _public_https_url(feed):
        raise ValueError("the source feed must be a public HTTPS URL")
    return feed


def baristore_setup_url():
    """Official BariStore install/setup page for its rootshell + LocalDevVPN workflow."""
    return BARI_STORE_SITE


def credential_import_link():
    """Open KlyxSign's source-agnostic, Files-based credential-import route."""
    return "klyxsign://import-cert"


def handoff(kind, url):
    """Public-data-only KlyxSign source/install handoff. Never runs a shell command."""
    if not _public_https_url(url):
        raise ValueError("Use a public HTTPS URL without credentials, whitespace or fragments")
    if kind not in ("source", "ipa"):
        raise ValueError("Choose source or ipa")
    route = "source" if kind == "source" else "install"
    return f"klyxsign://{route}?url={encode(url)}"


def markdown(store_name, link):
    """A plain Markdown link for a README or a chat message."""
    return f"[Add to {store_name}]({link})"


def badge_image_url(store_name, action="add source"):
    """Shields.io badge image URL; no store URL is embedded in the image request."""
    label = urllib.parse.quote(store_name.replace(" ", "_"), safe="-_()")
    message = urllib.parse.quote(action.replace(" ", "_"), safe="-_")
    return f"https://img.shields.io/badge/{label}-{message}-f43f5e"


def markdown_badge(store_name, link, action="add source"):
    """Copyable Markdown image badge that links to the given handoff or setup URL."""
    image = badge_image_url(store_name, action)
    alt = f"{action.title()} with {store_name}"
    return f"[![{alt}]({image})]({link})"


def html_badge(store_name, link, action="add source"):
    """Copyable HTML image badge that links to the given handoff or setup URL."""
    image = html.escape(badge_image_url(store_name, action), quote=True)
    target = html.escape(link, quote=True)
    alt = html.escape(f"{action.title()} with {store_name}", quote=True)
    return f'<a href="{target}"><img src="{image}" alt="{alt}"></a>'


def all_links(feed=FEED, ipa_url=None):
    """Return the KlyxSign feed, neutral credential route and compatible source destinations."""
    out = {scheme: source_link(scheme, feed) for scheme in SOURCE_SCHEMES}
    out[FEATHER_SCHEME] = feather_link(feed)
    out["altdirect"] = altdirect_link(feed)
    out["baristore_source_manual"] = baristore_source_url(feed)
    out["baristore_setup"] = baristore_setup_url()
    out["credential_import"] = credential_import_link()
    if ipa_url:
        for scheme in INSTALL_SCHEMES:
            out[f"{scheme}_install"] = install_link(ipa_url, scheme)
    return out


def all_badges(feed=FEED, ipa_url=None):
    """Return a list of (label, markdown, html) snippets for copy/paste."""
    snippets = []
    for scheme, name in SOURCE_SCHEMES.items():
        link = source_link(scheme, feed)
        snippets.append((f"{name} source", markdown_badge(name, link), html_badge(name, link)))

    manual_feed = baristore_source_url(feed)
    snippets.append(("BariStore source URL (manual)",
                     markdown_badge("BariStore", manual_feed, "view source feed"),
                     html_badge("BariStore", manual_feed, "view source feed")))
    setup = baristore_setup_url()
    snippets.append(("BariStore setup", markdown_badge("BariStore", setup, "rootshell setup"),
                     html_badge("BariStore", setup, "rootshell setup")))
    credential_import = credential_import_link()
    snippets.append(("KlyxSign credential import",
                     markdown_badge("KlyxSign", credential_import, "import signing credentials"),
                     html_badge("KlyxSign", credential_import, "import signing credentials")))

    if ipa_url:
        link = install_link(ipa_url, "klyxsign")
        snippets.append(("KlyxSign preflight handoff",
                         markdown_badge("KlyxSign", link, "open KlyxSign preflight"),
                         html_badge("KlyxSign", link, "open KlyxSign preflight")))
    return snippets


def main():
    print(f"feed    {FEED}")
    print()
    for scheme, name in SOURCE_SCHEMES.items():
        print(f"{name:<30} {source_link(scheme)}")
    print(f"{'Feather':<30} {feather_link()}")
    print(f"{'AltDirect':<30} {altdirect_link()}")
    print(f"{'BariStore source (manual)':<30} {baristore_source_url()}")
    print(f"{'BariStore setup':<30} {baristore_setup_url()}")
    print(f"{'KlyxSign credential import':<30} {credential_import_link()}")
    print("  SideInstaller is an optional source client; this generator does not expose it as an install destination.")
    print("  BariStore runs in rootshell; connect LocalDevVPN. Paste the feed URL in its source manager.")
    print("  Open Minis was removed from the App Store; this is not its frozen Minis workflow.")
    print()

    example = f"https://github.com/{REPO}/releases/latest/download/KlyxSign.ipa"
    for scheme in INSTALL_SCHEMES:
        print(f"{'KlyxSign preflight':<30} {install_link(example, scheme)}")
    print("\nCopyable Markdown and HTML badges:")
    for label, markdown_snippet, html_snippet in all_badges(ipa_url=example):
        print(f"\n{label}\nMarkdown: {markdown_snippet}\nHTML:     {html_snippet}")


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
