# Changelog

Every release is generated from the Conventional Commits merged into `main`, newest
first. Entries are grouped by type; the version headings follow [Semantic
Versioning](https://semver.org) and match the `vX.Y.Z` tags in Releases.

## Unreleased — pre-v1.0.0

### Features
* **identity:** Establish the KlyxSign identity — `com.klyxsign.app`, AGPL-3.0, designed and engineered by Rayn Mahbub
* **app:** Unified 6-section searchable settings — Guest Certificate Mirror, IPA & Signing Rules (Smart Route / strip seeds / Safe Mode Guard / post-install cleanup), Appearance & Experience (7 themes, 8 accents, launch tab, tab order, icon-only tab bar)
* **app:** Four-tab workspace (Discover, Containers, Sources, Settings) with persisted launch tab and order; legacy `klyxsign://tab/library` and `tab/certificates` aliases; Home Screen signed apps live in Containers with an expiry ring; Library and Certificates tabs collapsed
* **discover:** Per-app skip/pin update rules (skipped apps leave Discover and update suggestions; pinned apps sort first); pin badge on unified cards
* **sources:** Sources tab — zero-config LAN uploader card with PIN + QR, saved-copy (archived feed) badges, per-source health, update rules list
* **signing:** OneView pipeline — interactive Inspect → Sign → Deliver → Verify stepper, monospaced engine log console, handoff / failure recovery cards, persistent mini-player above the tab bar
* **privacy:** Pre-flight Privacy Nutrition Label derived from Info.plist usage strings, UIBackgroundModes and entitlements, shown before signing
* **clipboard:** Change-count-gated clipboard auto-detect (IPA URL, itms-services link, repo feed, github: shorthand) with a one-tap floating banner
* **appearance:** Game Mode holds the idle timer during jobs; Streamer mode redacts paths in shared logs; Live Activities preference gates the Lock Screen mirror
* **design:** KlyxStatusPill, KlyxExpiryRing, KlyxStageStepper, KlyxGlassContainer/klyxGlass with a full iOS 16 fallback ladder (reduce-transparency aware), KlyxThemeBackground, FlowLayout

### Fixes
* **app:** Replace iOS 17-only `Animation.snappy` with `.easeInOut(duration: 0.25)` at the 16.0 deployment floor
* **lint:** Repair four SwiftLint violations (OCSP large tuple → Fixture struct, orphaned doc comment, superfluous disable, bridged NSNumber cast)
* **settings:** Consolidate signer preferences into `KlyxSign/Features/Settings/SigningPreferencesView.swift` alongside unified host settings
* **platform:** Declare Live Activity support in the host Info.plist
* **release:** Add the root licence and pin the published minimum OS
* **app:** Share one guest walker and correct two imported signatures
* **brand:** Full-bleed app icon

### Refactoring
* **design:** Fold the safe-mode banner into InlineBanner and use the colour tokens
* **app:** Enforce the port boundary and add the platform extension

### Build
* Add the KlyxSign host layer, XcodeGen project, CI and Pages portal

### Docs
* **readme:** Add compact full-feature README and quick-start guide

### Chores
* **assets:** Add animated hero preview GIF for README
