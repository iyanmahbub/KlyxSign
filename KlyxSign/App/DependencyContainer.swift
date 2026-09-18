//
//  DependencyContainer.swift
//  KlyxSign
//
//  The composition root. The only place in the app that knows both the ports
//  (`Packages/KlyxShared`, `Packages/KlyxDesignSystem`) and the concrete adapters
//  (`Services/`, `Storage/`).
//
//  Rules:
//    * Features/ receives this object through the SwiftUI environment and reads
//      ports only; it never names an adapter.
//    * Nothing in KlyxShared or KlyxDesignSystem may import this file, and no port
//      implementation may be referenced from Features/.
//    * Construction is explicit and ordered here, so "who starts the background
//      services" has exactly one answer.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI
import UIKit

@MainActor
final class DependencyContainer: ObservableObject {

    static let shared = DependencyContainer()

    // Adapters. Held as protocols so a preview or a test can substitute one
    // without dragging in the engines.
    let signing: SigningEnginePort
    let containers: ContainerRuntimePort
    let transport: DeviceTransportPort
    let vault: VaultBackupPort
    let repository: RepositoryCatalogPort
    let certificates: CertificatePort
    let certificateTrust: CertificateTrustPort
    let appleAccount: AppleAccountPort
    let credentialHandoff: CredentialHandoffPort
    let library: LibraryPort
    let keptOriginals: KeptOriginalsPort
    let appRefresh: AppRefreshPort
    let documentPicker: DocumentPickerPort
    let installRouting: InstallRoutingPort
    let springBoardInstall: SpringBoardInstallPort
    let screens: ScreenFactoryPort

    /// The "look inside" lens on IPAs and provisioning profiles. Pure inspection,
    /// so previews and tests can bind their own without touching the engines.
    let lens: IPAInspecting

    /// Structured pre-flight IPA audit (Mach-O encryption, nested targets, profile compatibility).
    let ipaPreflight: IPAPreflightPort
    /// Actor-isolated creation of validated single-architecture IPA working copies.
    let ipaThinning: IPAThinningPort
    /// Checks KlyxSign's official stable and beta release feeds.
    let selfUpdate: SelfUpdatePort

    /// Configurable Anisette source selection, fallback resolution, and health probe.
    let anisetteSource: AnisetteSourcePort

    /// On-device pairing, LocalDevVPN readiness and Developer Mode guidance.
    let devicePairing: DevicePairingPort

    /// Optional paired-device installer. Build capability and live tunnel reachability
    /// are separate checks; simulator builds cannot perform device pairing.
    let deviceInstall: DeviceInstallPort?
    let deliveryRecovery: DeliveryRecoveryPort

    /// Smart dual-path delivery (pairing tunnel with loopback OTA fallback).
    let appDelivery: AppDeliveryPort

    /// Per-guest container sandbox `.klyxappbackup` export and restore.
    let guestContainers: GuestContainerPort

    /// Per-app rapid-crash detector and Safe-Mode launch coordinator for tweaked apps.
    let tweakCrashGuard: TweakCrashGuardPort

    /// Concrete, because `ContainerRuntimeService` needs the launch-bookkeeping half that
    /// the port does not expose. Features get `safeModePort` instead. Not protocol-typed
    /// like the rest: `Features/` never sees this property, and the arch checker fails
    /// the build if one ever names it.
    let safeMode: SafeModeGuard

    /// Appearance & experience preferences (themes, accents, tab bar, Game/Streamer mode).
    let appearance: AppearancePort
    /// Haptic feedback honors the user's appearance preference.
    let feedback: FeedbackPort
    /// Imported-IPA routing defaults and working-copy strip seeds.
    let signingRules: SigningRulesPort
    /// Clipboard auto-detect for IPA/itms-services/repo URLs (change-count gated).
    let clipboard: ClipboardPort
    /// Per-app skip/pin rules honored by the update check and the catalog.
    let sourceRules: SourceRulesPort

    /// OneView pipeline state, fed by the same funnel as the Live Activity.
    let pipeline: PipelineProgressPort

    /// Download/sign progress that the Live Activity mirrors.
    @Published private(set) var activeJob: KlyxJob?
    @Published private(set) var jobProgress: Double = 0

    private var didStart = false

