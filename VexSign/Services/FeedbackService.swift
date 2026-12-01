//
//  FeedbackService.swift
//  VexSign/Services
//
//  UIKit haptics live behind FeedbackPort so Features/ stay SwiftUI-only.
//

import Foundation
import VexShared
import UIKit

@MainActor
final class FeedbackService: FeedbackPort {
    private let appearance: AppearancePort

    init(appearance: AppearancePort) {
        self.appearance = appearance
    }

    func selection() {
        guard appearance.preferences.haptics else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func impact() {
        guard appearance.preferences.haptics else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}
