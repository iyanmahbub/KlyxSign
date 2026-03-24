//
//  KlyxAppIntents.swift
//  KlyxSign/System
//
//  Siri Shortcuts actions.
//
//  Both intents delegate through `DependencyContainer` and nothing else: no engine type,
//  no `AppState`, no file system. That is what makes "renew certificates nightly" safe to
//  automate — the same code path the Settings button uses, so there is no second
//  implementation that can drift.
//
//  iOS 16 is the floor (`AppIntents` and `AppShortcutsProvider` arrived there; the app
//  deploys to 16.0). `ShortcutsLink()` in Settings has the same guard.
//

import AppIntents
import Foundation

// MARK: - Refresh certificates

@available(iOS 16.0, *)
struct RefreshCertificatesIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh KlyxSign Certificates"
    static var description = IntentDescription(
        """
        Checks the certificates KlyxSign can renew on its own and re-issues the ones \
        close to expiry. Certificates created from an Apple ID need you to sign in, \
        so those are reported instead of renewed.
        """,
        categoryName: "Certificates"
    )

    /// No app launch: a nightly automation should be able to run with the phone locked.
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let report = await DependencyContainer.shared.runRenewal()
        let dialog: String
        if report.checked == 0 {
            dialog = "There are no certificates to check."
        } else if report.needsInteraction > 0 {
            dialog = "\(report.summary). \(report.needsInteraction) need you to sign in with your Apple ID."
        } else {
            dialog = report.summary
        }
        return .result(dialog: IntentDialog(stringLiteral: dialog))
    }
}

// MARK: - Check app updates

@available(iOS 16.0, *)
struct CheckAppUpdatesIntent: AppIntent {
    static var title: LocalizedStringResource = "Check KlyxSign App Updates"
    static var description = IntentDescription(
        """
        Compares the apps in your library with the versions your repositories and \
        sources currently advertise.
        """,
        categoryName: "Library"
    )

    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let report = await DependencyContainer.shared.runUpdateCheck()
        var dialog = report.summary
        if !report.updates.isEmpty {
            let names = report.updates.prefix(3).map { "\($0.name) \($0.version)" }
            dialog += " " + names.joined(separator: ", ")
            if report.updates.count > names.count {
                dialog += " and \(report.updates.count - names.count) more"
            }
            dialog += "."
        }
        return .result(dialog: IntentDialog(stringLiteral: dialog))
    }
}

// MARK: - Discovery

/// Surfaces both intents to Siri, Spotlight and the Shortcuts app without the user
/// having to add them by hand.
@available(iOS 16.0, *)
struct KlyxAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RefreshCertificatesIntent(),
            phrases: [
                "Refresh my \(.applicationName) certificates",
                "Renew certificates in \(.applicationName)"
            ],
            shortTitle: "Refresh Certificates",
            systemImageName: "checkmark.seal"
        )
        AppShortcut(
            intent: CheckAppUpdatesIntent(),
            phrases: [
                "Check for app updates in \(.applicationName)",
                "Are there updates in \(.applicationName)"
            ],
            shortTitle: "Check App Updates",
            systemImageName: "arrow.down.circle"
        )
    }
}