    /// `init` is `@MainActor` because every adapter is; the two plain-`init` services
    /// below are spelled out in full rather than defaulted, so a reader can see which
    /// ones the container owns outright and which ones are process singletons.
    init(signing: SigningEnginePort? = nil,
         containers: ContainerRuntimePort? = nil,
         transport: DeviceTransportPort? = nil,
         vault: VaultBackupPort? = nil,
         repository: RepositoryCatalogPort? = nil,
         certificates: CertificatePort? = nil,
         certificateTrust: CertificateTrustPort? = nil,
         appleAccount: AppleAccountPort? = nil,
         credentialHandoff: CredentialHandoffPort? = nil,
         library: LibraryPort? = nil,
         keptOriginals: KeptOriginalsPort? = nil,
         appRefresh: AppRefreshPort? = nil,
         documentPicker: DocumentPickerPort? = nil,
         installRouting: InstallRoutingPort? = nil,
         springBoardInstall: SpringBoardInstallPort? = nil,
         screens: ScreenFactoryPort? = nil,
         lens: IPAInspecting? = nil,
         ipaPreflight: IPAPreflightPort? = nil,
         ipaThinning: IPAThinningPort? = nil,
         selfUpdate: SelfUpdatePort? = nil,
         anisetteSource: AnisetteSourcePort? = nil,
         devicePairing: DevicePairingPort? = nil,
         deviceInstall: DeviceInstallPort? = nil,
         deliveryRecovery: DeliveryRecoveryPort? = nil,
         appDelivery: AppDeliveryPort? = nil,
         guestContainers: GuestContainerPort? = nil,
         tweakCrashGuard: TweakCrashGuardPort? = nil,
         safeMode: SafeModeGuard? = nil,
         appearance: AppearancePort? = nil,
         feedback: FeedbackPort? = nil,
         signingRules: SigningRulesPort? = nil,
         clipboard: ClipboardPort? = nil,
         sourceRules: SourceRulesPort? = nil,
         pipeline: PipelineProgressPort? = nil) {

        let ux = Self.makeExperienceAdapters(appearance: appearance,
                                             feedback: feedback,
                                             signingRules: signingRules,
                                             clipboard: clipboard,
                                             sourceRules: sourceRules,
                                             pipeline: pipeline)
        self.appearance = ux.appearance
        self.feedback = ux.feedback
        self.signingRules = ux.signingRules
        self.clipboard = ux.clipboard
        self.sourceRules = ux.sourceRules
        self.pipeline = ux.pipeline
        let guardService = safeMode ?? SafeModeGuard.shared
        self.safeMode = guardService
        let resolvedCrashGuard = tweakCrashGuard ?? TweakCrashGuardService.shared
        self.tweakCrashGuard = resolvedCrashGuard
        self.guestContainers = guestContainers ?? GuestSandboxBackupService()

        let defaultOriginalsStore = KeptOriginalsStore()
        let resolvedOriginals = keptOriginals ?? defaultOriginalsStore
        self.keptOriginals = resolvedOriginals
        let concreteOriginals = (resolvedOriginals as? KeptOriginalsStore) ?? defaultOriginalsStore
        SpringBoardInstallService.shared.keptOriginals = concreteOriginals

        let resolvedTrust = certificateTrust ?? OCSPChecker()
        self.certificateTrust = resolvedTrust

        let resolvedSigning = signing ?? SigningEngineService(keptOriginals: concreteOriginals)
        self.signing = resolvedSigning
        let resolvedContainers = containers ?? Self.makeContainers(safeMode: guardService,
                                                               crashGuard: resolvedCrashGuard,
                                                               originals: concreteOriginals)
        self.containers = resolvedContainers
        self.transport = transport ?? DeviceTransportService()
        self.vault = vault ?? EncryptedVaultService()
        let resolvedRepository = repository ?? RepositoryCatalogService()
        self.repository = resolvedRepository

        let identity = Self.makeIdentityAdapters(certificates: certificates,
                                            appleAccount: appleAccount,
                                            credentialHandoff: credentialHandoff,
                                            anisetteSource: anisetteSource,
                                            trust: resolvedTrust)
        self.certificates = identity.certificates
        self.appleAccount = identity.appleAccount
        self.credentialHandoff = identity.credentialHandoff
        self.anisetteSource = identity.anisetteSource

        self.library = library ?? Self.makeLibrary(keptOriginals: concreteOriginals,
                                               trust: resolvedTrust,
                                               crashGuard: resolvedCrashGuard)
        let resolvedDocumentPicker = documentPicker ?? DocumentPickerService()
        self.documentPicker = resolvedDocumentPicker
        self.screens = screens ?? ScreenFactory(documentPicker: resolvedDocumentPicker)
        self.lens = lens ?? ProfileLensService()
        let resolvedPreflight = ipaPreflight ?? IPAPreflightService()
        self.ipaPreflight = resolvedPreflight
        self.ipaThinning = ipaThinning ?? IPAThinningService()
        self.selfUpdate = selfUpdate ?? KlyxSelfUpdateService()
        self.installRouting = installRouting ?? Self.makeInstallRouting(preflight: resolvedPreflight, rules: self.signingRules)
        self.springBoardInstall = springBoardInstall ?? SpringBoardInstallService.shared

        let resolvedDevicePairing = devicePairing ?? DevicePairingService(
            address: { AppState.shared.settings.tunnelAddress }
        )
        self.devicePairing = resolvedDevicePairing
        let resolvedDeviceInstall = deviceInstall ?? Self.makeDeviceInstall(pairing: resolvedDevicePairing)
        self.deviceInstall = resolvedDeviceInstall
        self.deliveryRecovery = deliveryRecovery ?? DeliveryRecoveryService.shared

        let resolvedDelivery = appDelivery ?? AppDeliveryCoordinator(
            device: resolvedDeviceInstall,
            ota: LoopbackOTAServer()
        )
        self.appDelivery = resolvedDelivery
        SpringBoardInstallService.shared.delivery = resolvedDelivery

        self.appRefresh = appRefresh ?? Self.makeAppRefresh(
            signing: resolvedSigning,
            originals: concreteOriginals,
            containers: resolvedContainers,
            trust: resolvedTrust,
            crashGuard: resolvedCrashGuard,
            device: resolvedDeviceInstall
        )
        bindChangeCallbacks()
    }

