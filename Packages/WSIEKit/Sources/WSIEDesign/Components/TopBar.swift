import SwiftUI

/// Where each button of a top bar goes. Pure, for tests.
public nonisolated enum WSIETopBarSolver {
    /// One row, the first button at the leading edge and the rest together
    /// at the trailing edge; nil when the one-line sizes do not fit `width`.
    public static func row(oneLine sizes: [CGSize], width: CGFloat, spacing: CGFloat) -> WSIEFlowSolver.Result? {
        let packed = WSIEFlowSolver.solve(sizes: sizes, maxWidth: .infinity, spacing: spacing, lineSpacing: spacing,
                                          alignment: .center)
        guard packed.size.width <= width else { return nil }
        guard width.isFinite else { return packed }
        let slack = width - packed.size.width
        let origins = packed.origins.enumerated().map { index, origin in
            CGPoint(x: index == 0 ? origin.x : origin.x + slack, y: origin.y)
        }
        return WSIEFlowSolver.Result(origins: origins, size: CGSize(width: width, height: packed.size.height))
    }

    /// The first button on a line of its own, the rest wrapping below it.
    public static func stacked(sizes: [CGSize], width: CGFloat, spacing: CGFloat) -> WSIEFlowSolver.Result {
        guard let first = sizes.first else { return WSIEFlowSolver.Result(origins: [], size: .zero) }
        let rest = WSIEFlowSolver.solve(sizes: Array(sizes.dropFirst()), maxWidth: width, spacing: spacing,
                                        lineSpacing: spacing)
        let top = first.height + spacing
        return WSIEFlowSolver.Result(
            origins: [.zero] + rest.origins.map { CGPoint(x: $0.x, y: $0.y + top) },
            size: CGSize(width: width.isFinite ? width : max(first.width, rest.size.width),
                         height: rest.origins.isEmpty ? first.height : top + rest.size.height)
        )
    }
}

/// The text buttons at the top of a screen (DesignDoc.md, section 2, Top
/// bar). Give it buttons only, the leading one first; a `Spacer` would count
/// as a button. It fills the width its parent offers.
public nonisolated struct WSIETopBar: Layout {
    public init() {}

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        solve(subviews, width: proposal.width ?? .infinity).result.size
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (sizes, result) = solve(subviews, width: bounds.width)
        WSIEFlowLayout.place(subviews, sizes: sizes, at: result.origins, in: bounds)
    }

    private func solve(_ subviews: Subviews, width: CGFloat) -> (sizes: [CGSize], result: WSIEFlowSolver.Result) {
        let oneLine = subviews.map { $0.sizeThatFits(ProposedViewSize(width: nil, height: nil)) }
        if let row = WSIETopBarSolver.row(oneLine: oneLine, width: width, spacing: WSIESpace.s2) {
            return (oneLine, row)
        }
        let wrapped = WSIEFlowLayout.sizes(of: subviews, maxWidth: width)
        return (wrapped, WSIETopBarSolver.stacked(sizes: wrapped, width: width, spacing: WSIESpace.s2))
    }
}
