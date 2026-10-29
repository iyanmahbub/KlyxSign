# Getting started

KlyxSign is an iPhone host for signing IPAs and registering guests. It must first be installed through an authorized signing and delivery workflow. A compatible identity/profile and, for paired delivery, an appropriate phone and transport are separate prerequisites.

If you only read one section, read [Why KlyxSign cannot install itself](signing-limits.md#why-klyxsign-cannot-install-itself).
It is the question every new user asks, and the answer is architectural rather than a
missing feature.

---

## Requirements

| | |
|---|---|
| iOS | 16.0 or later. Live Activities need 16.1. |
| Device | iPhone. Not iPad-optimised, not tested there. |
| Install access | A way to sideload an unsigned IPA once: any signing tool or a paid developer certificate, so the host itself can be provisioned. |

KlyxSign is not on the App Store and cannot be. It signs and installs other apps,
which the App Store does not permit.

---

## Step 1: get KlyxSign onto the device

Download the `.ipa` from [Releases](https://github.com/raynmahbub/KlyxSign/releases)
and sign it once with a tool that can provision the host and its embedded extension.
Any of the following works; KlyxSign does not depend on which one you pick:

- a pairing-based installer that provisions from a computer,
- an on-device signer that takes an IPA plus a certificate,
- a desktop signer that installs over the cable.

The IPA in Releases is **unsigned**. That is deliberate: a signed copy would be
signed with someone's certificate, and it would stop working when that certificate
expired.

> **Expect the 7-day clock.** If you signed KlyxSign with a free Apple ID, iOS will
> refuse to launch it after 7 days. Re-sign it the same way you installed it. There is
> no in-app fix for this — the expiry belongs to the profile you installed it with, not
> to KlyxSign. See [Why KlyxSign cannot re-sign itself](signing-limits.md#why-klyxsign-cannot-re-sign-itself).

---

## Step 2: give it a signing identity

Open **Certificates**. For imported material, select the `.p12`, its password and the provisioning profile made for that identity. For an Apple account, complete the interactive enrollment and select the resulting identity. Free provisioning usually gives short-lived app profiles; read the actual expiration rather than treating all Apple-account certificates as seven-day credentials.

For profiles limited to listed devices, configure the intended device's UDID. The routed signer checks the real key, leaf, identifier and associated profile before it signs. It does not promise to preserve capabilities the profile lacks. The **Sync** indicator reports a separate legacy mirror used by the guest runtime, not device reachability or a verified installation. See [security notes](security.md).

---

## Step 3: install something

Put an IPA on the device by any route:

1. **AirDrop or Files** — share it to KlyxSign. It lands in the app's `Inbox/`.
2. **Wi-Fi uploader** — the app advertises itself as `klyxsign` over Bonjour. From any
   browser on the same trusted network, open the **full upload URL** shown in Settings. The anonymous root does not display the form.
   See [the uploader notes](usage.md#wi-fi-upload).
3. **Discover** — add a repository source and download into the embedded signer library.
4. **A deep link** — `klyxsign://install?url=<https url>`. See
   [deep links](usage.md#deep-links).

For the reviewed path use **Containers → +** or open the file from Files. Confirm the guest or signed Home Screen route. The embedded signer library is a separate flow. See [routing](signing-limits.md#how-routing-decides) and the [physical acceptance checks](device-validation.md).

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