    /// Guest-container runtime adapter. Split out of `init` to stay under the
    /// function-body ceiling.
    private struct ExperienceAdapters {
        let appearance: AppearancePort
        let feedback: FeedbackPort
        let signingRules: SigningRulesPort
        let clipboard: ClipboardPort
        let sourceRules: SourceRulesPort
        let pipeline: PipelineProgressPort
    }

    // swiftlint:disable:next function_parameter_count
    private static func makeExperienceAdapters(appearance: AppearancePort?,
                                               feedback: FeedbackPort?,
                                               signingRules: SigningRulesPort?,
                                               clipboard: ClipboardPort?,
                                               sourceRules: SourceRulesPort?,
                                               pipeline: PipelineProgressPort?) -> ExperienceAdapters {
        let resolvedAppearance = appearance ?? AppearancePreferencesService()
        return ExperienceAdapters(
            appearance: resolvedAppearance,
            feedback: feedback ?? FeedbackService(appearance: resolvedAppearance),
            signingRules: signingRules ?? SigningRulesService(),
            clipboard: clipboard ?? ClipboardInsightService(),
            sourceRules: sourceRules ?? SourceRulesService(),
            pipeline: pipeline ?? JobPipelineCenter.shared
        )
    }

    private static func makeContainers(safeMode: SafeModeGuard,
                                       crashGuard: TweakCrashGuardPort,
                                       originals: KeptOriginalsStore) -> ContainerRuntimePort {
        ContainerRuntimeService(safeMode: safeMode,
                                crashGuard: crashGuard,
                                keptOriginals: originals)
    }

    /// Library adapter. Split out of `init` to stay under the function-body ceiling.
    private static func makeLibrary(keptOriginals: KeptOriginalsStore,
                                    trust: CertificateTrustPort,
                                    crashGuard: TweakCrashGuardPort) -> LibraryPort {
        LibraryService(keptOriginals: keptOriginals,
                       trustPort: trust,
                       crashGuard: crashGuard)
    }

    /// Install-routing adapter wired to the signing-rules port.
    private static func makeInstallRouting(preflight: IPAPreflightPort,
                                           rules: SigningRulesPort) -> InstallRoutingPort {
        SmartInstallRoutingService(preflight: preflight,
                                   rulesProvider: { rules.rules })
    }

