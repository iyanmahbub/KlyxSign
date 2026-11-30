# Using KlyxSign

Day-to-day use: what each tab does, what the IPA review screen checks, and where
app-owned files are staged. For first-time setup, read
[Getting started](getting-started.md) first.

---

## The four tabs

### Containers

The guest list is separate from apps installed on the Home Screen. Registering a
guest only unpacks and records it; a later launch still depends on a usable host,
runtime, compatible guest and any required signing identity.

Per guest you can toggle tweak injection, edit its `Info.plist`, change its icon,
manage individual tweak files, and export or restore a checksummed sandbox backup.
Safe Mode is per guest: after repeated rapid crashes with tweaks enabled, KlyxSign
can offer a one-session launch without injection so you can disable the faulty tweak.

The Runtime filter also shows Home Screen app records. Those records are local
signing-library metadata, not an inventory reported by iOS.

### Discover

Discover merges enabled AltStore-style, ESign and Feather feeds by bundle identifier.
Search app name, developer or bundle ID; filter categories; inspect source health and
versions; pin entries or hide them from the catalog; and select the offering to
 download. KlyxSign's optional first-party feeds are:

- Stable: `https://raynmahbub.github.io/KlyxSign/source.json`
- Beta / Nightly: `https://raynmahbub.github.io/KlyxSign/nightly.json`

A feed is catalogue metadata, not proof that an IPA is safe or signed by its author.
Downloads still pass through the app's import/review path.

### Sources

Manage source URLs, refresh their health, and inspect saved copies used when a feed
cannot currently be reached. A failed source does not have to hide its last cached
catalogue. Per-app pin/skip rules are shared with Discover and update checks.

The same tab hosts **LAN Upload**. Start the server on a trusted local network, then
use the full session URL and six-digit PIN shown by KlyxSign. The PIN authorizes
uploads/WebDAV writes; HTTP traffic is not encrypted, and an upload is never executed
silently. Received IPA files enter the same review flow as Files imports.

### Settings

Settings is a searchable index containing:

- **Signing & Apple Account** — imported identities, profile compatibility, Apple ID
enrollment, GrandSlam two-factor verification, and Anisette source selection. The
Anisette health probe calls `/v3/client_info` without sending credentials.
- **IPA & Signing Rules** — default routing, working-copy strip defaults, guest Safe
Mode guard and staged-file cleanup.
- **Delivery, Pairing & LAN** — paired-device setup, transport choice, upload server,
recovery journal and local storage controls.
- **Appearance & Experience** — themes, accents, tab layout, Game Mode, redaction,
Live Activity preferences and haptics.
- **Vault, Storage & Diagnostics** — encrypted metadata backup, kept originals and
runtime diagnostics.
- **About KlyxSign** — product identity, AGPL-3.0 notice, source feeds and an
on-demand stable/nightly release check. The checker only reports official feed
metadata and opens the GitHub release/download page. It does not replace or install
KlyxSign; use a sideload workflow you trust. A feed-provided SHA-256 is not an
independent signature.

---

## IPA X-Ray, Preflight & OneView Pipeline

Files, Share Sheet, HTTPS install URLs, LAN uploads and Discover downloads converge
on the reviewed IPA sheet. It binds review to the input bytes with a local SHA-256
receipt, then reports bundle metadata, architecture, minimum iOS, package size,
FairPlay encryption, nested targets, selected-profile compatibility and declared
privacy signals before the route runs. This hash is a local consistency check, not a
publisher signature.

The sheet can:

- Register a guest or request SpringBoard delivery. Push and app-extension metadata
  are routing hints; they do not prove a profile grants those capabilities.
- Offer **Sign Without Watch App**, **Sign Without Extensions** and **Strip App
  Groups** on a private working copy. The imported IPA is not modified.
- Create a side-by-side **clone** by changing its bundle identifier. KlyxSign checks
the selected profile against that new identifier when signing; the preflight card
continues to describe the source bundle ID until that check runs.
- Create a single-architecture **thin copy** from a universal IPA. Every Mach-O file
  must contain the selected architecture. If any nested binary does not, thinning
  stops without publishing a partial copy. Thinning is not decryption: a
  FairPlay-encrypted executable remains blocked. When bytes change, invalidated code
  seals and embedded profiles are removed, and the new copy returns to X-Ray for
  review and signing.
- Show the **Diagnostic Error Coach** after a failure. Known blockers get a specific
  next step, such as checking the profile, switching transport or applying a safe
  working-copy strip. Temporary failures can be retried; technical details and the
  bounded OneView log can be shared.

