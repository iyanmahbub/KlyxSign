//
//  SigningPreferencesView.swift
//  KlyxSign/Features/Settings
//
//  Native first-party signing & appearance preferences screen.
//  Communicates exclusively through `CertificatePort` and `AppleIDAuthView`.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct SigningPreferencesView: View {

    @EnvironmentObject private var deps: DependencyContainer
    @State private var udid = ""
    @State private var compressionLevel = 6
    @State private var appearanceMode = 0
    @State private var tunnelAddress = ""

    var body: some View {
        Form {
            Section {
                TextField("00008120-00123456789ABCDE", text: $udid)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit {
                        deps.certificates.targetUDID = udid
                    }
                Button("Save Target UDID") {
                    deps.certificates.targetUDID = udid
                }
                .disabled(udid.trimmingCharacters(in: .whitespacesAndNewlines) == deps.certificates.targetUDID)
            } header: {
                Text("Target Device UDID")
            } footer: {
                Text("Required when verifying device-bound development profiles or registering your device with an Apple Developer account.")
            }

            Section("Archive Packaging") {
                Stepper(
                    "ZIP Compression Level: \(compressionLevel)",
                    value: Binding(
                        get: { compressionLevel },
                        set: { next in
                            compressionLevel = next
                            deps.certificates.compressionLevel = next
                        }
                    ),
                    in: 0...9
                )
            }

            Section("Appearance") {
                Picker(
                    "Color Scheme",
                    selection: Binding(
                        get: { appearanceMode },
                        set: { next in
                            appearanceMode = next
                            deps.certificates.appearanceMode = next
                        }
                    )
                ) {
                    Text("System").tag(0)
                    Text("Light").tag(1)
                    Text("Dark").tag(2)
                }
                .pickerStyle(.segmented)
            }

            Section {
                TextField(Klyx.pairingTunnelAddress, text: $tunnelAddress)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit {
                        deps.certificates.tunnelAddress = tunnelAddress
                    }
                Button("Save Tunnel Address") {
                    deps.certificates.tunnelAddress = tunnelAddress
                }
            } header: {
                Text("LocalDevVPN Endpoint")
            } footer: {
                Text("Default loopback VPN address is \(Klyx.pairingTunnelAddress).")
            }

            Section("Apple Developer Account") {
                NavigationLink {
                    AppleIDAuthView()
                } label: {
                    Label("Sign In with Apple Developer ID", systemImage: "person.badge.key.fill")
                }
            }
        }
        .navigationTitle("Signing & Account")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            udid = deps.certificates.targetUDID
            compressionLevel = deps.certificates.compressionLevel
            appearanceMode = deps.certificates.appearanceMode
            tunnelAddress = deps.certificates.tunnelAddress
        }
    }
}
