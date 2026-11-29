//
//  FeedbackService.swift
//  KlyxSign/Services
//
//  UIKit haptics live behind FeedbackPort so Features/ stay SwiftUI-only.
//

import Foundation
import KlyxShared
import UIKit

@MainActor
final class FeedbackService: FeedbackPort {
    private let appearance: AppearancePort

    init(appearance: AppearancePort) {
        self.appearance = appearance
    }

    func selection() {
        guard appearance.settings.hapticsEnabled else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func impact() {
        guard appearance.settings.hapticsEnabled else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}
