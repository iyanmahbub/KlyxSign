# Security notes

KlyxSign signs and installs iOS apps on the device it runs on. That means it holds
signing keys and talks to the system install machinery. This page is the honest
summary of where trust lives, what is protected, and what is not. Nothing here is a
claim of audit; it is a map.

## Signing certificates (`.p12`) — stored, not sealed

Imported `.p12` certificates and their passwords are mirrored into the app-group
`UserDefaults` suite under the engine's `LCCertificateData` /
`LCCertificatePassword` keys (the LiveContainer / KlyxIdev contract). Apple ID
certificates use a DER certificate and a Keychain key tag in that suite; the private
key itself stays in Keychain. These mirrored `.p12` bytes and passwords are **not**
encrypted at rest by KlyxSign. The sandbox shim can still read legacy values from
standard defaults, but new syncs do not write secret material there and clear stale
legacy copies.

This is deliberate, not an oversight: the signing engine reads the credentials from
that contract, and a Keychain-only path would mean KlyxSign alone could hold keys the
engine cannot reach. The practical consequence: anything that can read the app's
`UserDefaults` (device unlock + app container access) can read the certificate and
its password. If that is not acceptable for your threat model, do not import
production certificates into KlyxSign.

The same contract applies to the pairing file (`pairing.rppairing`) the no-computer
install route uses.

## Backups are different

The encrypted backup (`Settings → Backup`) derives its key from the password with
PBKDF2 (150,000 iterations) and seals the payload with AES-GCM. The certificate
passwords travel inside that sealed payload, so an exported `.klyxbackup` is
protected by your backup password — unlike the live `UserDefaults` state described
above.

## Network: the LAN server is open by design

`LocalTransferService` serves the transfer page over plain HTTP on the device's LAN
address. Anyone on the same network who reaches the endpoint can upload and delete
files in the shared inbox. The host header check and the filename sanitiser are
hardening against drive-by requests, not an access-control system. The tab shows the
address and can stop the server; do not run it on networks you do not trust.

## Network: App Transport Security is wide open

`NSAllowsArbitraryLoads` is set in `Config/Info.plist`, alone and deliberately (the
fine-grained keys would disable it entirely — the plist comment explains why none
may sit beside it). KlyxSign's core job is pulling `.ipa` files from arbitrary
user-supplied URLs, including plain HTTP sources on local networks, and the key
cannot be scoped per-host. Treat every download as untrusted input.

## What the system still enforces

- Signed apps install through the public open-URL route. Any entitlement the app
  does not hold is silently stripped by the system at install time.
- The in-process Containers sandbox rides the iOS 26.2+ MACA
  (`OnDemandResources` / `com.apple.private.app-sandbox`) entitlement. Apple has
  not said whether that entitlement is permanent; if it is removed in a later OS
  build, Containers apps stop launching (nothing is damaged — the files stay).
- No certificate is validated against a CA anywhere: a self-signed certificate
  signs just as well as an Apple-issued one. The system checks entitlements, not
  provenance.
