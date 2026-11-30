//
//  TransferPorts.swift
//  KlyxShared
//
//  Device and transfer contracts: Pairing, device delivery, LAN transfer, and delivery-recovery value types and ports.
//  Public declarations retain the source-compatible KlyxShared contract.
//

import Foundation

/// Network transport to the device / to a paired host. Implemented by
/// `DeviceTransportService` (wraps `LocalTransferService`).
public protocol DeviceTransportPort: AnyObject {
    var isRunning: Bool { get }
    var endpoint: URL? { get }
    /// Six-digit session PIN that authorises uploads and WebDAV writes. Nil while stopped.
    var sessionPIN: String? { get }
    /// WebDAV mount URL (`http://<host>:<port>/dav/`). Nil while stopped.
    var webDAVURL: URL? { get }
    /// Files received over LAN in this session, newest first.
    var receivedFiles: [LANReceivedFile] { get }
    /// Scannable QR payload for the LAN base URL. Nil while stopped or when the URL
    /// does not fit the supported QR versions.
    var lanQRCode: QRCodeMatrix? { get }
    /// Fired whenever the session state above changes, so views can re-read it.
    var onChange: (() -> Void)? { get set }
    func start() async throws
    func stop()
    /// Files dropped by the browser arrive here; the shell routes them.
    func setIncomingHandler(_ handler: @escaping (URL) -> Void)
    /// Fetches an IPA into app-owned staging. A feed checksum, when supplied, is
    /// verified before the file becomes visible to the import router.
    func downloadIPA(from remote: URL, expectedSHA256: String?) async throws -> URL
}

public extension DeviceTransportPort {
    func downloadIPA(from remote: URL) async throws -> URL {
        try await downloadIPA(from: remote, expectedSHA256: nil)
    }
}

/// Reachability result for LocalDevVPN's RPPairing endpoint. This is a TCP probe,
/// not proof that a particular device is paired or that an install will succeed.
public struct DeviceTunnelProbeResult: Equatable, Sendable {
    public var isReachable: Bool
    public var endpoint: String
    public var detail: String
    public var checkedAt: Date

    public static func connected(endpoint: String, checkedAt: Date = Date()) -> Self {
        Self(isReachable: true, endpoint: endpoint, detail: "Tunnel endpoint accepted a TCP connection.", checkedAt: checkedAt)
    }

    public static func unreachable(endpoint: String, reason: String, checkedAt: Date = Date()) -> Self {
        Self(isReachable: false, endpoint: endpoint, detail: reason, checkedAt: checkedAt)
    }

    public init(isReachable: Bool,
                endpoint: String,
                detail: String,
                checkedAt: Date) {
        self.isReachable = isReachable
        self.endpoint = endpoint
        self.detail = detail
        self.checkedAt = checkedAt
    }
}

public enum DeviceTunnelStatus: Equatable, Sendable {
    case unchecked
    case checking
    case connected
    case unavailable
}

public enum DevicePairingStatus: Equatable, Sendable {
    case notPaired
    case starting
    case waitingForConfirmation
    case codeAvailable
    case paired
    case unsupported
    case failed(String)
}

public enum DeveloperModeReadiness: Equatable, Sendable {
    case unverified
    case manualActionRequired
    /// Pairing completed through Apple's on-device flow, which requires Developer Mode.
    case confirmedByPairing
}

public enum DevicePairingEvent: Equatable, Sendable {
    case tunnelCheckStarted
    case tunnelCheckCompleted(DeviceTunnelProbeResult)
    case pairingStarted
    case pairingCodeReceived(String)
    case pairingCompleted
    case pairingFailed(String)
    case pairingCancelled
    case pairingUnsupported
}

public struct DevicePairingSnapshot: Equatable, Sendable {
    public var tunnelStatus: DeviceTunnelStatus = .unchecked
    public var pairingStatus: DevicePairingStatus = .notPaired
    public var developerMode: DeveloperModeReadiness = .unverified
    public var pairingCode: String?
    public var tunnelEndpoint: String?
    public var detail: String?

