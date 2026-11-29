"""Post-presentation vendor deltas for credential persistence and safe Apple enrollment.

Called by klyx-engine-patches.py; its checked, idempotent replace() helper
refuses an unexpected upstream shape rather than partly applying semantics.
"""


def apply(replace):
    changes = [
        ("AppState.swift",
         '''import UserNotifications
import Foundation
import Security''',
         '''import UserNotifications
import Foundation
import KlyxShared
import Security'''),
        ("AppleID.swift",
         '''import Foundation
import Security
import SwiftUI''',
         '''import Foundation
import KlyxShared
import Security
import SwiftUI'''),
        ("AppleIDViews.swift",
         '''import SwiftUI

// MARK: - Apple ID sign-in''',
         '''import KlyxShared
import SwiftUI

// MARK: - Apple ID sign-in'''),
        ("Services.swift",
         '''    static func set(_ value: String, for key: String) {''',
         '''    @discardableResult
    static func set(_ value: String, for key: String) -> OSStatus {'''),
        ("Services.swift",
         '''        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)''',
         '''        let fields: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let update = SecItemUpdate(q as CFDictionary, fields as CFDictionary)
        guard update == errSecItemNotFound else { return update }
        return SecItemAdd(q.merging(fields) { _, new in new } as CFDictionary, nil)
    }

    static func storeVerified(_ value: String, for key: String) throws {
        let status = set(value, for: key)
        guard status == errSecSuccess else { throw SayoError("Keychain write failed (OSStatus \\(status)). The identity was not saved.") }
        guard read(key, service: service).value == value else { throw SayoError("Keychain read-back failed. The identity was not saved.") }'''),
        ("Services.swift",
         '''        if let current = read(key, service: service) { return current }
        guard let legacy = read(key, service: legacyService) else { return nil }
        set(legacy, for: key)
        return legacy''',
         '''        let current = read(key, service: service)
        // Locked/denied is not "missing". Never replace an unreadable item.
        guard current.status == errSecItemNotFound else { return current.value }
        guard let legacy = read(key, service: legacyService).value,
              set(legacy, for: key) == errSecSuccess else { return nil }
        return read(key, service: service).value'''),
        ("Services.swift",
         '''private static func read(_ key: String, service: String) -> String?''',
         '''private static func read(_ key: String, service: String) -> (status: OSStatus, value: String?)'''),
        ("Services.swift",
         '''        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)''',
         '''        let status = SecItemCopyMatching(q as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else { return (status, nil) }
        return (status, String(data: data, encoding: .utf8))'''),
        ("AppState.swift",
         '''        if !devCerts.isEmpty && !devCerts.contains(identity.certificate) {''',
         '''        if !devCerts.contains(identity.certificate) {'''),
        ("AppState.swift",
         '''        try p12.write(to: dir.appendingPathComponent("cert.p12"))
        try profile.write(to: dir.appendingPathComponent("profile.mobileprovision"))
        Keychain.set(password, for: "p12." + id.uuidString)''',
         '''        let passwordKey = "p12." + id.uuidString
        do {
            let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            try p12.write(to: dir.appendingPathComponent("cert.p12"), options: options)
            try profile.write(to: dir.appendingPathComponent("profile.mobileprovision"), options: options)
            try Keychain.storeVerified(password, for: passwordKey)
        } catch {
            // Only this new UUID. Never replace, unselect or delete another identity.
            Keychain.delete(passwordKey)
            try? Paths.fm.removeItem(at: dir)
            throw error
        }'''),
        ("AppState.swift",
         '''              let m = try? Data(contentsOf: dir.appendingPathComponent(c.profileFile)) else { return nil }
        return (p, m, Keychain.get("p12." + c.id.uuidString) ?? "")''',
         '''              let m = try? Data(contentsOf: dir.appendingPathComponent(c.profileFile)),
              let password = Keychain.get("p12." + c.id.uuidString) else { return nil }
        return (p, m, password)'''),
        ("AppleID.swift",
         '''    static func saveSession(_ s: AppleSession, for id: UUID) {
        if let d = try? JSONEncoder().encode(s), let str = String(data: d, encoding: .utf8) {
            Keychain.set(str, for: "appleid.session." + id.uuidString)
        }
    }''',
         '''    static func saveSession(_ s: AppleSession, for id: UUID) throws {
        let data = try JSONEncoder().encode(s)
        try Keychain.storeVerified(String(decoding: data, as: UTF8.self), for: "appleid.session." + id.uuidString)
    }'''),
        ("AppleID.swift",
         '''enum SecondFactor {
    case trustedDevice
    case sms
}

final class GSAuth {''',
         '''enum SecondFactor: Equatable {
    case trustedDevice
    case sms
}

enum TwoFactorDiagnostics {
    static func isValidCode(_ code: String) -> Bool {
        let bytes = Array(code.utf8)
        return bytes.count == 6 && bytes.allSatisfy { (48...57).contains($0) }
    }

    static func invalidCodeMessage(for factor: SecondFactor) -> String {
        let channel = channelName(factor)
        return "Enter the six-digit code from the \\(channel). The code must contain digits only."
    }

    static func responseFailure(status: Int, body: Data,
                                factor: SecondFactor, action: String) -> String {
        let channel = channelName(factor)
        let explanation: String
        switch status {
        case 0:
            explanation = "Apple returned no HTTP response. Check your internet connection and try again."
        case 400:
            explanation = "Apple rejected the request or code. Request a fresh code and check that all six digits were entered."
        case 401, 403:
            explanation = factor == .trustedDevice
                ? "Apple refused the trusted-device request. Check that the device is online; choose SMS fallback if it cannot receive the prompt."
                : "Apple refused the SMS request. Check the trusted phone number on your Apple ID, or retry with a trusted device."
        case 404:
            explanation = "Apple's verification endpoint was not available. Retry later or choose the other verification channel."
        case 429:
            explanation = "Apple is rate-limiting verification attempts. Wait before requesting another code."
        case 500...599:
            explanation = "Apple's verification service is temporarily unavailable. Try again later; do not repeatedly resend codes."
        default:
            explanation = status >= 400
                ? "Apple rejected the request. Check the account's trusted devices or phone number and retry."
                : "Apple returned an unexpected response. Request a fresh code and retry."
        }
        let diagnostic = serverCode(in: body).map { " Diagnostic code: \\($0)." } ?? ""
        return "\\(action) via \\(channel) failed (HTTP \\(status)). \\(explanation)\\(diagnostic)"
    }

    static func networkFailure(factor: SecondFactor, action: String, error: Error) -> String {
        let networkError = error as NSError
        let reason: String
        switch networkError.code {
        case NSURLErrorNotConnectedToInternet:
            reason = "The device is offline. Connect to the internet and retry."
        case NSURLErrorTimedOut:
            reason = "The request timed out. Check the connection before requesting another code."
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            reason = "Apple's verification host could not be resolved. Check DNS or try again later."
        default:
            reason = "Check the internet connection and retry."
        }
        return "\\(action) via \\(channelName(factor)) could not reach Apple (\\(networkError.domain) \\(networkError.code)). \\(reason)"
    }

    static func appleFailure(_ message: String, factor: SecondFactor, action: String) -> String {
        let retry = factor == .trustedDevice
            ? "Request a fresh trusted-device code or switch to SMS."
            : "Request a fresh SMS code or switch to a trusted device."
        return "\\(action) via \\(channelName(factor)) was rejected: \\(message). \\(retry)"
    }

    static func payloadFailure(_ body: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        let response = (root["Response"] as? [String: Any]) ?? root
        let errorObject = response["error"]
        let hasError = (response["hasError"] as? Bool) == true ||
            (response["success"] as? Bool) == false ||
            (errorObject != nil && !(errorObject is NSNull))
        guard hasError else { return nil }
        if let code = serverCode(in: body) { return "Apple reported verification error \\(code)." }
        return "Apple reported a verification error without a diagnostic code."
    }

    private static func channelName(_ factor: SecondFactor) -> String {
        switch factor {
        case .trustedDevice: return "trusted device"
        case .sms: return "SMS"
        }
    }

    private static func serverCode(in body: Data) -> String? {
        let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let plist = try? PropertyListSerialization.propertyList(from: GSAuth.plistBody(body), format: nil) as? [String: Any]
        guard let root = json ?? plist else { return nil }
        let response = (root["Response"] as? [String: Any]) ?? root
        let status = (response["Status"] as? [String: Any]) ?? response
        let error = status["error"] as? [String: Any] ?? response["error"] as? [String: Any]
        for value in [status["ec"], status["code"], status["errorCode"], error?["code"], error?["errorCode"]] {
            if let number = value as? NSNumber { return number.stringValue }
            if let text = value as? String,
               !text.isEmpty, text.count <= 40,
               text.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-").contains($0) }) {
                return text
            }
        }
        return nil
    }
}

final class GSAuth {'''),
        ("AppleID.swift",
         '''    func requestCode(_ r: LoginResult, kind: SecondFactor) async throws {
        switch kind {
        case .trustedDevice:
            // Apple answers with an HTML page here; only the status matters.
            let (status, _) = try await AppleHTTP.send(authRequest(try anisette.url("trustedDeviceSecondaryAuth"), method: "GET", r: r))
            if status >= 400 { throw SayoError(L("Apple could not send the code to your devices") + " (HTTP \\(status))") }
        case .sms:
            _ = try await AppleHTTP.send(authRequest(URL(string: "https://gsa.apple.com/auth")!, method: "GET", r: r, json: true))
            var req = try await authRequest(URL(string: "https://gsa.apple.com/auth/verify/phone")!, method: "PUT", r: r, json: true)
            req.httpBody = try JSONSerialization.data(withJSONObject: ["phoneNumber": ["id": 1], "mode": "sms"])
            let (status, _) = try await AppleHTTP.send(req)
            if status >= 400 { throw SayoError(L("Apple could not send the SMS code") + " (HTTP \\(status))") }
        }
    }

    func submitCode(_ code: String, r: LoginResult, kind: SecondFactor) async throws {
        switch kind {
        case .trustedDevice:
            var req = try await authRequest(try anisette.url("validateCode"), method: "GET", r: r)
            req.setValue(code, forHTTPHeaderField: "security-code")
            let (status, data) = try await AppleHTTP.send(req)
            if let p = try? AppleHTTP.parse(data, status: status, where: "two-factor"),
               let err = grandSlamError((p["Status"] as? [String: Any]) ?? p) {
                throw err
            }
            if status >= 400 { throw SayoError(L("Wrong code") + " (HTTP \\(status))") }
        case .sms:
            var req = try await authRequest(URL(string: "https://gsa.apple.com/auth/verify/phone/securitycode")!, method: "POST", r: r, json: true)
            req.httpBody = try JSONSerialization.data(withJSONObject: ["phoneNumber": ["id": 1], "securityCode": ["code": code], "mode": "sms"])
            let (status, _) = try await AppleHTTP.send(req)
            if status >= 400 { throw SayoError(L("Wrong code") + " (HTTP \\(status))") }
        }
    }''',
         '''    private func twoFactorTransport(_ request: URLRequest,
                                    factor: SecondFactor,
                                    action: String) async throws -> (Int, Data) {
        do {
            return try await AppleHTTP.send(request)
        } catch {
            throw SayoError(TwoFactorDiagnostics.networkFailure(factor: factor, action: action, error: error))
        }
    }

    private func evaluateTwoFactor(status: Int, data: Data,
                                   factor: SecondFactor, action: String) throws {
        guard (200..<300).contains(status) else {
            if GrandSlamAuthDiagnostics.isClientInfoRejection(status: status, body: data) {
                throw SayoError(GrandSlamAuthDiagnostics.clientInfoRejectionMessage(status: status))
            }
            throw SayoError(TwoFactorDiagnostics.responseFailure(status: status, body: data,
                                                                  factor: factor, action: action))
        }
        if let parsed = try? AppleHTTP.parse(data, status: status, where: "two-factor") {
            let response = (parsed["Response"] as? [String: Any]) ?? parsed
            let statusFields = (response["Status"] as? [String: Any]) ?? response
            if let error = grandSlamError(statusFields) {
                throw SayoError(TwoFactorDiagnostics.appleFailure(error.message, factor: factor, action: action))
            }
        }
        if let failure = TwoFactorDiagnostics.payloadFailure(data) {
            throw SayoError(TwoFactorDiagnostics.appleFailure(failure, factor: factor, action: action))
        }
    }

    private func sendTwoFactor(_ request: URLRequest,
                               factor: SecondFactor,
                               action: String) async throws -> (Int, Data) {
        let (status, data) = try await twoFactorTransport(request, factor: factor, action: action)
        try evaluateTwoFactor(status: status, data: data, factor: factor, action: action)
        return (status, data)
    }

    func requestCode(_ r: LoginResult, kind: SecondFactor) async throws {
        let requestAction = kind == .trustedDevice ? "Trusted-device code request" : "SMS code request"
        do {
            switch kind {
            case .trustedDevice:
                // JSON-first over /auth/verify/trusteddevice; the plist-era bag
                // endpoint only when the JSON route is not served (404/405/410).
                var req = try await authRequest(URL(string: GrandSlamTwoFactorProtocol.path(kind: kind, step: .requestCode))!,
                                                method: GrandSlamTwoFactorProtocol.method(kind: kind, step: .requestCode),
                                                r: r, json: true)
                req.httpBody = try GrandSlamTwoFactorProtocol.body(kind: kind, step: .requestCode)
                let (status, data) = try await twoFactorTransport(req, factor: kind, action: requestAction)
                if GrandSlamTwoFactorProtocol.isLegacyOnlyStatus(status) {
                    let legacy = try await authRequest(try anisette.url(GrandSlamTwoFactorProtocol.legacyTrustedDeviceBagKey),
                                                       method: "GET", r: r)
                    _ = try await sendTwoFactor(legacy, factor: kind, action: requestAction)
                } else {
                    try evaluateTwoFactor(status: status, data: data, factor: kind, action: requestAction)
                }
            case .sms:
                let start = try await authRequest(URL(string: GrandSlamTwoFactorProtocol.sessionPath)!, method: "GET", r: r, json: true)
                _ = try await sendTwoFactor(start, factor: kind, action: "SMS verification setup")
                var req = try await authRequest(URL(string: GrandSlamTwoFactorProtocol.path(kind: kind, step: .requestCode))!,
                                                method: GrandSlamTwoFactorProtocol.method(kind: kind, step: .requestCode),
                                                r: r, json: true)
                req.httpBody = try GrandSlamTwoFactorProtocol.body(kind: kind, step: .requestCode)
                _ = try await sendTwoFactor(req, factor: kind, action: requestAction)
            }
        } catch let error as SayoError {
            throw error
        } catch {
            throw SayoError(TwoFactorDiagnostics.networkFailure(factor: kind, action: requestAction, error: error))
        }
    }

    func submitCode(_ code: String, r: LoginResult, kind: SecondFactor) async throws {
        guard TwoFactorDiagnostics.isValidCode(code) else {
            throw SayoError(TwoFactorDiagnostics.invalidCodeMessage(for: kind))
        }
        let action = "Code verification"
        do {
            switch kind {
            case .trustedDevice:
                // JSON-first over /auth/verify/trusteddevice/securitycode; the
                // plist-era validateCode endpoint only when the JSON route is
                // not served (404/405/410).
                var req = try await authRequest(URL(string: GrandSlamTwoFactorProtocol.path(kind: kind, step: .submitCode))!,
                                                method: GrandSlamTwoFactorProtocol.method(kind: kind, step: .submitCode),
                                                r: r, json: true)
                req.httpBody = try GrandSlamTwoFactorProtocol.body(kind: kind, step: .submitCode, code: code)
                let (status, data) = try await twoFactorTransport(req, factor: kind, action: action)
                if GrandSlamTwoFactorProtocol.isLegacyOnlyStatus(status) {
                    var legacy = try await authRequest(try anisette.url(GrandSlamTwoFactorProtocol.legacyValidateCodeBagKey),
                                                       method: "GET", r: r)
                    legacy.setValue(code, forHTTPHeaderField: "security-code")
                    _ = try await sendTwoFactor(legacy, factor: kind, action: action)
                } else {
                    try evaluateTwoFactor(status: status, data: data, factor: kind, action: action)
                }
            case .sms:
                var req = try await authRequest(URL(string: GrandSlamTwoFactorProtocol.path(kind: kind, step: .submitCode))!,
                                                method: GrandSlamTwoFactorProtocol.method(kind: kind, step: .submitCode),
                                                r: r, json: true)
                req.httpBody = try GrandSlamTwoFactorProtocol.body(kind: kind, step: .submitCode, code: code)
                _ = try await sendTwoFactor(req, factor: kind, action: action)
            }
        } catch let error as SayoError {
            throw error
        } catch {
            throw SayoError(TwoFactorDiagnostics.networkFailure(factor: kind, action: action, error: error))
        }
    }'''),
        ("AppleIDViews.swift",
         '''            Keychain.set(tag, for: "appleid.keytag." + id.uuidString)
            add(L("Certificate ready"))''',
         '''            // Publish the account record only after its credentials have been read back.
            add(L("Certificate ready"))'''),
        ("AppleIDViews.swift",
         '''            try der.write(to: dir.appendingPathComponent("cert.der"))
            AppleAccount.saveSession(s, for: id)
            Keychain.set(password, for: "appleid.password." + id.uuidString)''',
         '''            do {
                try der.write(to: dir.appendingPathComponent("cert.der"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                try Keychain.storeVerified(tag, for: "appleid.keytag." + id.uuidString)
                try AppleAccount.saveSession(s, for: id)
                try Keychain.storeVerified(password, for: "appleid.password." + id.uuidString)
            } catch {
                for prefix in ["appleid.keytag.", "appleid.session.", "appleid.password."] { Keychain.delete(prefix + id.uuidString) }
                try? FileManager.default.removeItem(at: dir)
                // The account's signing key can belong to other enrollments; keep it.
                throw error
            }'''),
    ]

    # Apple ID enrollment must not treat an existing Apple development certificate as
    # disposable. The host policy adapter is the only path to replacing one; the UI
    # offers import/reuse, a secondary account, or a visibly explicit revoke flow.
    conflict_ui = '''\
    @ViewBuilder
    private var certificateConflictStep: some View {
        if let prompt = conflictPrompt {
            VStack(spacing: 13) {
                SectionLabel(title: prompt.title,
                             subtitle: "KlyxSign cannot sign with a certificate whose private key is not on this device. No certificate has been revoked.")

                VStack(spacing: 0) {
                    ForEach(prompt.activeCertificates) { certificate in
                        HStack(spacing: 11) {
                            IconBadge(symbol: "key.horizontal.fill", tint: Theme.warning, size: 34)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(certificate.machineName.isEmpty ? L("Development certificate") : certificate.machineName)
                                    .font(SayoType.bodyStrong)
                                    .foregroundColor(Theme.textPrimary)
                                Text(certificate.serialNumber)
                                    .font(SayoType.monoSmall)
                                    .foregroundColor(Theme.textTertiary)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 10)
                        if certificate.id != prompt.activeCertificates.last?.id { DividerSoft() }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 3)
                .background(panel)

                if prompt.matchingIdentityID != nil {
                    Button {
                        useMatchingIdentity()
                    } label: {
                        Label("Reuse existing certificate and private key", systemImage: "key.fill")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }

                Button {
                    beginCredentialImport()
                } label: {
                    Label("Import an existing .p12 from Files", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(PrimaryButtonStyle())

                Button {
                    useSecondaryAppleID()
                } label: {
                    Label("Use a secondary Apple ID", systemImage: "person.crop.circle.badge.plus")
                }
                .buttonStyle(SmallButtonStyle(filled: false))

                Button(role: .destructive) {
                    reviewCertificatesToRevoke()
                } label: {
                    Label("Explicitly revoke & replace…", systemImage: "exclamationmark.triangle")
                }
                .buttonStyle(SmallButtonStyle(filled: false))

                Text(prompt.warning)
                    .font(SayoType.micro)
                    .foregroundColor(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Theme.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: Theme.Radius.sm))
            }
        }
    }

'''

    apple_account_changes = [
        ("AppState.swift",
         '''    @Published var tab = 0

    private var loading = false''',
         '''    @Published var tab = 0

    /// Narrow host adapter seam for the non-destructive Apple ID certificate policy.
    /// DependencyContainer installs it at composition time; a missing adapter fails closed.
    var appleAccountPort: AppleAccountPort?

    private var loading = false'''),
        ("AppleIDViews.swift",
         '''    @State private var revokeChoices: [[String: Any]] = []
    @State private var revokeSelected: Set<String> = []
    @State private var pendingTeam: [String: Any]?''',
         '''    @State private var revokeChoices: [[String: Any]] = []
    @State private var revokeSelected: Set<String> = []
    @State private var pendingTeam: [String: Any]?
    @State private var conflictPrompt: CertificateConflictPrompt?
    @State private var conflictTeam: [String: Any]?
    @State private var conflictPolicy: CertificateConflictPolicy?
    @State private var showingCredentialImport = false
    @State private var certificateCountBeforeImport = 0'''),
        ("AppleIDViews.swift",
         '''        .interactiveDismissDisabled(working)
    }''',
         '''        .interactiveDismissDisabled(working)
        .sheet(isPresented: $showingCredentialImport, onDismiss: resumeAfterCredentialImport) {
            ImportCertificateView(prefillP12: nil, prefillProfile: nil).environmentObject(state)
        }
    }'''),
        ("AppleIDViews.swift",
         '''    @ViewBuilder
    private var content: some View {
        if step == 0 {''',
         '''    @ViewBuilder
    private var content: some View {
        if conflictPrompt != nil {
            certificateConflictStep
        } else if step == 0 {'''),
        ("AppleIDViews.swift",
         '''    private var logCard: some View {''',
         conflict_ui + '''    private var logCard: some View {'''),
        ("AppleIDViews.swift",
         '''    // MARK: - Logic (unchanged)''',
         '''    func certificateExpirationDate(_ raw: Any?) -> Date? {
        if let date = raw as? Date { return date }
        if let string = raw as? String {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: string) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: string)
        }
        if let number = raw as? NSNumber {
            let timestamp = number.doubleValue
            guard timestamp.isFinite else { return nil }
            return Date(timeIntervalSince1970: timestamp > 100_000_000_000 ? timestamp / 1_000 : timestamp)
        }
        return nil
    }

    // MARK: - Conflict actions

    func useMatchingIdentity() {
        guard conflictPrompt?.matchingIdentityID != nil, let team = conflictTeam else { return }
        conflictPolicy = .reuseExisting
        Task { await finish(team: team) }
    }

    func beginCredentialImport() {
        certificateCountBeforeImport = state.certificates.count
        showingCredentialImport = true
    }

    func resumeAfterCredentialImport() {
        guard state.certificates.count > certificateCountBeforeImport,
              let team = conflictTeam else { return }
        conflictPolicy = .reuseExisting
        Task { await finish(team: team) }
    }

    func useSecondaryAppleID() {
        conflictPrompt = nil
        conflictTeam = nil
        conflictPolicy = nil
        session = nil
        login = nil
        auth = nil
        teams = []
        email = ""
        password = ""
        code = ""
        error = nil
        step = 0
    }

    func reviewCertificatesToRevoke() {
        conflictPrompt = nil
        conflictPolicy = .revokeAndReplace
        revokeSelected = []
        error = nil
        step = 3
    }

    // MARK: - Logic'''),
        ("AppleIDViews.swift",
         '''            add(L("Device registered"))
            let id = UUID()''',
         '''            add(L("Device registered"))

            let existing = try await api.call("listAllDevelopmentCerts", ["teamId": teamID])["certificates"] as? [[String: Any]] ?? []
            let active = existing.compactMap { item -> AppleDevelopmentCertificateSummary? in
                guard let serial = item["serialNumber"] as? String, !serial.isEmpty else { return nil }
                return AppleDevelopmentCertificateSummary(
                    serialNumber: serial,
                    machineName: item["machineName"] as? String ?? item["name"] as? String ?? "",
                    expiresAt: certificateExpirationDate(item["expirationDate"])
                )
            }
            let localIdentities = state.certificates.compactMap { certificate -> LocalSigningIdentitySummary? in
                guard certificate.profile.teamID == teamID, !certificate.isExpired,
                      certificate.revokedAt == nil,
                      let identity = try? state.identity(for: certificate) else { return nil }
                return LocalSigningIdentitySummary(certificateID: certificate.id,
                                                   serialNumber: identity.details.serial,
                                                   expiresAt: min(certificate.expires, identity.details.notAfter),
                                                   hasPrivateKey: true)
            }
            revokeChoices = existing
            pendingTeam = team
            let context = CertificateConflictContext(activeCertificates: active, localIdentities: localIdentities)
            let resolution: CertificateConflictResolution
            if let port = state.appleAccountPort {
                resolution = try port.resolveCertificateConflict(context, policy: conflictPolicy)
            } else if active.isEmpty {
                resolution = .proceed
            } else {
                throw PortError.certificateConflict(CertificateConflictPrompt(activeCertificates: active,
                                                                               matchingIdentityID: nil))
            }

            if case .reuseExisting(let certificateID) = resolution {
                if state.certificates.first(where: { $0.id == certificateID })?.fromAppleID == true {
                    try? AppleAccount.saveSession(s, for: certificateID)
                }
                state.settings.selectedCertificate = certificateID
                state.settings.appleIDTeam = teamID
                state.save()
                state.show(L("Reusing the existing certificate and private key. No certificate was revoked."))
                conflictPrompt = nil
                conflictTeam = nil
                Haptics.success()
                dismiss()
                return
            }

            let id = UUID()'''),
        ("AppleIDViews.swift",
         '''            case .limitReached(let existing):
                revokeChoices = existing
                revokeSelected = []
                pendingTeam = team
                step = 3
                return''',
         '''            case .limitReached(let existing):
                revokeChoices = existing
                revokeSelected = []
                pendingTeam = team
                if conflictPolicy == .revokeAndReplace {
                    step = 3
                } else {
                    let summaries = existing.compactMap { item -> AppleDevelopmentCertificateSummary? in
                        guard let serial = item["serialNumber"] as? String, !serial.isEmpty else { return nil }
                        return AppleDevelopmentCertificateSummary(
                            serialNumber: serial,
                            machineName: item["machineName"] as? String ?? item["name"] as? String ?? "",
                            expiresAt: certificateExpirationDate(item["expirationDate"])
                        )
                    }
                    conflictPrompt = CertificateConflictPrompt(activeCertificates: summaries,
                                                               matchingIdentityID: nil)
                    conflictTeam = team
                }
                return'''),
        ("AppleIDViews.swift",
         '''            state.show(L("Apple ID certificate is ready"))
            Haptics.success()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }''',
         '''            state.show(L("Apple ID certificate is ready"))
            conflictPrompt = nil
            conflictTeam = nil
            Haptics.success()
            dismiss()
        } catch let portError as PortError {
            if case .certificateConflict(let prompt) = portError {
                conflictPrompt = prompt
                conflictTeam = team
                self.error = nil
            } else {
                self.error = portError.localizedDescription
            }
        } catch {
            self.error = error.localizedDescription
        }'''),
    ]

    changes.extend(apple_account_changes)

    two_factor_ui_changes = [
        ("AppleIDViews.swift",
         '''                    .keyboardType(.numberPad)
                    .foregroundColor(Theme.textPrimary)''',
         '''                    .keyboardType(.numberPad)
                    .textContentType(.oneTimeCode)
                    .accessibilityIdentifier("appleid.twofactor.code")
                    .foregroundColor(Theme.textPrimary)'''),
        ("AppleIDViews.swift",
         '''                Text(factor == .sms ? L("A code was sent by SMS.") : L("Check your other Apple device for the code."))
                    .font(SayoType.caption)
                    .foregroundColor(Theme.textSecondary)
                Button {
                    Haptics.light()
                    Task { await switchToSMS() }
                } label: {
                    Label(L("Send SMS instead"), systemImage: "message.fill")
                        .font(SayoType.captionStrong)
                        .foregroundColor(Theme.coral)
                }''',
         '''                Text(factor == .sms ? L("A code was sent by SMS. iOS can fill it from Messages.") : L("Check your other Apple device for the code."))
                    .font(SayoType.caption)
                    .foregroundColor(Theme.textSecondary)
                Button {
                    Haptics.light()
                    Task { await resendCode() }
                } label: {
                    Label(L("Resend code"), systemImage: "arrow.clockwise")
                        .font(SayoType.captionStrong)
                        .foregroundColor(Theme.coral)
                }
                .disabled(working)
                if factor == .trustedDevice {
                    Button {
                        Haptics.light()
                        Task { await switchToSMS() }
                    } label: {
                        Label(L("Send SMS instead"), systemImage: "message.fill")
                            .font(SayoType.captionStrong)
                            .foregroundColor(Theme.coral)
                    }
                    .disabled(working)
                } else {
                    Button {
                        Haptics.light()
                        Task { await switchToTrustedDevice() }
                    } label: {
                        Label(L("Use a trusted device instead"), systemImage: "iphone")
                            .font(SayoType.captionStrong)
                            .foregroundColor(Theme.coral)
                    }
                    .disabled(working)
                }'''),
        ("AppleIDViews.swift",
         '''    func switchToSMS() async {
        guard let a = auth, let r = login else { return }
        factor = .sms
        do { try await a.requestCode(r, kind: .sms) } catch { self.error = error.localizedDescription }
    }

    func verify() async {''',
         '''    func switchToSMS() async {
        guard let a = auth, let r = login, !working else { return }
        working = true
        error = nil
        defer { working = false }
        do {
            try await a.requestCode(r, kind: .sms)
            factor = .sms
            code = ""
            add(L("SMS code requested. Check the trusted phone number on your Apple ID."))
        } catch {
            self.error = error.localizedDescription
        }
    }

    func switchToTrustedDevice() async {
        guard let a = auth, let r = login, !working else { return }
        working = true
        error = nil
        defer { working = false }
        do {
            try await a.requestCode(r, kind: .trustedDevice)
            factor = .trustedDevice
            code = ""
            add(L("A trusted-device code was requested again"))
        } catch {
            self.error = error.localizedDescription
        }
    }

    func resendCode() async {
        guard let a = auth, let r = login, !working else { return }
        working = true
        error = nil
        defer { working = false }
        do {
            try await a.requestCode(r, kind: factor)
            code = ""
            add(factor == .sms ? L("A new SMS code was requested") : L("A trusted-device code was requested again"))
        } catch {
            self.error = error.localizedDescription
        }
    }

    func verify() async {'''),
        ("AppleIDViews.swift",
         '''            .disabled(working || code.count < 6)
            .opacity(working || code.count < 6 ? 0.55 : 1)''',
         '''            .disabled(working || !TwoFactorDiagnostics.isValidCode(code))
            .opacity(working || !TwoFactorDiagnostics.isValidCode(code) ? 0.55 : 1)'''),
        ("AppleIDViews.swift",
         '''    func verify() async {
        guard let a = auth, let r = login else { return }
        working = true''',
         '''    func verify() async {
        guard let a = auth, let r = login else { return }
        guard TwoFactorDiagnostics.isValidCode(code) else {
            error = TwoFactorDiagnostics.invalidCodeMessage(for: factor)
            return
        }
        working = true'''),
        ("AppleIDViews.swift",
         '''            if again.needs2FA != nil { throw SayoError(L("Apple still asks for a code. Try signing in again.")) }''',
         '''            if again.needs2FA != nil {
                let channel = again.needs2FA == .sms ? L("SMS") : L("trusted-device")
                throw SayoError(L("Apple accepted the submitted code but returned another \\(channel) challenge. Request a fresh code; if this repeats, wait for the current challenge to expire before signing in again."))
            }'''),
    ]
    anisette_source_changes = [
        ("AppState.swift",
         '''    private var loading = false

    init() { load() }''',
         '''    private var loading = false

    /// Narrow host adapter seam for configurable Anisette source selection and fallback.
    /// DependencyContainer installs it at composition time.
    var anisetteSourcePort: AnisetteSourcePort?

    init() { load() }'''),
        ("AppleID.swift",
         '''    static func fetch(_ server: String) async throws -> Anisette {
        guard URL(string: server.isEmpty ? defaultServer : server) != nil else { throw SayoError(L("Invalid anisette server")) }
        let a = Anisette(server: server.isEmpty ? defaultServer : server)
        try await a.detect()
        try await a.loadBag()
        try await a.refresh()
        return a
    }''',
         '''    static func fetch(_ server: String) async throws -> Anisette {
        let explicit = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = await MainActor.run { () -> (candidates: [AnisetteEndpointCandidate], settingsURL: String, onDeviceSupported: Bool) in
            let settingsURL = AppState.shared.settings.anisetteURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let port = AppState.shared.anisetteSourcePort else {
                return ([], settingsURL, false)
            }
            return (port.fallbackChain(for: port.currentSource), settingsURL, port.isOnDeviceSupported)
        }

        var ordered: [AnisetteEndpointCandidate] = []
        if !explicit.isEmpty, explicit != resolved.settingsURL,
           let pinned = AnisetteSourceService.normalizeCommunityURL(explicit) {
            ordered.append(.communityServer(pinned))
        }
        for candidate in resolved.candidates where !ordered.contains(candidate) {
            ordered.append(candidate)
        }
        if ordered.isEmpty {
            let fallback = explicit.isEmpty ? defaultServer : explicit
            guard let url = AnisetteSourceService.normalizeCommunityURL(fallback) else {
                throw SayoError(L("Invalid anisette server"))
            }
            ordered.append(.communityServer(url))
        }

        var lastError: Error?
        for candidate in ordered {
            switch candidate {
            case .communityServer(let url), .localAltServer(let url):
                do {
                    let instance = Anisette(server: url.absoluteString)
                    try await instance.detect()
                    try await instance.loadBag()
                    try await instance.refresh()
                    return instance
                } catch {
                    lastError = error
                }
            case .onDevice:
                if !resolved.onDeviceSupported {
                    lastError = lastError ?? SayoError(L("On-device anisette data is not supported on stock iOS builds. Choose Automatic, a Community Server, or Local AltServer."))
                }
            }
        }
        throw lastError ?? SayoError(L("Invalid anisette server"))
    }'''),
        ("AppleID.swift",
         '''    func detect() async throws {
        if let o = try? await getJSON("/v3/client_info", timeout: 12),
           let ci = o["client_info"] as? String, let ua = o["user_agent"] as? String {
            version = "v3"
            clientInfo = ci
            userAgent = ua
            return
        }
        let o = try await getJSON("/")
        guard o["X-Apple-I-MD"] != nil, o["X-Apple-I-MD-M"] != nil else {
            throw SayoError(L("The anisette server response is missing machine data"))
        }
        version = "v1"
        clientInfo = (o["X-MMe-Client-Info"] as? String) ?? "<MacBookPro13,3> <Mac OS X;10.12.6;16G29> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
        userAgent = "akd/1.0 CFNetwork/811.5.4 Darwin/16.7.0"
    }

    // MARK: Apple

    func applyBase(_ r: inout URLRequest, json: Bool = false) {
        let ct = json ? "application/json" : "text/x-xml-plist"
        r.setValue(ct, forHTTPHeaderField: "Content-Type")
        r.setValue(ct, forHTTPHeaderField: "Accept")
        r.setValue(clientInfo, forHTTPHeaderField: "X-Mme-Client-Info")
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue(Anisette.xcodeVersion, forHTTPHeaderField: "X-Xcode-Version")
        r.setValue("com.apple.gs.xcode.auth", forHTTPHeaderField: "X-Apple-App-Info")
    }''',
         '''    func detect() async throws {
        if let url = URL(string: server + "/v3/client_info") {
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.setValue(AnisetteClientInfo.defaultUserAgent, forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await URLSession.shared.data(for: request),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let parsed = AnisetteSourceService.parseClientInfo(from: data) {
                let aligned = AnisetteSourceService.alignedHeaders(from: parsed)
                version = parsed.protocolVersion.isEmpty ? "v3" : parsed.protocolVersion
                clientInfo = aligned.clientInfo
                userAgent = aligned.userAgent
                return
            }
        }
        let o = try await getJSON("/")
        guard o["X-Apple-I-MD"] != nil, o["X-Apple-I-MD-M"] != nil else {
            throw SayoError(L("The anisette server response is missing machine data"))
        }
        version = "v1"
        let rawClientInfo = (o["X-MMe-Client-Info"] as? String) ?? AnisetteClientInfo.defaultClientInfo
        let aligned = AnisetteSourceService.alignedHeaders(from: AnisetteClientInfo(
            protocolVersion: "v1",
            clientInfo: rawClientInfo,
            userAgent: ""
        ))
        clientInfo = aligned.clientInfo
        userAgent = aligned.userAgent
    }

    // MARK: Apple

    func applyBase(_ r: inout URLRequest, json: Bool = false) {
        let ct = json ? "application/json" : "text/x-xml-plist"
        let aligned = AnisetteSourceService.alignedHeaders(
            from: clientInfo.isEmpty ? nil : AnisetteClientInfo(
                protocolVersion: version,
                clientInfo: clientInfo,
                userAgent: userAgent
            )
        )
        r.setValue(ct, forHTTPHeaderField: "Content-Type")
        r.setValue(ct, forHTTPHeaderField: "Accept")
        r.setValue(aligned.clientInfo, forHTTPHeaderField: "X-Mme-Client-Info")
        r.setValue(aligned.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue(Anisette.xcodeVersion, forHTTPHeaderField: "X-Xcode-Version")
        r.setValue("com.apple.gs.xcode.auth", forHTTPHeaderField: "X-Apple-App-Info")
    }'''),
    ]
    changes.extend(two_factor_ui_changes)
    changes.extend(anisette_source_changes)
    actions = [(name + " credential lifecycle", replace("Engines/KlyxSignerUI/Sources/" + name,
                                                        old, new, "credential lifecycle"))
               for name, old, new in changes]
    actions.extend(grandslam_two_factor_json(replace))
    return actions


