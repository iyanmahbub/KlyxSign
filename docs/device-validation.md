# KlyxSign real-device validation checklist

This checklist records the work that simulators and source tests cannot establish. No item is marked passed without an attached run record. Fill in device model, iOS build, KlyxSign commit, identity type, source artifact hash, result, logs and date for each run. Never include passwords, private keys, pairing records or raw device identifiers in shared diagnostics.

**Current handoff:** [implementation CI at `cc83924`](https://github.com/raynmahbub/KlyxSign/actions/runs/46237194573) passed the device build/link/package and independently verified the simulator's signed test output. No physical-device result is attached. Start with the [P0 run](#first-run-the-p0-decision) below, not with the self-issued CI profile.

## Required lab setup

- At least one physical iPhone on the supported minimum iOS major and one on the current supported iOS release; record exact point releases/builds.
- A disposable test Apple ID for free signing; separate paid-team identity only when explicitly testing that workflow.
- Non-production test certificate/profile and IPA fixtures with known hashes, entitlements, extensions, minimum OS, and both valid and expired profile cases.
- A second host on a trusted isolated Wi-Fi network for LAN upload; separate tests for Wi-Fi client isolation and loss of network.
- A Mac with Xcode for sysdiagnose, Console, device logs and companion workflow setup. Never rely on a simulator for certificate trust, APNs, installation, pairing or background scheduling conclusions.
- Clear test data between runs. Use only apps/accounts/devices authorized for testing.

## First run: the P0 decision

1. Record the host commit, the CI `device-link.json` and unsigned-package SHA-256. Have a supported signer provision and sign the **host and embedded extension** for the phone. A generic unsigned build is not runnable evidence.
2. Use your own minimal app with a framework and known bundle ID, version, entitlements, input hash and a visible launch marker. Use an Apple-issued profile for that device. **Do not install the self-issued CI test fixture.** Start with an imported pair; run the Apple-account workflow separately.
3. In Certificates select the pair. Use **Containers → +** or open the IPA from Files; check the route sheet's bundle ID and version. Confirm signed Home Screen delivery. Save the resulting IPA from `Documents/Signed/`; compare its SHA-256, embedded profile, identifiers, nested signatures and effective entitlements with the expected artifact on the Mac (`codesign --verify --deep --strict` on the extracted app). Do not publish raw profiles, which may contain device IDs.
4. Record the **separate** outcomes: was there a pairing record, did the probe reach the intended phone, did upload start, did the install service report completion (or was an OTA URL merely dispatched), does the device show the expected app/version, does it launch the marker? An uncertain delivery is **unknown**, not success. An IPA in Library is not installed-app inventory.
5. Repeat with an unavailable tunnel and an interrupted install. Confirm no unintended fallback, no changed input and no replacement of a prior valid signed artifact. After relaunch, open Settings → Device installation → Delivery recovery, check the intended phone, and record whether the app is present. Verify this only closes the warning: KlyxSign must not auto-retry, and the record is not OS inventory proof. Record a refusal for unsupported extensions; do not strip them to manufacture a pass. Record any guest handoff/launch in a separate row.

## Workflow checklist

| Workflow | Physical-device checks | Notes / current capability caveat |
|---|---|---|
| Certificate import | Import encrypted `.p12`; wrong password; malformed file; expiry display; keychain/engine mirror; restart and re-check | Verify secret is never logged. Certificate unlock is not CA trust validation. |
| Apple account signing and 2FA | Exercise trusted-device request, six-digit code entry/autofill, resend, SMS fallback, switching back to a trusted device, wrong/expired code and rate-limit diagnostics; create identity and inspect team/expiry | Requires disposable Apple ID and network. Record account restrictions and current Apple behavior; redact phone numbers, codes, passwords and session values. |
| On-device pairing | On iOS 27+, probe `10.7.0.1:49152` with LocalDevVPN connected; allow Local Network, start native pairing, approve in Settings → Privacy & Security → Developer Mode, verify PIN on the Lock Screen/Dynamic Island and confirm the pairing record has complete file protection | Developer Mode status is not queryable/toggleable through the public API; KlyxSign only guides to Settings. A TCP probe is reachability, not proof of pairing. Do not share pairing files or PINs. |
| Paid identity signing | Import test paid identity; verify team/identity selection and signing result | Not equivalent to verifying the publisher of arbitrary downloaded source content. |
| Profile compatibility | Expired profile, wrong team, wildcard and explicit app ID, missing entitlement, extension profile | Current sign flow does not provide a full profile selection/compatibility matrix. Record unsupported cases rather than inferring success. |
| IPA import | Files picker, AirDrop/Files URLs, security-scoped access, duplicate filename, low storage, cancellation | Test a valid IPA and malformed/truncated archive; hostile-archive tests must run only in a disposable environment. |
| IPA inspection | Bundle metadata, extensions, embedded profile, minimum OS, malformed plist, FairPlay/cryptid diagnostic | Confirm displayed facts match independent inspection; no universal IPA support claim. |
| Signing | Valid fixture, wrong certificate, missing engine material, duplicate concurrent request, large IPA, output integrity and retry | Verify failed outputs are absent or clearly quarantined. The routed IPA works on a private copy; sandbox in-place signing is a separate path. |
| Installation | SpringBoard install, install failure/recovery and app launch; container routing of extension-free fixture | Record the iphoneos linker map and package hash. Simulator stubs are not a valid test. Distinguish install-service completion, OTA prompt, actual installed ID and first launch. |
| Installed-app inventory | Verify only what the OS/API actually exposes to this app | iOS sandbox does not provide universal inventory/removal APIs. Do not infer complete device inventory. |
| Application updates | Installed version vs source release; downgrade prevention; changed bundle ID; duplicate sources | Source cache and offline LKG workflows are not a complete first-party subsystem. |
| Refresh and expiry | Near-expiry and expired profile behavior; manual refresh; launch behavior after profile expiry | `BGAppRefreshTask` is opportunistic; record observed execution only, never infer a guaranteed schedule. Cannot renew KlyxSign itself. |
| Background behavior | App suspension, force quit, Low Power Mode, background refresh disabled, network loss | Compare actual OS delivery with recorded task state; no exact execution-time guarantee. |
| Notifications | Permission denied/granted, expiry/update notification, tap routing | Verify permission transparency and behavior after notification authorization changes. |
| Guest runtime | Known compatible app, unsupported binary, extension app, safe-mode launch failure, later crash | The guest runtime and its entitlements are device/OS dependent. Later guest crashes may not be observable by host. |
| Customization | Toggle tweaks, incompatible tweak, safe-mode disable/re-enable, restore config | Current support is inherited toggle/injection behavior, not a verified compatibility/conflict service. |
| LAN transfer | Host/token flow, random token, wrong token, oversized request, stalled client, duplicate name, network change, session stop | HTTP is cleartext. Test only on trusted LAN. Current implementation buffers up to 256 MiB and handles one request at a time. |
| Backup | Correct/wrong password, tampering, truncated archive, large backup, interrupted export | Verify ciphertext integrity and that no secret is written to logs/temp locations unexpectedly. |
| Restore | Preview/report, selective supported keys, unknown fields, malformed and older-version archive | Confirm skipped items are explicit; no claim that private identities are restored unless separately proven. |
| Recovery | Kill app during sign/import/transfer/restore; low storage; relaunch; inspect Settings → Device installation → Delivery recovery; manually record installed/not installed | Device-delivery attempts persist a non-secret hash/status and support explicit human reconciliation. Progress, auto-retry, OS inventory and recovery for sign/import/transfer/restore are not implemented. |

## Evidence record template

```text
Date/time (UTC):
KlyxSign commit:
Build configuration / feature flags:
Device model:
iOS version and build:
Network / power / permissions:
Identity class (no secret values):
Fixture identifier and SHA-256:
Steps:
Expected result:
Observed result:
Logs / diagnostic IDs (redacted):
Pass / fail / blocked:
Known caveats:
Tester:
```
