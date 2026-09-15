# Security notes

## Signing certificates (`.p12`) — stored, not sealed

Imported identities have a UUID directory containing the P12 and associated profile; the password is stored via Keychain. Apple-account enrollment uses a tagged key, DER leaf, account/session records and Keychain values. **The legacy guest-signing mirror still places imported P12 bytes and password together in app-group defaults.** Apple-account mirroring uses DER + lookup tag, not an exported private key. These are different representations, with different consequences if the group is readable. Host routed IPA signing now uses the selected identity directly; that does not remove the mirror used by sandbox code. Avoid production credentials while the migration and device-protection checks remain open; see the [device-validation checklist](device-validation.md).

## Backups and pairing

The `.klyxbackup` metadata format uses a 46-byte authenticated header, random salt/nonce, PBKDF2-HMAC-SHA256 (writer: 310,000 rounds), AES-GCM. The passphrase and derived key are not persisted by the vault; a lost passphrase is not recoverable. It contains source records, tweak names and certificate **metadata**, not P12s, passwords, Apple sessions, guest data or private keys. The reader bounds size/KDF work, checks schema and verifies authentication before attempting a restore. A source re-fetch may still fail; check the restore report.

The RPPairing record (`rp_pairing_file.plist`) is a **separate sensitive file** in app support. A record on disk does not establish trust/reachability of the connected device. Don't put records, raw device identifiers, profile bytes, key tags, sessions or certificate material in URLs, issue reports, backup metadata or transfer logs.

## LAN and external services

Start the HTTP upload listener on a trusted network only. Get the token-bearing URL from Settings. The anonymous root does not serve the token. An IPA/TIPA is stored for inspection; there is no inbox listing, download, delete or credential endpoint. The minimal HTTP/1.1 parser rejects duplicate headers, transfer-encoding, implicit POST bodies, and ambiguous/trailing body framing; uploads and headers are bounded and stalled requests expire. Host checks, random session token, one connection, size caps and a deadline **are not TLS**. A LAN observer can see file bytes and the bearer token. Stop the session when finished. The app requests shutdown on background entry; validate this and memory pressure with actual peers/devices.

`NSAllowsArbitraryLoads` is enabled. The shared source/download URL policy accepts only absolute HTTP(S) URLs without user-info credentials or fragments (and bounds URL length); it does not block private/LAN hosts, authenticate source ownership, or verify a publisher. A permitted origin, parseable source or successful HTTPS fetch is not a trusted publisher or an authenticated IPA. Treat remote files as untrusted. Anisette, developer-account requests, OCSP, manifest hosting and user-added catalogs are separate network boundaries. Review the configured services before use; a third-party manifest endpoint can see install metadata. Never transmit credentials through the LAN uploader.

## What verification means

App entitlements must be granted by the actual signing profile. A compiled capability, `.entitlements` file, unlocked key, parsed profile or successful OTA prompt is not a grant or installation receipt. iOS may **reject** an incompatible app. Fixture signature verification tests cryptographic consistency for owned test code, not Apple trust or authorization to use other people's apps. No bypass is part of the supported workflow. See [device validation](device-validation.md) before making installation or isolation claims.