# ---------------------------------------------------------------------------
# GrandSlam JSON 2FA (October 2026 client_info-aligned auth)
# ---------------------------------------------------------------------------
#
# Since October 2026 Apple refuses authentication traffic whose X-Mme-Client-Info
# does not match the anisette machine data it was made for, and the JSON
# /auth/verify protocol carries both second factors. These deltas:
#
#   * fail closed when anisette client info is missing, and re-align the
#     X-Mme-Client-Info / User-Agent headers on every auth request;
#   * route the trusted-device challenge through the JSON endpoints
#     (/auth/verify/trusteddevice[/securitycode]) first, falling back to the
#     legacy bag endpoints only on 404/405/410;
#   * split transport from evaluation so a legacy-only answer can be detected
#     without parsing error strings, and surface client-info rejections as
#     their own diagnostic instead of "wrong code".
#
# All request shapes live in KlyxSign/Services/GrandSlamTwoFactorService.swift
# (pure, unit-tested); the vendored flow delegates to them.

GRANDSLAM_AUTH_REQUEST_OLD = """\
    private func authRequest(_ url: URL, method: String, r: LoginResult, json: Bool = false) async throws -> URLRequest {
        try await anisette.fresh()
        var req = URLRequest(url: url)
        req.httpMethod = method
        anisette.apply(&req, json: json)
        let ident = Data("\\(r.adsid):\\(r.idmsToken)".utf8).base64EncodedString()
        req.setValue(ident, forHTTPHeaderField: "X-Apple-Identity-Token")
        return req
    }
"""