    public mutating func apply(_ event: DevicePairingEvent) {
        switch event {
        case .tunnelCheckStarted:
            tunnelStatus = .checking
            detail = nil
        case .tunnelCheckCompleted(let result):
            tunnelStatus = result.isReachable ? .connected : .unavailable
            tunnelEndpoint = result.endpoint
            detail = result.detail
        case .pairingStarted:
            pairingStatus = .waitingForConfirmation
            developerMode = .manualActionRequired
            pairingCode = nil
            detail = "Open Settings and complete the on-device pairing prompt."
        case .pairingCodeReceived(let code):
            pairingStatus = .codeAvailable
            pairingCode = code
            detail = "Enter this code in the system pairing prompt."
        case .pairingCompleted:
            pairingStatus = .paired
            developerMode = .confirmedByPairing
            pairingCode = nil
            detail = "Pairing completed."
        case .pairingFailed(let reason):
            pairingStatus = .failed(reason)
            pairingCode = nil
            detail = reason
        case .pairingCancelled:
            pairingStatus = .notPaired
            pairingCode = nil
            developerMode = .unverified
            detail = "Pairing was cancelled."
        case .pairingUnsupported:
            pairingStatus = .unsupported
            pairingCode = nil
            detail = "On-device pairing requires iOS 27 or later."
        }
    }

    public init(tunnelStatus: DeviceTunnelStatus = .unchecked,
                pairingStatus: DevicePairingStatus = .notPaired,
                developerMode: DeveloperModeReadiness = .unverified,
                pairingCode: String? = nil,
                tunnelEndpoint: String? = nil,
                detail: String? = nil) {
        self.tunnelStatus = tunnelStatus
        self.pairingStatus = pairingStatus
        self.developerMode = developerMode
        self.pairingCode = pairingCode
        self.tunnelEndpoint = tunnelEndpoint
        self.detail = detail
    }
}

public enum DevicePairingError: LocalizedError, Equatable, Sendable {
    case unsupportedOS
    case tunnelUnavailable(endpoint: String, reason: String)
    case alreadyPaired
    case pairingAlreadyRunning
    case invalidPairingCode
    case secureStorageFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "On-device pairing requires iOS 27 or later."
        case .tunnelUnavailable(let endpoint, let reason):
            return "LocalDevVPN is not reachable at \(endpoint). Connect the tunnel and retry. \(reason)"
        case .alreadyPaired:
            return "This iPhone already has a pairing record."
        case .pairingAlreadyRunning:
            return "On-device pairing is already running."
        case .invalidPairingCode:
            return "The system returned an unexpected pairing code. Pairing was not shown in the Live Activity."
        case .secureStorageFailed(let reason):
            return "The pairing record was created but could not be secured: \(reason)"
        }
    }
}

/// Native device setup and pairing orchestration. UI receives immutable snapshots and
/// never imports Network, UIKit, Security, or any engine symbol.
@MainActor
public protocol DevicePairingPort: AnyObject {
    var snapshot: DevicePairingSnapshot { get }
    var onSnapshotChange: (@MainActor (DevicePairingSnapshot) -> Void)? { get set }
    func refresh() async
    func probeTunnel() async -> DeviceTunnelProbeResult
    func probeTunnel(address: String) async -> DeviceTunnelProbeResult
    func beginPairing() async throws
    func cancelPairing()
    /// Opens KlyxSign's app settings page, useful for Local Network permission recovery.
    func openKlyxSignSettings()
    /// Requests the system Developer Mode settings page when the OS supports that URL.
    func openDeveloperModeSettings()
}

/// Delivery of a signed IPA to the paired device, distinct from LAN transfer.
/// Routing, user confirmation and signing happen before this boundary.
public protocol DeviceInstallPort: AnyObject {
    /// Build capability only; a real handshake is required before uploading.
    var isTunnelAvailable: Bool { get }
    var isPaired: Bool { get }
    func install(signedIPA: URL, progress: @escaping (Int, String) -> Void) async throws
}

public enum DeliveryAttemptChannel: String, Hashable, Sendable {
    case pairedDevice
    case overTheAir

    public var title: String {
        self == .pairedDevice ? "Paired device" : "iOS install prompt"
    }
}

public enum DeliveryAttemptStatus: String, Hashable, Sendable {
    case preparing
    case devicePending
    case awaitingUserConfirmation
    case transportReported
    case outcomeUnknown

    public var title: String {
        switch self {
        case .preparing: return "Preparing delivery"
        case .devicePending: return "Device result pending"
        case .awaitingUserConfirmation: return "iOS confirmation required"
        case .transportReported: return "Transport completed; verify device"
        case .outcomeUnknown: return "Delivery outcome unknown"
        }
    }
}

public struct DeliveryAttemptSummary: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var createdAt: Date
    public var bundleID: String
    public var version: String
    public var ipaSHA256: String
    public var channel: DeliveryAttemptChannel
    public var status: DeliveryAttemptStatus

    public init(id: UUID,
                createdAt: Date,
                bundleID: String,
                version: String,
                ipaSHA256: String,
                channel: DeliveryAttemptChannel,
                status: DeliveryAttemptStatus) {
        self.id = id
        self.createdAt = createdAt
        self.bundleID = bundleID
        self.version = version
        self.ipaSHA256 = ipaSHA256
        self.channel = channel
        self.status = status
    }
}

