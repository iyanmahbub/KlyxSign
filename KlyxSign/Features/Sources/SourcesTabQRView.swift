// SPDX-License-Identifier: AGPL-3.0-or-later
// QRCodeMatrix renderer (plain SwiftUI rectangles; no CoreImage in Features).

import KlyxShared
import SwiftUI

/// Renders a `QRCodeMatrix` with plain SwiftUI rectangles (no CoreImage in Features).
struct QRMatrixView: View {
    let matrix: QRCodeMatrix

    var body: some View {
        Canvas { context, size in
            let modules = matrix.modules
            guard !modules.isEmpty else { return }
            let cell = size.width / CGFloat(modules.count)
            for (rowIndex, row) in modules.enumerated() {
                for (colIndex, value) in row.enumerated() where value {
                    let rect = CGRect(x: CGFloat(colIndex) * cell,
                                      y: CGFloat(rowIndex) * cell,
                                      width: cell + 0.5,
                                      height: cell + 0.5)
                    context.fill(Path(rect), with: .color(.black))
                }
            }
        }
        .background(Color.white)
        .accessibilityHidden(true)
    }
}
