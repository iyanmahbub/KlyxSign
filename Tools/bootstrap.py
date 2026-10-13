#!/usr/bin/env python3
"""
bootstrap.py -- verified one-tap links and copyable badges for KlyxSign.

KlyxSign's own routes are the primary handoff (`klyxsign://source`,
`klyxsign://install`, `klyxsign://import-cert`). Two other groups appear here:

* Interoperable iOS URL schemes that other clients document and that a user may
  already have installed (`altstore://`, `sidestore://`, `livecontainer://`).
  These are protocol identifiers, not credits: each is used only to hand a feed
  URL to an app the user chose to install.
* Plain HTTPS destinations, which need no scheme at all.

Query-form values that contain a nested URL are percent-encoded exactly once.
The generator never invents a custom scheme; if a client documents no handler it
is represented by its HTTPS feed or setup page instead.
"""

import html
import urllib.parse

REPO = "raynmahbub/KlyxSign"
PAGES = "https://raynmahbub.github.io/KlyxSign/"
FEED = PAGES + "source.json"

# Interoperable iOS ecosystem URL schemes. `<scheme>://source?url=<feed>` is the
# documented route for each of these clients; KlyxSign never depends on one.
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


def install_link(ipa_url, scheme="klyxsign"):
    """Request installation/inspection of an IPA hosted at a public HTTPS URL."""
    if scheme not in INSTALL_SCHEMES:
        raise ValueError(f"{scheme!r} is not a documented install scheme; have "
                         f"{sorted(INSTALL_SCHEMES)}")
    if not _public_https_url(ipa_url):
        raise ValueError("the IPA must use a public HTTPS URL without credentials, "
                         "whitespace or a fragment")
    return f"{scheme}://install?url={encode(ipa_url)}"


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


def markdown(client_name, link):
    """A plain Markdown link for a README or a chat message."""
    return f"[Add to {client_name}]({link})"


def badge_image_url(client_name, action="add source"):
    """Shields.io badge image URL; no client URL is embedded in the image request."""
    label = urllib.parse.quote(client_name.replace(" ", "_"), safe="-_()")
    message = urllib.parse.quote(action.replace(" ", "_"), safe="-_")
    return f"https://img.shields.io/badge/{label}-{message}-f43f5e"


def markdown_badge(client_name, link, action="add source"):
    """Copyable Markdown image badge that links to the given handoff or setup URL."""
    image = badge_image_url(client_name, action)
    alt = f"{action.title()} with {client_name}"
    return f"[![{alt}]({image})]({link})"


def html_badge(client_name, link, action="add source"):
    """Copyable HTML image badge that links to the given handoff or setup URL."""
    image = html.escape(badge_image_url(client_name, action), quote=True)
    target = html.escape(link, quote=True)
    alt = html.escape(f"{action.title()} with {client_name}", quote=True)
    return f'<a href="{target}"><img src="{image}" alt="{alt}"></a>'


def all_links(feed=FEED, ipa_url=None):
    """Return the KlyxSign feed, neutral credential route and compatible source destinations."""
    out = {scheme: source_link(scheme, feed) for scheme in SOURCE_SCHEMES}
    out["klyxsign_source"] = handoff("source", feed)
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

    own_source = handoff("source", feed)
    snippets.append(("KlyxSign source handoff",
                     markdown_badge("KlyxSign", own_source, "add source"),
                     html_badge("KlyxSign", own_source, "add source")))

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
    print(f"{'KlyxSign source':<30} {handoff('source', FEED)}")
    for scheme, name in SOURCE_SCHEMES.items():
        print(f"{name:<30} {source_link(scheme)}")
    print(f"{'KlyxSign credential import':<30} {credential_import_link()}")
    print("  SideInstaller is an optional source client; this generator does not expose it as an install destination.")
    print("  Custom schemes are handed to an already installed client; the HTTPS feed needs no app at all.")
    print()

    example = f"https://github.com/{REPO}/releases/latest/download/KlyxSign.ipa"
    for scheme in INSTALL_SCHEMES:
        print(f"{'KlyxSign preflight':<30} {install_link(example, scheme)}")
    print("\nCopyable Markdown and HTML badges:")
    for label, markdown_snippet, html_snippet in all_badges(ipa_url=example):
        print(f"\n{label}\n  {markdown_snippet}\n  {html_snippet}")


if __name__ == "__main__":
    main()
