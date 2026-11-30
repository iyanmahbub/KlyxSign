//
//  ClipboardInsightService.swift
//  KlyxSign/Services
//
//  `ClipboardPort` adapter. The only place in the codebase that touches
//  UIPasteboard. Discipline:
//
//    * reads are gated on the pasteboard change count, so the UI can call
//      `poll()` freely without re-triggering the iOS paste transparency banner;
//    * content is classified and then discarded — nothing is persisted;
//    * payloads the user dismissed stay dismissed for the session.
//
//  Classification table:
//    itms-services://...                                    -> .itmsServices
//    https://.../*.ipa | *.tipa                           -> .ipaArchive
//    http(s)://.../*.json                                 -> .repoSource
//    github:owner/repo[@tag]                              -> .githubShorthand
//

import Foundation
import KlyxShared
import UIKit

@MainActor
final class ClipboardInsightService: ClipboardPort {

    private(set) var currentOffer: ClipboardOffer?
    var onChange: (() -> Void)?

    private var lastChangeCount: Int = -1
    private var dismissedPayloads = Set<String>()

    func poll() async {
        let pasteboard = UIPasteboard.general
        let count = pasteboard.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count

        let offer = detect(pasteboard: pasteboard)
        guard let offer else {
            if currentOffer != nil {
                currentOffer = nil
                onChange?()
            }
            return
        }
        if dismissedPayloads.contains(offer.payload) {
            if currentOffer != nil {
                currentOffer = nil
                onChange?()
            }
            return
        }
        if currentOffer?.payload != offer.payload {
            currentOffer = offer
            onChange?()
        }
    }

    func dismissCurrentOffer() {
        if let payload = currentOffer?.payload {
            dismissedPayloads.insert(payload)
        }
        currentOffer = nil
        onChange?()
    }

    /// Testable, pasteboard-free classification of a raw string.
    nonisolated static func classify(_ raw: String) -> ClipboardOffer? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 2_048 else { return nil }

        if trimmed.lowercased().hasPrefix("github:") {
            let shorthand = String(trimmed.dropFirst("github:".count))
            guard Self.isValidGitHubShorthand(shorthand) else { return nil }
            return ClipboardOffer(kind: .githubShorthand,
                                  payload: trimmed,
                                  detail: shorthand)
        }

        guard let url = URL(string: trimmed) else { return nil }
        let scheme = url.scheme?.lowercased() ?? ""

        if scheme == "itms-services" {
            return ClipboardOffer(kind: .itmsServices,
                                  payload: trimmed,
                                  detail: url.host ?? "Apple install manifest")
        }
        guard scheme == "http" || scheme == "https" else { return nil }

        let lowerPath = url.path.lowercased()
        if lowerPath.hasSuffix(".ipa") || lowerPath.hasSuffix(".tipa") {
            guard scheme == "https" else { return nil }
            return ClipboardOffer(kind: .ipaArchive,
                                  payload: trimmed,
                                  detail: url.lastPathComponent)
        }
        if lowerPath.hasSuffix(".json") {
            return ClipboardOffer(kind: .repoSource,
                                  payload: trimmed,
                                  detail: url.lastPathComponent)
        }
        return nil
    }

    /// `owner/repo` or `owner/repo@tag`; GitHub path components are
    /// alphanumerics, `-`, `_` and `.` and cannot contain `..`.
    nonisolated static func isValidGitHubShorthand(_ shorthand: String) -> Bool {
        let parts = shorthand.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return false }
        let path = parts[0]
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 2 else { return false }
        for component in components {
            guard !component.isEmpty,
                  component != ".", component != "..",
                  component.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }) else {
                return false
            }
        }
        if parts.count == 2 {
            let tag = parts[1]
            guard !tag.isEmpty, !tag.contains("/"),
                  tag.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }) else {
                return false
            }
        }
        return true
    }

    private func detect(pasteboard: UIPasteboard) -> ClipboardOffer? {
        if let url = pasteboard.url {
            if let offer = Self.classify(url.absoluteString) { return offer }
        }
        guard pasteboard.hasStrings, let raw = pasteboard.string else { return nil }
        return Self.classify(raw)
    }
}