    /// Device-install adapter over the pairing probe.
    private static func makeDeviceInstall(pairing: DevicePairingPort) -> DeviceInstallPort {
        DeviceInstallService(address: { AppState.shared.settings.tunnelAddress },
                             tunnelProbe: { address in await pairing.probeTunnel(address: address) })
    }

    /// The four identity-facing adapters, bundled to keep `init` under the
    /// function-body ceiling without exceeding the large-tuple limit.
    private struct IdentityAdapters {
        let certificates: CertificatePort
        let appleAccount: AppleAccountPort
        let credentialHandoff: CredentialHandoffPort
        let anisetteSource: AnisetteSourcePort
    }

    /// Identity-facing adapters wired together (certificates, Apple Account,
    /// Anisette). Split out of `init` to stay under the function-body ceiling.
    private static func makeIdentityAdapters(certificates: CertificatePort?,
                                             appleAccount: AppleAccountPort?,
                                             credentialHandoff: CredentialHandoffPort?,
                                             anisetteSource: AnisetteSourcePort?,
                                             trust: CertificateTrustPort) -> IdentityAdapters {
        let resolvedCertificates = certificates ?? CertificateService(trustPort: trust)
        let resolvedAppleAccount = appleAccount ?? AppleAccountEnrollmentService()
        let resolvedCredentialHandoff = credentialHandoff ?? CredentialHandoffService()
        let resolvedAnisette = anisetteSource ?? AnisetteSourceService()
        AppState.shared.appleAccountPort = resolvedAppleAccount
        AppState.shared.anisetteSourcePort = resolvedAnisette
        return IdentityAdapters(certificates: resolvedCertificates,
                                appleAccount: resolvedAppleAccount,
                                credentialHandoff: resolvedCredentialHandoff,
                                anisetteSource: resolvedAnisette)
    }

    // swiftlint:disable:next function_parameter_count
    private static func makeAppRefresh(
        signing: SigningEnginePort,
        originals: KeptOriginalsStore,
        containers: ContainerRuntimePort,
        trust: CertificateTrustPort,
        crashGuard: TweakCrashGuardPort,
        device: DeviceInstallPort
    ) -> AppRefreshPort {
        AppRefreshService(
            dependencies: AppRefreshService.Dependencies(
                signing: signing,
                keptOriginals: originals,
                containers: containers as? ContainerRuntimeService,
                trustPort: trust,
                crashGuard: crashGuard,
                deviceProvider: { device }
            )
        )
    }

    private func bindChangeCallbacks() {
        devicePairing.onSnapshotChange = { [weak self] _ in self?.objectWillChange.send() }
        certificateTrust.onChange = { [weak self] in self?.objectWillChange.send() }
        keptOriginals.onChange = { [weak self] in self?.objectWillChange.send() }
        appRefresh.onChange = { [weak self] in self?.objectWillChange.send() }
        transport.onChange = { [weak self] in self?.objectWillChange.send() }
        appDelivery.onChange = { [weak self] in self?.objectWillChange.send() }
        repository.onChange = { [weak self] in self?.objectWillChange.send() }
        guestContainers.onChange = { [weak self] in self?.objectWillChange.send() }
        tweakCrashGuard.onChange = { [weak self] in self?.objectWillChange.send() }
        appearance.onChange = { [weak self] in self?.objectWillChange.send() }
        signingRules.onChange = { [weak self] in self?.objectWillChange.send() }
        clipboard.onChange = { [weak self] in self?.objectWillChange.send() }
        sourceRules.onChange = { [weak self] in self?.objectWillChange.send() }

        if let certService = certificates as? CertificateService {
            certService.onChange = { [weak self] in self?.objectWillChange.send() }
        }
        if let engine = signing as? SigningEngineService {
            engine.onProgress = { [weak self] fraction in
                guard let self, let job = self.activeJob, fraction > 0 else { return }
                self.report(job: job, progress: fraction)
            }
        }
    }

