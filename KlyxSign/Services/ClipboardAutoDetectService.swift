//
//  ClipboardAutoDetectService.swift
//  KlyxSign/Services
//
//  Inspects the pasteboard only when the app becomes active and surfaces a candidate
//  only for a validated KlyxSign install URL or a direct .ipa/.tipa URL. The user must
//  still tap the banner before any file is downloaded or opened.
//

import Combine
import Foundation
import KlyxShared
import UIKit

@MainActor
final class ClipboardAutoDetectService: ClipboardAutoDetectPort, ObservableObject {
    @Published private(set) var candidate: ClipboardCandidate?
    var onChange: (() -> Void)?

    func refreshFromClipboard() {
        guard UIPasteboard.general.hasURLs,
              let url = UIPasteboard.general.url,
              Self.isSupportedCandidate(url) else {
            setCandidate(nil)
            return
        }
        setCandidate(ClipboardCandidate(url: url))
    }

    func dismissCandidate() {
        setCandidate(nil)
    }

    func takeCandidate() -> ClipboardCandidate? {
        let selected = candidate
        setCandidate(nil)
        return selected
    }

    private func setCandidate(_ value: ClipboardCandidate?) {
        guard candidate != value else { return }
        candidate = value
        onChange?()
    }

    private static func isSupportedCandidate(_ url: URL) -> Bool {
        if url.scheme?.caseInsensitiveCompare(Klyx.urlScheme) == .orderedSame {
            return url.host?.caseInsensitiveCompare("install") == .orderedSame
        }
        let ext = url.pathExtension.lowercased()
        return ["ipa", "tipa"].contains(ext)
            && url.scheme?.lowercased() == "https"
            && SourceURLPolicy.isAllowed(url)
    }
}
