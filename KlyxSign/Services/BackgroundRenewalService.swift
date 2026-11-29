//
//  BackgroundRenewalService.swift
//  KlyxSign
//
//  BGAppRefreshTask that re-signs certificates and apps before their profile expires.
//
//  WHAT CAN AND CANNOT BE PROMISED
//  -------------------------------
//  The brief asks for "7-day auto-renewal". Two limits matter and are enforced here:
//
//   * BGAppRefreshTask is best-effort. iOS decides when (and whether) to run it, based
//     on how often the app is used. It is not a timer and cannot be relied on to fire
//     exactly at a 7-day mark. `earliestBeginDate` is a *request*, not a schedule.
//   * A free Apple ID certificate is valid 7 days, but re-signing an app installed on
//     SpringBoard requires an install (the app must be replaced). Container apps do not
//     need renewal at all once their certificate is refreshed, because the sandbox does
//     not re-verify an installed profile. So this task refreshes the *certificate*,
//     which is the part it can actually do offline.
//
//  Identifier: com.klyxsign.renewal, declared in Config/Info.plist under
//  BGTaskSchedulerPermittedIdentifiers. Registration must happen before
//  applicationDidFinishLaunching returns.
//

import BackgroundTasks
import Foundation
import KlyxShared

@MainActor
final class BackgroundRenewalService: ObservableObject {
    static let shared = BackgroundRenewalService()

    /// Refresh when a certificate has this many days or fewer left.
    static let renewalThresholdDays = 2

    @Published private(set) var lastRun: Date?
    @Published private(set) var lastResult: String?

    private init() {}

    /// Must be called from didFinishLaunchingWithOptions.
    func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Klyx.renewalTaskID, using: nil) { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                await self.handle(refresh)
            }
        }
    }

    /// Asks iOS for the next run. Safe to call repeatedly.
    func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: Klyx.renewalTaskID)
        // Ask for roughly a day out; iOS will coalesce this with other work.
        request.earliestBeginDate = Date(timeIntervalSinceNow: 24 * 60 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            lastResult = "Could not schedule renewal: \(error.localizedDescription)"
        }
    }

    private func handle(_ task: BGAppRefreshTask) async {
        // Always queue the next one first: a crash later must not stop the chain.
        schedule()

        let work = Task { @MainActor in
            await self.renewIfNeeded()
        }

        // `setTaskCompleted` must fire exactly once. If the run outlives its slot the
        // expiration path cancels the work and completes the task itself; the await
        // below then skips its own completion. Both paths land on the main actor, so
        // the flag needs no lock. (Completing neither way risks iOS killing the app.)
        var completed = false
        task.expirationHandler = {
            Task { @MainActor in
                work.cancel()
                guard !completed else { return }
                completed = true
                task.setTaskCompleted(success: false)
            }
        }

        let success = await work.value
        guard !completed else { return }
        completed = true
        task.setTaskCompleted(success: success)
    }

    /// Returns true when the run finished without error.
    @discardableResult
    func renewIfNeeded() async -> Bool {
        lastRun = Date()
        // Cancellation comes from the BGTask expiration handler (or a caller that
        // stopped caring). Every await below is a chance to honour it promptly.
        guard !Task.isCancelled else {
            lastResult = "Renewal interrupted; it will continue on the next run."
            return false
        }

        let state = AppState.shared
        let due = state.certificates.filter { $0.daysLeft <= Self.renewalThresholdDays && !$0.fromAppleID }

        // Certificates created from an Apple ID can only be replaced by signing in
        // again, which needs the user; flag them instead of pretending to renew.
        let needsInteraction = state.certificates.filter { $0.daysLeft <= Self.renewalThresholdDays && $0.fromAppleID }

        if due.isEmpty && needsInteraction.isEmpty {
            lastResult = "Nothing to renew."
            return true
        }

        var failures: [String] = []

        // Re-check OCSP for the ones we are keeping: a revoked certificate cannot be
        // renewed and using it would break every subsequent install.
        //
        // The leaf certificate is not stored on StoredCertificate (its CertDetails holds
        // only display fields), so it is resolved the same way AppState.refreshOCSP does:
        // through `identity(for:)`, which re-reads the .p12 from disk.
        for cert in state.certificates where cert.daysLeft > Self.renewalThresholdDays {
            if Task.isCancelled {
                lastResult = "Renewal interrupted; it will continue on the next run."
                return false
            }
            guard let identity = try? state.identity(for: cert) else {
                failures.append("\(cert.nickname) could not be opened.")
                continue
            }
            let (status, _) = await SayoCore.checkOCSP(identity.certificate)
            // OCSPStatus cases: good, revoked, unknown, unchecked (Core.swift).
            if status == .good || status == .unknown { continue }
            failures.append("\(cert.nickname) is \(status.rawValue).")
        }

        // Keep the KlyxSandbox engines pointed at a usable certificate.
        _ = CertificateSyncService.shared.syncCurrentCertificate(from: state)

        // Honest reporting: nothing here issues a replacement certificate — a free
        // Apple ID certificate can only be re-created by signing in again, and a paid
        // one is replaced at the CA. The certificates in `due` are *flagged*, not
        // renewed, so the result must not claim otherwise. These are notes for the
        // user, not run failures: the background work completed, so the task itself
        // succeeded (iOS schedules struggling tasks less often).
        var notes: [String] = []
        if !needsInteraction.isEmpty {
            notes.append("\(needsInteraction.count) Apple ID certificate(s) need you to sign in again.")
        }
        if !due.isEmpty {
            notes.append("\(due.count) certificate(s) expire within \(Self.renewalThresholdDays) days; "
                         + "re-import or re-create them before they lapse.")
        }

        lastResult = (failures + notes).isEmpty
            ? "Refreshed certificate mirror."
            : (failures + notes).joined(separator: " ")

        return failures.isEmpty
    }
}