The OneView dashboard tracks Inspect → Sign → Deliver → Verify, provides a bounded
engine transcript, and distinguishes an iOS handoff from a completed installation.
A successful prompt is not an OS install receipt; check the Home Screen. For the
limitations behind each route, see [Signing and routing limits](signing-limits.md).

---

## Importing IPAs

### AirDrop, Files and share sheet

Pick or share an IPA to KlyxSign. It stages an app-owned copy and routes it; the
provider's original is not overwritten. The review sheet binds to the exact bytes
that were inspected, and will ask you to inspect again if they change.

### Wi-Fi upload

Start LAN Upload from **Sources** or **Settings → Delivery, Pairing & LAN**, then use
the full session URL shown on the device. The anonymous root does not disclose the
upload form or token.

- A six-digit PIN is required for writes; only `.ipa` / `.tipa` packages are accepted.
  Import certificates and profiles locally from Files, not over HTTP.
- The server checks the `Host` header as a filter, not as proof of peer identity.
- Requests are bounded and stored as files; no upload is executed. One request is
  buffered at a time with a 256 MiB request ceiling and 32 KiB header cap.
- The listener uses plain HTTP on the local network. Use it only on a trusted network;
  TLS is not implemented.
- If Bonjour does not resolve, use the device IP with the same session URL. The
  server listens on all interfaces while enabled.

### Deep links

The `klyxsign://` scheme is declared in `Config/Info.plist`:

```
klyxsign://install?url=<https url>    download, then route
klyxsign://install?path=<file path>   route a local IPA
klyxsign://tab/<discover|containers|sources|settings>
klyxsign://tab/library                legacy alias for Containers
klyxsign://tab/certificates            legacy alias for Settings
klyxsign://transfer                   start the uploader
```

Links request a foreground review; they do not bypass the confirmation sheet.

---

## Automation & recovery

### Expiry checks

`BGAppRefreshTask` asks iOS for an opportunity to check certificates. It can flag
approaching expiry, check revocation and refresh the guest certificate mirror. It does
**not** issue a replacement certificate, renew an installed app, or guarantee a
background run time. Plan a foreground re-sign and install using the actual profile
expiry.

### Siri Shortcuts

Two App Intents are exposed on iOS 16+:

- **Refresh KlyxSign Certificates**
- **Check KlyxSign App Updates**

They are findable in Shortcuts and can be used as automation actions, but iOS still
decides when a personal automation runs.

### Delivery recovery

KlyxSign keeps a non-secret install-attempt record and labels the point where it asked
iOS to take over. It cannot query system app inventory or verify launch. Retry uses
the already signed artifact when available; it does not claim that the earlier handoff
failed or undo a system install.

---

## Encrypted backup

**Settings → Vault, Storage & Diagnostics** can export a `.klyxbackup` file.

The vault contains repository lists, tweak names and certificate *details* such as
nicknames, expiry dates and team identifiers. It never contains private keys, `.p12`
contents or passwords. A restored backup tells you which identity you had; it cannot
sign anything, so re-import the identity itself.

The format uses PBKDF2-HMAC-SHA256 (310,000 rounds) plus AES-GCM, with authenticated
metadata. A wrong password or modified byte fails restore rather than partially
applying. Test vectors are in `Tools/klyx-vault-vector.py`. Losing the password means
losing the file; there is no recovery path.

---

## Live Activities

Download, signing, transfer and transport-reported install progress appear on the Lock
Screen and Dynamic Island (iOS 16.1+). The six-digit PIN appears only during pairing
and is cleared at completion. If activities do not appear, enable them for KlyxSign in
iOS Settings; the app cannot grant itself permission. The terminal activity is a
handoff state, not an OS install receipt.

---

## App-owned storage

| Location | Contents |
|---|---|
| `Application Support/KlyxSign/StagedIPAs/` | Private copies staged from Files, links, Discover or LAN |
| `Documents/Signed/` | Signed output artifacts |
| `Application Support/KlyxSign/keptOriginals/` | Optional immutable source-IPA cache |
| `Application Support/KlyxSign/Certificates/` | Certificate files used by the engines |
| `Application Support/KlyxSign/state.json` | Signer state, including the certificate list |
| App Group `Containers/` | Guest bundle, sandbox and tweak storage shared with runtime components |

Guests run as separate processes. KlyxSign cannot kill them from the host; use the app
switcher.

---

## Next

- [Signing and routing limits](signing-limits.md) — why each boundary exists.
- [Getting started](getting-started.md) — setup, if you skipped it.
