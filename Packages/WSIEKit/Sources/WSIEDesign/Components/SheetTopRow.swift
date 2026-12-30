import SwiftUI

/// The top of a sheet: its title, which carries the ready id as the first
/// element below the status bar, and the way out. The way out sits at the
/// trailing edge while the title's longest word fits beside it, and on a line
/// of its own under the title when it does not (DesignDoc.md, section 2,
/// Sheet top row).
public struct WSIESheetTopRow: View {
    private let title: String
    private let readyID: String
    private let closeTitle: String
    private let closeID: String
    private let close: () -> Void

    public init(title: String, readyID: String, closeTitle: String, closeID: String, close: @escaping () -> Void) {
        self.title = title
        self.readyID = readyID
        self.closeTitle = closeTitle
        self.closeID = closeID
        self.close = close
    }

    public var body: some View {
        WSIETitleRow {
            WSIEWords(title, style: WSIEType.title, isHeader: true, id: readyID)
            WSIETextButton(closeTitle, action: close)
                .accessibilityIdentifier(closeID)
        }
    }
}

/// Whether a title and the button after it share a line. Pure, for tests.
nonisolated enum WSIETitleRowSolver {
    /// The width left for the title beside a button `button` wide, or nil
    /// when `longestWord` does not fit in it.
    static func titleWidth(longestWord: CGFloat, button: CGFloat, width: CGFloat, spacing: CGFloat) -> CGFloat? {
        let rest = width - button - spacing
        return longestWord <= rest ? rest : nil
    }
}

/// Lays out a title and one button. One layout at every size, as in
/// `WSIETopBar`: the audit changes the text size while it looks, and a view
/// swapped for another then loses its element.
nonisolated struct WSIETitleRow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        solve(subviews, width: proposal.width).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = solve(subviews, width: bounds.width).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: frame.width, height: nil))
        }
    }

    private func solve(_ subviews: Subviews, width offered: CGFloat?) -> (size: CGSize, frames: [CGRect]) {
        let free = ProposedViewSize(width: nil, height: nil)
        let longestWord = subviews[0].sizeThatFits(free).width
        let button = subviews[1].sizeThatFits(free)
        let spacing = WSIESpace.s3
        let width = offered.flatMap { $0.isFinite ? $0 : nil } ?? (longestWord + spacing + button.width)
        guard let titleWidth = WSIETitleRowSolver.titleWidth(
            longestWord: longestWord, button: button.width, width: width, spacing: spacing)
        else {
            let title = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil))
            let below = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil))
            let top = title.height + spacing
            return (CGSize(width: width, height: top + below.height),
                    [CGRect(x: 0, y: 0, width: width, height: title.height),
                     CGRect(x: 0, y: top, width: below.width, height: below.height)])
        }
        let offer = ProposedViewSize(width: titleWidth, height: nil)
        let title = subviews[0].sizeThatFits(offer)
        let titleBaseline = subviews[0].dimensions(in: offer)[.firstTextBaseline]
        let buttonBaseline = subviews[1].dimensions(in: free)[.firstTextBaseline]
        let baseline = max(titleBaseline, buttonBaseline)
        let titleTop = baseline - titleBaseline
        let buttonTop = baseline - buttonBaseline
        return (CGSize(width: width, height: max(titleTop + title.height, buttonTop + button.height)),
                [CGRect(x: 0, y: titleTop, width: titleWidth, height: title.height),
                 CGRect(x: width - button.width, y: buttonTop, width: button.width, height: button.height)])
    }
}