GRANDSLAM_AUTH_REQUEST_NEW = """\
    private func authRequest(_ url: URL, method: String, r: LoginResult, json: Bool = false) async throws -> URLRequest {
        try await anisette.fresh()
        // October 2026: Apple refuses auth traffic whose X-Mme-Client-Info does
        // not match the anisette machine data it was made for. Fail closed with
        // guidance instead of sending a request that will be refused blind.
        guard !anisette.clientInfo.isEmpty else {
            throw SayoError(GrandSlamAuthDiagnostics.missingClientInfoMessage)
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        anisette.apply(&req, json: json)
        for (field, value) in GrandSlamTwoFactorProtocol.alignedHeaders(clientInfo: anisette.clientInfo,
                                                                        userAgent: anisette.userAgent) {
            req.setValue(value, forHTTPHeaderField: field)
        }
        let ident = Data("\\(r.adsid):\\(r.idmsToken)".utf8).base64EncodedString()
        req.setValue(ident, forHTTPHeaderField: "X-Apple-Identity-Token")
        return req
    }
"""








def grandslam_two_factor_json(replace):
    apple_id = "Engines/KlyxSignerUI/Sources/AppleID.swift"
    # The request-shape rewrite (JSON-first code request/submission plus the
    # transport/evaluation split) lives in the AppleID.swift entry of `changes`,
    # whose replacement text is the final post-GrandSlam method set.
    deltas = [
        ("client-info aligned authRequest", GRANDSLAM_AUTH_REQUEST_OLD, GRANDSLAM_AUTH_REQUEST_NEW),
    ]
    return [(reason, replace(apple_id, old, new, reason)) for reason, old, new in deltas]