/// Lets the UI inspect uncertain device-delivery attempts and record an explicit
/// human check. This never claims to query the operating system's app inventory.
public protocol DeliveryRecoveryPort: AnyObject {
    func unresolvedAttempts() throws -> [DeliveryAttemptSummary]
    func recordDeviceCheck(installed: Bool, attemptID: UUID) throws
}

/// Which transport a signed IPA is delivered over. `automatic` prefers the
/// pairing tunnel and falls back to the loopback OTA server when the tunnel is
/// unavailable or fails its pre-flight handshake.
public enum InstallTransportMode: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case automatic
    case pairingTunnel
    case loopbackOTA

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: return "Auto (Tunnel → OTA)"
        case .pairingTunnel: return "Pairing Tunnel Only"
        case .loopbackOTA: return "Local OTA Only"
        }
    }

    public var summary: String {
        switch self {
        case .automatic:
            return "Installs over the pairing tunnel when it is reachable, otherwise falls back to the loopback OTA server."
        case .pairingTunnel:
            return "Installs only over the pairing tunnel. Fails when the tunnel or pairing record is unavailable."
        case .loopbackOTA:
            return "Serves the signed IPA from the loopback OTA server and opens the iOS install prompt."
        }
    }
}

/// One delivery progress sample. `fraction` is clamped to 0...1; `stage` is the
/// human-readable phase the sheet and Live Activity display.
public struct DeliveryProgress: Equatable, Hashable, Sendable {
    public var fraction: Double
    public var stage: String

    public init(fraction: Double, stage: String) {
        self.fraction = max(0, min(1, fraction))
        self.stage = stage
    }
}

/// Outcome of a dual-path delivery. `channel` says which transport actually carried
/// the package; `fellBackFromTunnel` is true when `automatic` mode abandoned the
/// pairing tunnel and used loopback OTA instead.
public struct DeliveryOutcome: Equatable, Hashable, Sendable {
    public var channel: DeliveryAttemptChannel
    public var message: String
    public var fellBackFromTunnel: Bool

    public init(channel: DeliveryAttemptChannel,
                message: String,
                fellBackFromTunnel: Bool) {
        self.channel = channel
        self.message = message
        self.fellBackFromTunnel = fellBackFromTunnel
    }
}

/// Smart delivery coordinator. Implemented by `AppDeliveryCoordinator`, which wraps
/// the pairing-tunnel installer (`DeviceInstallPort`) and the loopback OTA server.
public protocol AppDeliveryPort: AnyObject {
    var transportMode: InstallTransportMode { get set }
    var isOTAServerRunning: Bool { get }
    var otaManifestURL: URL? { get }
    var otaInstallURL: URL? { get }
    var onChange: (() -> Void)? { get set }
    // swiftlint:disable:next function_parameter_count
    func deliver(signedIPA: URL, bundleID: String, version: String, displayName: String, requireTunnel: Bool, progress: @escaping (DeliveryProgress) -> Void) async throws -> DeliveryOutcome
    func stopOTA()
}

/// File kinds the LAN transfer server accepts. `.other` covers anything the
/// transport filter let through without a recognised signature.
public enum LANFileKind: String, Hashable, Sendable {
    case ipa
    case deb
    case dylib
    case p12
    case mobileprovision
    case other
}

/// One file received over LAN. `sha256Hex` is the server-computed digest of the
/// stored bytes; `kind` is the transport filter's classification, not a trust claim.
public struct LANReceivedFile: Identifiable, Hashable, Sendable {
    public var id: String
    public var fileName: String
    public var sizeBytes: Int64
    public var sha256Hex: String
    public var receivedAt: Date
    public var kind: LANFileKind

    public init(id: String,
                fileName: String,
                sizeBytes: Int64,
                sha256Hex: String,
                receivedAt: Date,
                kind: LANFileKind) {
        self.id = id
        self.fileName = fileName
        self.sizeBytes = sizeBytes
        self.sha256Hex = sha256Hex
        self.receivedAt = receivedAt
        self.kind = kind
    }
}

/// QR module matrix, row-major, `true` for a dark module. Rendered by Features with
/// plain SwiftUI rectangles so no CoreImage or UIKit import is needed there.
public struct QRCodeMatrix: Equatable, Hashable, Sendable {
    public var modules: [[Bool]]
    public var version: Int

    public var size: Int { modules.count }

    public init(modules: [[Bool]],
                version: Int) {
        self.modules = modules
        self.version = version
    }
}