    /// Called once from the app delegate. Kept separate from `init` so the
    /// container can be built in a preview or a test without starting listeners.
    func start() {
        guard !didStart else { return }
        didStart = true
        Installer.pairedDelivery = { [weak self] ipa, progress in
            guard let self, let device = self.deviceInstall else { throw DeviceInstallError.unavailable }
            guard let record = AppState.shared.signed.first(where: {
                AppState.shared.ipaURL($0).standardizedFileURL == ipa.standardizedFileURL
            }) else {
                throw KlyxSignError("Cannot match this signed IPA to its library record for delivery tracking.")
            }
            try await SpringBoardInstallService.shared.installPairedArtifact(
                ipa, bundleID: record.bundleID, version: record.version,
                device: device, progress: progress
            )
        }
        BackgroundRenewalService.shared.register()
        BackgroundRenewalService.shared.schedule()
        transport.setIncomingHandler { url in
            let ext = url.pathExtension.lowercased()
            guard ext == "ipa" || ext == "tipa" else { return }
            NotificationCenter.default.post(name: .klyxIPAImported, object: url)
        }
        Task { await certificates.refresh() }
    }

    /// Publishes job progress to the Live Activity and the in-app views.
    func report(job: KlyxJob?, progress: Double, subject: String = "", status: String = "") {
        let clamped = max(0, min(1, progress))
        activeJob = job
        jobProgress = clamped
        JobPipelineCenter.shared.record(job: job, progress: clamped, subject: subject, status: status)
        applyGameModeIdleTimer(active: job != nil)

        guard let job else {
            if appearance.preferences.liveActivities, #available(iOS 16.2, *) {
                LiveActivityCoordinator.shared.finish(status: status.isEmpty ? "Done" : status)
            }
            return
        }
        if #available(iOS 16.2, *), appearance.preferences.liveActivities {
            let visibleStatus = status.isEmpty ? job.title : status
            if jobProgress <= 0 {
                LiveActivityCoordinator.shared.begin(kind: Self.kind(for: job),
                                                     subject: subject,
                                                     status: visibleStatus)
            } else {
                LiveActivityCoordinator.shared.publish(progress: clamped, status: visibleStatus)
            }
        }
    }

    /// Game Mode: while a job is in flight, hold the screen awake so the user can
    /// watch an install without the phone dozing off; restore the default when idle.
    private func applyGameModeIdleTimer(active: Bool) {
        guard appearance.preferences.gameMode else {
            if UIApplication.shared.isIdleTimerDisabled { UIApplication.shared.isIdleTimerDisabled = false }
            return
        }
        UIApplication.shared.isIdleTimerDisabled = active
    }

    private static func kind(for job: KlyxJob) -> KlyxJobKind {
        switch job {
        case .download: return .download
        case .sign: return .sign
        case .install: return .install
        case .renewal: return .renewal
        case .pairing: return .pairing
        }
    }

    /// Exposed to the intents in `System/KlyxAppIntents.swift`, which must not
    /// touch an adapter directly either.
    func runRenewal() async -> RenewalReport {
        report(job: .renewal, progress: 0)
        let report = await certificates.refresh()
        self.report(job: nil, progress: 1)
        return report
    }

    func runUpdateCheck() async -> UpdateReport {
        report(job: .download, progress: 0)
        var report = await repository.checkForUpdates()
        // Skipped apps never surface as updates; the rule is applied here so the
        // Siri/Shortcuts path and the UI path agree.
        let skipped = sourceRules.skippedBundleIDs()
        if !skipped.isEmpty {
            report.updates.removeAll { skipped.contains($0.bundleID) }
        }
        let pinned = sourceRules.pinnedBundleIDs()
        if !pinned.isEmpty {
            report.updates.sort { lhs, rhs in
                let lp = pinned.contains(lhs.bundleID) ? 0 : 1
                let rp = pinned.contains(rhs.bundleID) ? 0 : 1
                return lp < rp
            }
        }
        self.report(job: nil, progress: 1)
        return report
    }
}

// MARK: - Environment plumbing

/// One environment key, so a feature takes `@EnvironmentObject var deps:
/// DependencyContainer` and reads everything through it.
extension DependencyContainer {
    /// What `Features/` sees. Deliberately the protocol, not `SafeModeGuard`: a view
    /// must not be able to call `evaluateAtStartup()` or reach the defaults suites.
    var safeModePort: SafeModePort { safeMode }

    var safeModeActive: Bool { safeMode.isActive }
}
