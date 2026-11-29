# Using KlyxSign

Day-to-day use: what each tab does, what the routing sheet is telling you, and where
your files end up. For first-time setup, read [Getting started](getting-started.md)
first.

---

## The five tabs

### Containers

The guest list: apps that run inside KlyxSign's own process. A container-hosted app
needs no install, so it does not consume a home-screen icon, does not need its own
provisioning, and does not expire when a 7-day profile does.

Per guest you can toggle **tweak injection**, edit its `Info.plist`, and change its
icon. The toggles are per-guest on purpose: one crashing tweak should not take out
every app.

A guest that launches and hangs may trigger **Safe Mode**. When it does, a banner
appears above the list with the only decision that matters: turn injection back on, or
leave it off.

### Discover

Repository browsing. Add a source URL and KlyxSign fetches its catalogue. Installs from
here use the embedded signer library; this is not the host Files routing sheet.

**Adding KlyxSign itself as a source.** A repository feed is published at
`https://raynmahbub.github.io/KlyxSign/source.json`, so AltStore, SideStore and
LiveContainer can list new builds alongside your other sources.

| App | Link |
|:--|:--|
| AltStore | `altstore://source?url=<feed>` |
| SideStore | `sidestore://source?url=<feed>` |
| LiveContainer | `livecontainer://source?url=<feed>` |

