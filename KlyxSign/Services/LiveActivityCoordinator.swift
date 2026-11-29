//
//  LiveActivityCoordinator.swift
//  KlyxSign
//
//  Thin wrapper over ActivityKit. `DependencyContainer.report(job:progress:)` calls this,
//  so no view or service talks to ActivityKit directly.
//
//  Guarding: ActivityKit's live-activity APIs are iOS 16.2+ (ActivityContent),
//  and starting an activity while the app is in the background throws. The type
//  surface cannot be back-deployed, so the class carries the availability and
//  callers gate with `#available(iOS 16.2, *)`.
//

import ActivityKit
import Foundation
import UIKit

@MainActor
@available(iOS 16.2, *)
final class LiveActivityCoordinator {

    static let shared = LiveActivityCoordinator()

    private var activity: Activity<KlyxJobAttributes>?
    private var lastPublish: Date = .distantPast

    private init() {}

    /// True when the device can show a Live Activity at all.
    static var isSupported: Bool {
        if #available(iOS 16.1, *) {
            return ActivityAuthorizationInfo().areActivitiesEnabled
        }
        return false
    }

    func begin(kind: KlyxJobKind, subject: String, status: String) {
        guard #available(iOS 16.1, *) else { return }
        guard Self.isSupported else { return }
        guard UIApplication.shared.applicationState == .active else { return }

        endImmediately()
        lastPublish = .distantPast
        let attributes = KlyxJobAttributes(jobID: UUID().uuidString, kind: kind)
        let state = KlyxJobAttributes.ContentState(subject: subject, progress: 0, status: status)
        do {
            activity = try Activity.request(attributes: attributes,
                                            content: .init(state: state, staleDate: nil))
        } catch {
            // An activity failing to start must never break the job it was describing.
            NSLog("[KlyxSign] Live Activity not started: %@", error.localizedDescription)
        }
    }

    /// Starts the KlyxSign-owned pairing activity before the system approval sheet opens.
    func beginPairing() {
        begin(kind: .pairing, subject: "This iPhone", status: "Waiting for system approval")
    }

    /// Publishes only a validated six-digit code; malformed values never reach ActivityKit.
    func updatePairingCode(_ code: String) {
        guard code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }),
              let activity, activity.attributes.kind == .pairing else { return }
        var state = activity.content.state
        state.pairingCode = code
        state.status = "Enter this code in the system pairing prompt"
        Task { await activity.update(.init(state: state, staleDate: nil)) }
    }

    func endPairing(status: String, succeeded: Bool = false) {
        guard let activity, activity.attributes.kind == .pairing else { return }
        var state = activity.content.state
        state.status = status
        state.progress = succeeded ? 1 : nil
        state.pairingCode = nil
        Task {
            await activity.end(.init(state: state, staleDate: nil), dismissalPolicy: .default)
        }
        self.activity = nil
    }

    /// Throttled: the engine can report progress far more often than a Lock Screen needs.
    func publish(progress: Double, status: String) {
        guard #available(iOS 16.1, *) else { return }
        guard let activity else { return }
        guard Date().timeIntervalSince(lastPublish) > 0.5 else { return }
        lastPublish = Date()

        var state = activity.content.state
        state.progress = max(0, min(1, progress))
        if !status.isEmpty { state.status = status }
        Task {
            await activity.update(.init(state: state, staleDate: nil))
        }
    }

    func finish(status: String) {
        guard #available(iOS 16.1, *) else { return }
        guard let activity else { return }
        var state = activity.content.state
        state.progress = 1
        state.status = status
        state.pairingCode = nil
        Task {
            await activity.end(.init(state: state, staleDate: nil), dismissalPolicy: .default)
        }
        self.activity = nil
    }

    private func endImmediately() {
        guard #available(iOS 16.1, *) else { return }
        if let activity {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        activity = nil
    }
}
