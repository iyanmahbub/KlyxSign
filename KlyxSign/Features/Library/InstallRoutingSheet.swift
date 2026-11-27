//
//  InstallRoutingSheet.swift
//  KlyxSign
//
//  The confirmation UI for SmartInstallRouter's decision. It states the detected mode
//  and, importantly, does not start a signing run it cannot finish: see the note on
//  `start()` about what is and is not implemented yet.
//

import SwiftUI

struct InstallRoutingSheet: View {
    let plan: InstallPlan
    let ipa: URL?

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var state: AppState
    @State private var started = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("App", value: plan.displayName)
                    LabeledContent("Bundle ID", value: plan.bundleID)
                    LabeledContent("Detected mode") {
                        Text(plan.mode == .container ? "Container" : "SpringBoard")
                            .fontWeight(.semibold)
                            .foregroundStyle(plan.mode == .container ? Color.green : Color.orange)
                    }
                }

                Section {
                    Label(plan.summary, systemImage: plan.mode == .container ? "shippingbox" : "square.and.arrow.down")
                        .labelStyle(.titleAndIcon)
                } footer: {
                    if plan.mode == .springboard {
                        Text("Rebuilding this app to install would strip its extensions and push support, so Container mode is not offered.")
                    } else {
                        Text("No push notifications or app extensions were found, so it runs inside KlyxSign.")
                    }
                }

                Section("Detected capabilities") {
                    CapabilityRow(title: "Push notifications", present: plan.hasPush)
                    CapabilityRow(title: "App extensions / widgets", present: plan.hasExtensions)
                }
            }
            .navigationTitle("Install")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(plan.mode == .container ? "Add to Containers" : "Sign & Install") {
                        start()
                    }
                    .disabled(ipa == nil)
                }
            }
            .alert("Not implemented yet", isPresented: $started) {
                Button("OK", role: .cancel) { dismiss() }
            } message: {
                Text(startMessage)
            }
        }
    }

    private func start() {
        started = true
    }

    private var startMessage: String {
        switch plan.mode {
        case .container:
            return """
            The IPA was read and routed correctly, but the signing run is not wired to the UI yet. \
            The signing path (KlyxCoreC via the ZSigner shim) is in place; connecting this button to \
            it, and to SayoSign's Container.run, is the next step.
            """
        case .springboard:
            return """
            Re-signing for SpringBoard needs a .mobileprovision that matches the certificate, and an \
            install path. Both exist as engine APIs, but neither is connected to this screen yet.
            """
        }
    }
}

struct CapabilityRow: View {
    let title: String
    let present: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Image(systemName: present ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(present ? Color.orange : Color.secondary)
        }
    }
}
