# Getting started

KlyxSign signs and runs IPAs on the iPhone itself. No Mac, no Xcode, no developer
account. This page covers the one-time setup: getting the app onto the device and
giving it something to sign with.

If you only read one section, read [Why KlyxSign cannot install itself](signing-limits.md#why-klyxsign-cannot-install-itself).
It is the question every new user asks, and the answer is architectural rather than a
missing feature.

---

## Requirements

| | |
|---|---|
| iOS | 16.0 or later. Live Activities need 16.1. |
| Device | iPhone. Not iPad-optimised, not tested there. |
| Install access | A way to sideload an unsigned IPA: AltStore, SideStore, ESign, Sideloadly, or a paid developer certificate. |

KlyxSign is not on the App Store and cannot be. It signs and installs other apps,
which the App Store does not permit.

---

## Step 1: get KlyxSign onto the device

Download the `.ipa` from [Releases](https://github.com/raynmahbub/KlyxSign/releases)
and sign it with whatever tool you already use. Any of these work:

- **AltStore / SideStore** — pair once from a computer, then install from the app.
- **ESign** — import the IPA and a certificate, sign, install.
- **Sideloadly / your own tool** — sign on a computer and install over the cable.

The IPA in Releases is **unsigned**. That is deliberate: a signed copy would be
signed with someone's certificate, and it would stop working when that certificate
expired.

> **Expect the 7-day clock.** If you signed KlyxSign with a free Apple ID, iOS will
> refuse to launch it after 7 days. Re-sign it the same way you installed it. There is
> no in-app fix for this — the expiry belongs to the profile you installed it with, not
> to KlyxSign. See [Why KlyxSign cannot re-sign itself](signing-limits.md#why-klyxsign-cannot-re-sign-itself).

---

## Step 2: give it a signing identity

Open **Certificates**. The status bar at the top tells you whether the container
engine can currently sign anything:

- 🔴 *Container engine has no certificate* — nothing will install yet.
- 🟢 *Container engine has a signing certificate* — you are ready.

There are two ways to satisfy it:

**A `.p12` you already have.** Export one from a developer account, or from a signing
service. Import it in the Certificates tab. This is the only path that produces
signatures that last longer than 7 days, and the only one that keeps the app's own
entitlements.

**An Apple ID.** The bundled certificate manager can request a free 7-day certificate
for you. This is convenient and completely sufficient for running apps in container
mode, but the certificate expires weekly.

Either way, the certificate has to be **mirrored to the engines** before it does
anything. The tab has a **Sync** button for exactly this; the app also syncs on launch
when it finds a certificate the engines have not seen. If Sync fails, the status bar
stays red and an alert explains why — a certificate the container engine cannot read is
indistinguishable from no certificate at all.

---

## Step 3: install something

Put an IPA on the device by any route:

1. **AirDrop or Files** — share it to KlyxSign. It lands in the app's `Inbox/`.
2. **Wi-Fi uploader** — the app advertises itself as `klyxsign` over Bonjour. From any
   browser on the same network, open `http://klyxsign.local:8080` and drop the file in.
   See [the uploader notes](usage.md#wi-fi-upload).
3. **Discover** — add a repository source and install straight from the catalogue.
4. **A deep link** — `klyxsign://install?url=<https url>`. See
   [deep links](usage.md#deep-links).

Imported IPAs appear in **Library**. Tapping one shows the routing sheet, which says
which mode it chose and why. If it says SpringBoard, the app genuinely cannot run in a
container; see [routing](signing-limits.md#how-routing-decides).

---

## What to do when it goes wrong

**Nothing installs and the Certificates tab is red.** There is no certificate the
engines can use. Import one, or use an Apple ID, then press Sync.

**An app installs but will not open.** Check the Library entry's status — an expired
certificate and a revoked one both look like "installs, then immediately closes". If
the certificate is fine, the app may be encrypted with FairPlay; the inspector reports
`cryptid` and KlyxSign refuses to pretend it can fix that.

**An app installs but a guest app hangs on launch.** Safe Mode should catch the next
launch and start the guest with tweaks bypassed, plus a banner offering to turn them
back on. If a guest starts and then dies on its own, Safe Mode cannot see that yet —
it catches a failed hand-off, not a guest that dies after it starts.

**Every launch of a guest crashes.** Turn off tweak injection for that guest in its
settings. If it still crashes, the guest is incompatible with the container, not
misconfigured.

---

## Building it yourself

If you want to build rather than install, see [Build from source](../README.md#build-from-source).
You will need macOS and Xcode — the engine sources are C, Objective-C and Swift, and
`xcodegen` is a macOS binary.

---

## Next

- [Using KlyxSign](usage.md) — every tab, and what each one is for.
- [Signing and routing limits](signing-limits.md) — why the boundaries are where they are.
