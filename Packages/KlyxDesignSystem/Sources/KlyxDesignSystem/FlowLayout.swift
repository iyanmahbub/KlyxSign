//
//  FlowLayout.swift
//  KlyxDesignSystem
//
//  A wrapping flow layout (iOS 16 `Layout`) that keeps Dynamic Type AX 1–5 usable:
//  pill rows and chip clouds re-wrap instead of clipping or scrolling sideways.
//  Height animates when the line count changes.
//

import SwiftUI

public struct FlowLayout: Layout {
    public var alignment: Alignment
    public var spacing: CGFloat

    public init(alignment: Alignment = .leading, spacing: CGFloat = 8) {
        self.alignment = alignment
        self.spacing = spacing
    }

    public func sizeThatFits(proposal: ProposedViewSize,
                             subviews: Subviews,
                             cache: inout ()) -> CGSize {
        let rows = computeRows(proposal: proposal, subviews: subviews)
        let height = rows.reduce(CGFloat.zero) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
        let widest = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? widest, height: height)
    }

    public func placeSubviews(in bounds: CGRect,
                              proposal: ProposedViewSize,
                              subviews: Subviews,
                              cache: inout ()) {
        let rows = computeRows(proposal: ProposedViewSize(width: bounds.width, height: bounds.height),
                               subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            switch alignment {
            case .center: x += (bounds.width - row.width) / 2
            case .trailing, .topTrailing, .bottomTrailing: x += bounds.width - row.width
            default: break
            }
            for item in row.items {
                subviews[item.index].place(at: CGPoint(x: x, y: y + (row.height - item.size.height) / 2),
                                           proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct RowItem {
        let index: Int
        let size: CGSize
    }

    private struct Row {
        var items: [RowItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(proposal: ProposedViewSize,
                             subviews: Subviews) -> [Row] {
        let maxWidth = proposal.width ?? .infinity
        var rows: [Row] = []
        var current = Row()

        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needsNewRow = !current.items.isEmpty
                && current.width + spacing + size.width > maxWidth
            if needsNewRow {
                rows.append(current)
                current = Row()
            }
            if !current.items.isEmpty {
                current.width += spacing
            }
            current.items.append(RowItem(index: index, size: size))
            current.width += size.width
            current.height = max(current.height, size.height)
        }
        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }
}
