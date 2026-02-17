//
//  AppleIDAuthView.swift
//  KlyxSign/Features/Certificates
//
//  Native first-party Apple Developer enrollment screen with GrandSlam 2FA
//  code entry and non-destructive certificate conflict resolution.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct AppleIDAuthView: View {

    @EnvironmentObject private var deps: DependencyContainer
    @Environment(\.dismiss) private var dismiss

    @State private var email = ""
    @State private var password = ""
    @State private var isEnrolling = false
    @State private var activeChallenge: AppleTwoFactorChallenge?
    @State private var verificationCode = ""
    @State private var codeContinuation: CheckedContinuation<String, Error>?
    @State private var conflictPrompt: CertificateConflictPrompt?
    @State private var resultBanner: String?
    @State private var errorMessage: String?

    var onEnrolled: ((CertificateSummary) -> Void)?

    var body: some View {
        Form {
            Section {
                TextField("Apple ID Email", text: $email)
                    .keyboardType(.emailAddress)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
                    .textContentType(.password)
            } header: {
                Text("Apple Developer Account")
            } footer: {
                Text("Credentials are sent directly to Apple over SRP-6a TLS using your selected Anisette provider (\(deps.anisetteSource.currentSource.displayName)) and are never stored in plaintext.")
            }

            Section {
                Button {
                    Task { await enroll(policy: nil) }
                } label: {
                    HStack {
                        Spacer()
                        if isEnrolling {
                            ProgressView().padding(.trailing, 6)
                        }
                        Text(isEnrolling ? "Authenticating with Apple…" : "Sign In & Provision Certificate")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                }
                .disabled(isEnrolling || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
            }

            if let resultBanner {
                Section {
                    Label(resultBanner, systemImage: "checkmark.seal.fill")
                        .foregroundStyle(SemanticColor.positive.color)
                }
            }
        }
        .navigationTitle("Apple ID Sign-In")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: Binding(
            get: { activeChallenge != nil },
            set: { if !$0 { cancelTwoFactorEntry() } }
        )) {
            twoFactorSheet
        }
        .confirmationDialog(
            conflictPrompt?.title ?? "Existing Certificate Found",
            isPresented: Binding(
                get: { conflictPrompt != nil },
                set: { if !$0 { conflictPrompt = nil } }
            ),
            titleVisibility: .visible
        ) {
            if conflictPrompt?.matchingIdentityID != nil {
                Button("Reuse Matching On-Device Certificate") {
                    conflictPrompt = nil
                    Task { await enroll(policy: .reuseExisting) }
                }
            }
            Button("Revoke Existing & Issue New Certificate", role: .destructive) {
                conflictPrompt = nil
                Task { await enroll(policy: .revokeAndReplace) }
            }
            Button("Cancel", role: .cancel) {
                conflictPrompt = nil
            }
        } message: {
            Text(conflictPrompt?.warning ?? "")
        }
        .alert(
            "Apple ID Enrollment Failed",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var twoFactorSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("6-Digit Verification Code", text: $verificationCode)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                } header: {
                    Text(activeChallenge == .smsCode ? "SMS Security Code" : "Trusted Device Code")
                } footer: {
                    Text(activeChallenge == .smsCode
                         ? "Enter the 6-digit SMS code sent to your trusted phone number."
                         : "Enter the 6-digit verification code displayed on your trusted Apple device.")
                }

                Section {
                    Button("Verify Code") {
                        submitTwoFactorCode()
                    }
                    .disabled(verificationCode.trimmingCharacters(in: .whitespacesAndNewlines).count < 6)
                }
            }
            .navigationTitle("Two-Factor Verification")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { cancelTwoFactorEntry() }
                }
            }
        }
    }

    private func enroll(policy: CertificateConflictPolicy?) async {
        isEnrolling = true
        defer { isEnrolling = false }
        do {
            let summary = try await deps.appleAccount.enrollAppleID(
                email: email,
                password: password,
                conflictPolicy: policy
            ) { challenge in
                try await requestCodeFromUser(challenge)
            }
            password = ""
            resultBanner = "Provisioned \(summary.nickname)"
            onEnrolled?(summary)
            dismiss()
        } catch let portErr as PortError {
            if case .certificateConflict(let prompt) = portErr {
                conflictPrompt = prompt
            } else {
                errorMessage = portErr.localizedDescription
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func requestCodeFromUser(_ challenge: AppleTwoFactorChallenge) async throws -> String {
        verificationCode = ""
        activeChallenge = challenge
        return try await withCheckedThrowingContinuation { continuation in
            codeContinuation = continuation
        }
    }

    private func submitTwoFactorCode() {
        let code = verificationCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let cont = codeContinuation
        codeContinuation = nil
        activeChallenge = nil
        cont?.resume(returning: code)
    }

    private func cancelTwoFactorEntry() {
        let cont = codeContinuation
        codeContinuation = nil
        activeChallenge = nil
        cont?.resume(throwing: CancellationError())
    }
}