`<feed>` is the URL above, percent-encoded. The [portal](https://raynmahbub.github.io/KlyxSign/)
has the working buttons and copyable Markdown; the handlers only work on a device with
that app installed.

- Sources are added by URL, `http` or `https`. A bare hostname assumes `https://`.
  Plain HTTP is supported for sources you host yourself, but it is readable by anyone
  on the network path — [prefer HTTPS](signing-limits.md#repository-urls-and-cleartext).
- Clearing a source removes it and its cache. The installed apps are untouched.
- **Check for updates** compares the library against what each source advertises and
  reports a candidate only when the source's version is genuinely *newer* — a source
  offering `1.0.0` to a device holding `2.0.0` is not an update.

### Library

The embedded library of imported and signed files is not an inventory of apps installed by iOS. Use **Containers → +** or open an IPA from Files for the host routing sheet.

### Certificates

Signing identities, plus the status bar and the **Sync** button described in
[Getting started](getting-started.md#step-2-give-it-a-signing-identity).

Two different things can be wrong with a certificate, and the UI distinguishes them:

| Status | Means |
|---|---|
| Expired | Past its `notAfter`. Re-issue it. |
| Revoked | The issuing authority invalidated it. Re-issue it; do not reuse it. |

A cached revocation check can be stale or unknown. The routed signer rejects a known-revoked identity; that is not an online trust verdict.

### Settings

Service status, encrypted backup, Siri & Automation, and About.

---

## The routing sheet

On the host Files path the sheet shows a recommendation based on bundle layout and Info.plist:

| Mode | Chosen when | What happens |
|---|---|---|
| **Container** | no `remote-notification`, no extensions | Can register a guest or choose signed Home Screen delivery. The host must remain usable. |
| **SpringBoard** | `remote-notification` in `UIBackgroundModes`, or `.appex` bundles present, or the IPA *is* an extension | Requests installed delivery; unsupported nested targets are refused. |

Push and extensions are hard requirements, not preferences. APNs registration is keyed
to an installed bundle identity, and the system only discovers widgets and other
extensions from an installed bundle. A container-hosted app would start, look fine, and
then have a dead notification feature or no widget at all. Rewriting the app to remove
them would strip a feature you wanted, so the router recommends installed delivery instead. That recommendation does not provision an extension.

See [Signing and routing limits](signing-limits.md) for the reasoning in full.

---

## Importing IPAs

### AirDrop, Files, share sheet

Any of these hands the file to KlyxSign, which places it in `Documents/Inbox/` and
routes it. This is the path with the fewest moving parts.

### Wi-Fi upload

KlyxSign advertises a Bonjour service named `klyxsign` on `_http._tcp`. From a browser
on the same network:

```
http://klyxsign.local:8080
```

Start the server in **Settings → Background & Transfer**, then open the full **Upload URL** shown on the device. The bare host does not reveal the token.

- **A token is required.** GET the session URL for the form; POST the IPA to that same URL. Only `.ipa` / `.tipa` archives are accepted. Import certificates/profiles locally, not over HTTP. Stop the session when finished; starting another produces a different token.
- **Host header is checked.** A request must name `klyxsign.local` or the Bonjour name,
  or an accepted local address. This is a filter, not proof of peer identity.
- **Requests are bounded**, and **nothing is executed**: a file lands in the Inbox
  and goes through the same routing as any other import. The current implementation
  buffers one request at a time, with a 256 MiB request ceiling and 32 KiB header cap.
- **The listener is HTTP only.** The session token controls who may upload, but the
  upload is not encrypted in transit. Use it only on a trusted local network; TLS is
  not implemented and there is no listener on port 8081.
- Some networks block Bonjour or client-to-client traffic. If `klyxsign.local` does not
  resolve, use the device's IP address with the same token path — the server listens on
  all interfaces.

### Deep links

The `klyxsign://` scheme is declared in `Config/Info.plist`:

```
klyxsign://install?url=<https url>    download, then route
klyxsign://install?path=<file path>   route a local IPA
klyxsign://tab/<containers|discover|library|certificates|settings>
klyxsign://transfer                   start the uploader
```

These are what make Shortcuts automations possible without a Shortcuts-specific API.

---

## Automation

### Expiry checks

`BGAppRefreshTask` asks iOS for an opportunity to check certificates. It flags approaching expiry, can check revocation and refreshes the guest certificate mirror. It does **not** issue a replacement certificate, renew a provisioned app, or reinstall it. Use the actual profile expiry to plan a foreground re-sign and install. Neither a background request nor a Shortcuts automation guarantees a run time.

### Siri Shortcuts

Two `AppIntent`s are exposed (iOS 16+):

- **Refresh KlyxSign Certificates**
- **Check KlyxSign App Updates**

Both are findable in the Shortcuts app and usable as automation actions.

---

## Encrypted backup

**Settings → Encrypted backup** produces a `.klyxbackup` file.

What is inside: repository lists, tweak names, and certificate *details* — nicknames,
expiry dates, team identifiers. What is never inside: private keys, `.p12` contents, or
any password. A restored backup tells you which certificate you had; it cannot sign
anything, so you must re-import the identity itself.

The format is PBKDF2-HMAC-SHA256 (310 000 rounds) plus AES-GCM, with a 46-byte header
that is authenticated as additional data. If the password is wrong or a byte was
flipped, restore fails rather than partially applying. There are format vectors in
`Tools/klyx-vault-vector.py` if you want to implement a reader.

Losing the password means losing the file. There is no recovery path, deliberately.

---

## Live Activities

Download, sign and renewal progress appear on the Lock Screen and in the Dynamic
Island (iOS 16.1+). If they do not appear, check that Live Activities are enabled for
KlyxSign in iOS Settings; the app cannot grant itself that permission.

---

## Storage layout

Where things actually live, if you need to find or remove them:

| Path | Contents |
|---|---|
| `Documents/Inbox/` | IPAs handed over by iOS or uploaded |
| `Documents/Signed/` | Signed output |
| `Application Support/KlyxSign/Certificates/` | The identities the engines read |
| `Application Support/KlyxSign/state.json` | Signer state, including the certificate list |
| App group `Containers/` | Guest container storage, shared with the sandbox engines |

Guests run as separate processes. KlyxSign cannot kill them from the host, so use the
app switcher.

---

## Next

- [Signing and routing limits](signing-limits.md) — why each boundary exists.
- [Getting started](getting-started.md) — setup, if you skipped it.
