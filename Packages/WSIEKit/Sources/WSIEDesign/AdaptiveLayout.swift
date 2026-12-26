import SwiftUI

// The one place that decides when a screen switches to its accessibility-size
// layout (DesignDoc.md, section 6). Screens use these helpers instead of
// testing Dynamic Type themselves. WSIETopBar goes by width instead.

public nonisolated enum WSIEAdaptive {
    /// True at AX1 and above: pairs stack, chips wrap, tiles become rows,
    /// the pinned button scrolls with the content.
    public static func usesAccessibilityLayout(_ size: DynamicTypeSize) -> Bool {
        size.isAccessibilitySize
    }

    /// The reveal glyph: hero size normally, tile size at accessibility sizes
    /// so the name and reason come first.
    public static func revealGlyphSize(_ size: DynamicTypeSize) -> CGFloat {
        usesAccessibilityLayout(size) ? WSIESize.glyphTile : WSIESize.glyphHero
    }

    /// Answer-card glyphs drop to inline size when the pair stacks.
    public static func answerGlyphSize(_ size: DynamicTypeSize) -> CGFloat {
        usesAccessibilityLayout(size) ? WSIESize.glyphInline : WSIESize.glyphTile
    }
}

/// A row that becomes a column at accessibility sizes.
public struct WSIEAdaptiveStack<Content: View>: View {
    private let horizontalAlignment: HorizontalAlignment
    private let verticalAlignment: VerticalAlignment
    private let spacing: CGFloat
    private let content: Content
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(
        horizontalAlignment: HorizontalAlignment = .leading,
        verticalAlignment: VerticalAlignment = .center,
        spacing: CGFloat = WSIESpace.s3,
        @ViewBuilder content: () -> Content
    ) {
        self.horizontalAlignment = horizontalAlignment
        self.verticalAlignment = verticalAlignment
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        let layout = WSIEAdaptive.usesAccessibilityLayout(dynamicTypeSize)
            ? AnyLayout(VStackLayout(alignment: horizontalAlignment, spacing: spacing))
            : AnyLayout(HStackLayout(alignment: verticalAlignment, spacing: spacing))
        layout { content }
    }
}

/// Where each item of a wrapping row goes. Pure, for tests.
public nonisolated enum WSIEFlowSolver {
    public nonisolated struct Result: Sendable, Equatable {
        public let origins: [CGPoint]
        public let size: CGSize
    }

    /// Where an item shorter than its line sits.
    public nonisolated enum LineAlignment: Sendable {
        /// Tiles whose labels may wrap to different heights: the glyphs
        /// stay in a row.
        case top
        /// One line of mixed parts, such as a provider's rating art, review
        /// count and a logo with a tall tap area (WSIEYelpAttribution).
        case center
    }

    /// Places items left to right, starting a new line when the next item
    /// would pass `maxWidth`. An item wider than `maxWidth` gets a line alone.
    public static func solve(
        sizes: [CGSize], maxWidth: CGFloat, spacing: CGFloat, lineSpacing: CGFloat,
        alignment: LineAlignment = .top
    ) -> Result {
        var origins: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var lineStart = 0
        var width: CGFloat = 0
        func endLine() {
            if alignment == .center {
                for index in lineStart..<origins.count {
                    origins[index].y += (lineHeight - sizes[index].height) / 2 // design-lint: allow halving the gap, not a size
                }
            }
            lineStart = origins.count
        }
        for size in sizes {
            if x > 0, x + size.width > maxWidth {
                endLine()
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            width = max(width, x + size.width)
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        endLine()
        return Result(origins: origins, size: CGSize(width: width, height: sizes.isEmpty ? 0 : y + lineHeight))
    }
}

/// A wrapping row: refine chips at accessibility sizes, So far stickers.
///
/// The chip rule (DesignDoc.md, section 6): a chip or sticker label never
/// breaks inside a word. Each item gets its ideal width up to the row; one
/// wider than the row takes a line of its own and wraps between words. So the
/// flow must get the whole row: a sibling beside it narrows every line until
/// a short word splits ("Noodle / s" in the So far row at AX3, screenshots run
/// 48708700729). Put siblings above or below it at accessibility sizes
/// (`WSIEAdaptiveStack`).
public nonisolated struct WSIEFlowLayout: Layout {
    public var spacing: CGFloat
    public var lineSpacing: CGFloat
    public var alignment: WSIEFlowSolver.LineAlignment

    /// Items and lines `s2` apart.
    public init() {
        self.init(spacing: WSIESpace.s2, lineSpacing: WSIESpace.s2)
    }

    public init(spacing: CGFloat, lineSpacing: CGFloat, alignment: WSIEFlowSolver.LineAlignment = .top) {
        self.spacing = spacing
        self.lineSpacing = lineSpacing
        self.alignment = alignment
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        return WSIEFlowSolver.solve(
            sizes: Self.sizes(of: subviews, maxWidth: maxWidth),
            maxWidth: maxWidth, spacing: spacing, lineSpacing: lineSpacing, alignment: alignment
        ).size
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = Self.sizes(of: subviews, maxWidth: bounds.width)
        let result = WSIEFlowSolver.solve(sizes: sizes, maxWidth: bounds.width, spacing: spacing,
                                          lineSpacing: lineSpacing, alignment: alignment)
        Self.place(subviews, sizes: sizes, at: result.origins, in: bounds)
    }

    static func place(_ subviews: Subviews, sizes: [CGSize], at origins: [CGPoint], in bounds: CGRect) {
        for (index, subview) in subviews.enumerated() {
            let origin = origins[index]
            subview.place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                anchor: .topLeading,
                proposal: ProposedViewSize(sizes[index])
            )
        }
    }

    static func sizes(of subviews: Subviews, maxWidth: CGFloat) -> [CGSize] {
        subviews.map { subview in
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            return CGSize(width: min(size.width, maxWidth), height: size.height)
        }
    }
}
