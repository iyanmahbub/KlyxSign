# Signing and routing limits

Why KlyxSign cannot do certain things, and what to do instead. Some restrictions are imposed by iOS and profiles; others are limitations of the current implementation.

---

## Why KlyxSign cannot install itself

This is the first question every user asks, and the answer is a bootstrapping problem
rather than a bug.

Installing an app on iOS is not a file copy. iOS will only launch a binary whose
signature is valid and whose signing identity the device trusts. That means:

1. To install KlyxSign, something must sign KlyxSign.
2. Before KlyxSign can run, another authorized tool must deliver that signed host. Signing may take place on a Mac.

If KlyxSign were that thing, it would have to be running before it was installed. So
some other signer has to go first — AltStore, SideStore, ESign, Sideloadly, or a paid
certificate — exactly once.

An already installed KlyxSign still needs a valid host profile and an authorized
signing identity, compatible payload and usable delivery route for each install.

There is no way around this in an app. A self-installing app would need to be trusted
before it was trusted.

### The 7-day clock on the bootstrap

If you signed KlyxSign with a free Apple ID, the profile that installed it expires after
7 days and iOS refuses to launch it.

That timer belongs to the profile iOS was given at install time. KlyxSign cannot extend
it, replace it, or reinstall itself under a new one, for the same reason it cannot
install itself the first time: re-signing the *running* app does not change the profile
the system already validated.

In practice: re-sign the bootstrap IPA the same way you installed it, roughly weekly.
This is why most users move to a paid certificate — it makes the bootstrap long-lived
and everything after it is handled in-app.

---

## Why KlyxSign cannot re-sign itself

Same root cause, one level up. KlyxSign can re-sign *guests*, because it owns their
bundles and the system validates them at install. It cannot refresh its own signature in
place: the code pages of a running process are already mapped and validated, and no app
may rewrite its own executable and have the system accept it.

Background checks do not reissue identities or reinstall apps, including KlyxSign.

---

## How routing decides

`SmartInstallRouter` makes exactly one decision with two inputs: does the app need an
*installed* bundle identity?

**Container mode** is the default because it is strictly cheaper: no install, no
home-screen icon, no per-app provisioning, and no expiry tied to a 7-day profile. An app
runs inside KlyxSign's own process.

**SpringBoard mode** is forced in three cases:

| Trigger | Detected from | Why container mode cannot work |
|---|---|---|
| Push notifications | `UIBackgroundModes` contains `remote-notification` | APNs registration is bound to an installed bundle id plus a provisioning profile. A container-hosted app can never obtain a device token, so notifications would fail silently. |
| Bundled extensions | `.appex` bundles in `PlugIns/` or `Extensions/` | WidgetKit, Share and Intent extensions are discovered by the system from an installed bundle. Inside a container they are never registered. |
| The IPA is itself an extension | `NSExtension` present in its `Info.plist` | Same discovery problem, one level down. |

The alternative — stripping push or extensions so everything runs in a container —
would delete a feature the user wanted without asking. KlyxSign recommends installed delivery instead, but refuses unsupported nested signing.

Detection reads the IPA's real bundle layout rather than guessing from the bundle id,
and it is case-insensitive on `remote-notification`: an IPA's plist is untrusted input,
and a capitalised value must not silently downgrade a push app into a mode where push
cannot possibly work.

---

## What signing actually does

KlyxSign drives the vendored signer. Two things matter for expectations:

The **routed IPA flow** uses the selected certificate's associated profile or asks for an app profile through the selected Apple account. It checks the key/leaf, team, authorized identifier, known target UDID for device-limited profiles, and dates. It passes those bytes into SayoCore. The signer derives entitlements from the profile; this is not a guarantee that the original app's capabilities survive. Unsupported nested apps/extensions are refused rather than silently stripped. Frameworks can be signed before the containing app.

The embedded Library signer has additional options. Guest compatibility signing through `ZSigner` still has a separate defaults contract. A successful function return is not a trust check; use the [device-validation checklist](device-validation.md) for acceptance evidence.

---

## Certificate failures

