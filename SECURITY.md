# Security Policy

KlyxSign signs code, handles signing identities, and runs a local transfer listener.
Those are exactly the areas where a bug is a security bug, so this policy says what
is in scope, how to report it privately, and what a reporter can expect.

## Supported versions

KlyxSign is pre-1.0. Security fixes land on `main` and ship in the next tagged
release; only the newest release and `main` are supported.

| Version | Supported |
|---|---|
| `main` (unreleased) | ✅ |
| Newest `vX.Y.Z` tag | ✅ |
| Anything older | ❌ — upgrade first |

## Reporting a vulnerability

**Do not open a public issue for a security report.**

- Preferred: GitHub's private advisory flow —
  <https://github.com/raynmahbub/KlyxSign/security/advisories/new>
- Alternatively, email the maintainer listed in `project.yml`'s repository metadata.

Include, as far as you can:

1. The affected version (tag or commit), device, and iOS version.
2. A minimal reproduction — inputs, the exact route or screen, and the outcome.
3. The impact you believe it has, and whether it needs a device in hand.

Never include real signing material in a report. A redacted `.p12`, profile, Apple
ID, password, pairing record, UDID, or token is enough to describe a bug.

### What to expect

| Stage | Target |
|---|---|
| Acknowledgement | 3 working days |
| Initial assessment and severity | 10 working days |
| Fix or mitigation plan | 30 days for high/critical, best effort otherwise |
| Public disclosure | Coordinated, after a fix ships or 90 days, whichever is first |

Reporters are credited in the release notes unless they ask not to be.

## In scope

- The signing pipeline: `Core/KlyxMachO`, `KlyxSign/Services/Signing/`.
- Identity handling: `.p12` import, Apple ID enrollment, Keychain storage,
  certificate mirroring, the encrypted vault.
- The guest runtime: `Core/KlyxGuestRuntime`, `Core/KlyxHook`, `Services/GuestRuntime/`.
- Archive handling: ZIP/IPA parsing and extraction bounds.
- Transport: `Core/KlyxDeviceLink`, the LAN upload listener, the loopback install
  server, and the source/download URL policy.
- Repository feeds, catalog parsing, and the GitHub Pages portal under `docs/site/`.
- Supply chain: the build, the workflows, and any published artefact.

## Out of scope

- Bugs that require a jailbroken device, a modified binary, or a self-signed host
  built from a fork with different entitlements.
- Anything that requires the user to disable a documented safety check.
- Reports that a signature can be forged without a private key, or that iOS accepts
  an unsigned build. That is the platform, not KlyxSign.
- Denial of service through a deliberately malformed file that still fails closed
  with a bounded allocation.
- Findings in third-party services the user configures (an anisette provider, a
  repository host, a certificate authority). Report those to that operator.

## Security expectations in this repository

These are enforced in CI, not just described:

- No third-party code, assets, or binaries in the tree (`Tools/verify-provenance.py`).
- No committed signing material; `.p12`, `.mobileprovision`, `.ipa` are gitignored
  and rejected by the repo-budget job.
- Every archive read is bounded in entry count, entry size, and total extracted
  bytes, and is CRC-checked (`Tools/test-archive-safety.py`).
- The vault format has a published, reproducible test vector
  (`Tools/klyx-vault-vector.py`).
- The deployment floor and entitlement set are asserted by
  `Tools/klyx-arch-check.py`, so a silent capability regression fails the build.

## Handling of signing material

Read [`docs/security.md`](docs/security.md) before importing real credentials. In
short: imported identities live in the app group, the legacy guest mirror places a
`.p12` and its password together, and a LAN observer can read upload traffic. Those
are documented trade-offs with mitigations, not secrets.

## Acknowledgement

KlyxSign is designed and engineered by Rayn Mahbub ([@raynmahbub](https://github.com/raynmahbub)).
Security reports are handled by the maintainer directly.
