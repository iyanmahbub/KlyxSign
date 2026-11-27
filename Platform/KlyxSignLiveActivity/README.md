# KlyxSignLiveActivity

A WidgetKit extension that presents KlyxSign's in-flight jobs (download, sign, install,
7-day renewal) on the Lock Screen and in the Dynamic Island.

- Bundle id: `com.klyxsign.app.liveactivity`
- Extension point: `com.apple.widgetkit-extension`
- App Group: `group.com.klyxsign.app`
- Deployment: iOS 16.1 for the activity itself (ActivityKit); the extension builds at the
  project's 15.0 floor and simply does not appear below 16.1.

## Why the attributes type lives in two targets

`KlyxJobAttributes` is **shared logic**, compiled into both the app and this extension
(the source list in `project.yml` names this one file in both targets). Apple requires the
`ActivityAttributes` declaration to be identical on both sides, and the app cannot import
the extension module — a widget extension is not an importable library. So the file is
deliberately pure: ActivityKit + Foundation, no engine type, no bundle lookup.

## What it deliberately cannot do

- It never receives certificate material, keychain data or a `.p12`. `ContentState` carries
  a subject string, an optional 0…1 progress and a status line.
- It does not read the app group. The entitlement is declared so a future revision can
  share a small job pointer without re-provisioning, but nothing is read today. Sharing
  `group.com.klyxsign.app` is also what keeps the App Group id consistent across
  `project.yml`, `Config/`, and this target — `RepositoryIntegrityTests` asserts that.
- No `NSExtensionPrincipalClass`: WidgetKit extensions are driven by `@main` on a
  `WidgetBundle`, not by a principal class.

## Starting and ending an activity

From the app, `LiveActivityCoordinator` wraps `Activity.request`/`update`/`end` and is
called by `DependencyContainer.report(job:progress:)`. Activities are only requested while
the app is foregrounded, which is the ActivityKit rule.