| Symptom | Cause | Fix |
|---|---|---|
| Nothing installs; Certificates tab red | No identity the engines can read | Import a `.p12` or request an Apple ID certificate, then press **Sync** |
| Install succeeds, app closes instantly | Certificate expired or revoked | Re-issue it. Revoked certificates are checked over OCSP before renewal and are never reused |
| Certificate fine, app still closes | App is FairPlay-encrypted | Not signable. The inspector reports `cryptid`; KlyxSign does not pretend otherwise |
| Renewal did not happen overnight | iOS deprioritised background refresh | Run a foreground check; Shortcuts can request one, not guarantee one |

Two states that look identical and are not: **expired** means past `notAfter`,
**revoked** means the authority invalidated it early. Both need a new certificate, but a
revoked one must not be reused even if its date suggests otherwise.

---

## Safe Mode, and what it cannot see

`SafeModeGuard` records a pending launch before handing off to a guest. If the next app
start finds that record still pending — meaning the guest never reported healthy — it
starts with tweak injection bypassed and shows a banner offering to re-enable it.

It covers **a guest that fails to start or hangs during launch.**

It does **not** cover **a guest that starts, reports healthy, and then dies later.** By
the time the failure happens the record has already been cleared, and there is no signal
from the guest process that it died. That case surfaces as "it crashed after a few
seconds" with no automatic recovery.

The record is also bounded: a launch older than 12 hours is treated as a stale record
(you probably force-quit a working app days ago) rather than evidence of a crash, and a
record stamped in the future is ignored as corrupt. Escalation never overrides a user
who already turned Safe Mode on.

Workaround for a guest that dies after launch: turn off tweak injection for that guest
manually, in its settings.

---

## Guests are separate processes

KlyxSign cannot terminate a guest from the host. Once a guest is running it is its own
process; use the app switcher. This is a property of how guests are hosted, not an
omission.

---

## Repository URLs and cleartext

Repository sources accept `http` and `https`. Both work, including plain HTTP to a
public host, because repository URLs are chosen by the user at runtime and cannot be
known when the app is built.

**Which scheme gets used:**

| You type | What is fetched |
|---|---|
| `example.com/repo.json` | `https://example.com/repo.json` — a scheme is assumed when none is given |
| `https://example.com/repo.json` | as written |
| `http://example.com/repo.json` | as written, plain HTTP |
| `ftp://example.com` | rejected — only `http` and `https` are sources |
| `httpbin.org` | `https://httpbin.org` — a hostname that merely *starts* with "http" is not mistaken for a scheme |

**Why App Transport Security permits cleartext.** `Config/Info.plist` sets
`NSAllowsArbitraryLoads` and nothing else under `NSAppTransportSecurity`. It has to be
this key rather than a narrower one, for three reasons that all apply at once:

- A user can enter a repository URL the app has never seen, so an
  `NSExceptionDomains` allowlist — which can only name hosts known in advance — cannot
  cover it.
- `NSAllowsLocalNetworking` covers only local addresses, so it would block a remote
  `http://` source.
- `NSAllowsLocalNetworking` also **cancels** `NSAllowsArbitraryLoads`: on iOS 10 and
  later the fine-grained keys make the system ignore arbitrary loads entirely. Shipping
  both is the failure mode where the plist reads as permissive and every remote
  `http://` request still fails with `NSURLErrorDomain -1022`. `Tools/klyx-arch-check.py`
  asserts this shape so it cannot be reintroduced.

Local networking is covered by the same key: the Wi-Fi uploader at
`http://klyxsign.local:8080` and the on-device install server at
`http://127.0.0.1:PORT` continue to work.

**Prefer HTTPS anyway.** The scheme is assumed to be HTTPS when you omit it, and every
public AltStore and SideStore repository is served over HTTPS. Plain HTTP means anyone
on the network path can read and modify what you download. Cleartext support exists so a
self-hosted source on a LAN or a host with no certificate is still usable — not as a
recommendation.

---

## Where the full list lives

This page covers signing and routing. For build-level gaps — a missing static library,
an uncompiled tree, engine-level limitations — see
[Engines/README.md](../Engines/README.md), which keeps the full list.

---

## Next

- [Getting started](getting-started.md) — setup.
- [Using KlyxSign](usage.md) — what each tab does.
