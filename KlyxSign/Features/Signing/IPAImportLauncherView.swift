//
//  IPAImportLauncherView.swift
//  KlyxSign/Features/Signing
//
//  A lightweight Files entry point for legacy signed-library navigation. It does
//  not inspect, sign, or present a parallel sheet: every picked IPA is staged and
//  handed to KlyxRootView's single IPA X-Ray / preflight / OneView review flow.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct IPAImportLauncherView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                Text("Choose an IPA to open the unified IPA X-Ray, preflight, and OneView Pipeline review. Your original archive remains unchanged.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                deps.screens.ipaFilePicker { pickedURL in
                    do {
                        // Copy into app-owned storage before the Files security scope ends.
                        let staged = try deps.containers.stageUniqueIncomingFile(from: pickedURL)
                        NotificationCenter.default.post(name: .klyxIPAImported, object: staged)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            } header: {
                Text("Choose an IPA")
            }
        }
        .navigationTitle("Signing Studio")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Could not stage IPA",
               isPresented: Binding(get: { errorMessage != nil },
                                    set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }
}
