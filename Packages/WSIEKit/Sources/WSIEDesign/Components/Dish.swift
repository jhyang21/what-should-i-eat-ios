import SwiftUI

/// The top of the reveal answer card: glyph, eyebrow (`CUISINE · FORMAT`),
/// dish name, native name, reason line and diet note. Each part arrives at
/// its time on the reveal timeline.
public struct WSIEDishCard: View {
    private let art: WSIEDishArt
    private let eyebrow: String
    private let name: String
    private let nativeName: String?
    private let reason: String
    private let diet: WSIEDietNote?
    private let timeline: WSIERevealTimeline
    private let isRevealed: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// - Parameters:
    ///   - timeline: build with the dish's topping count; pass
    ///     `growsPlacemat: false` for a refine.
    ///   - isRevealed: false draws nothing but the placemat's space; turning
    ///     it true plays the reveal. Pass true for a still card.
    public init(
        art: WSIEDishArt,
        eyebrow: String,
        name: String,
        nativeName: String? = nil,
        reason: String,
        diet: WSIEDietNote? = nil,
        timeline: WSIERevealTimeline,
        isRevealed: Bool
    ) {
        self.art = art
        self.eyebrow = eyebrow
        self.name = name
        self.nativeName = nativeName
        self.reason = reason
        self.diet = diet
        self.timeline = timeline
        self.isRevealed = isRevealed
    }

    public var body: some View {
        VStack(spacing: WSIESpace.s3) {
            WSIEDishGlyph(art, size: WSIEAdaptive.revealGlyphSize(dynamicTypeSize), timeline: timeline, isRevealed: isRevealed)

            Text(eyebrow)
                .wsieText(WSIEType.eyebrow, color: WSIEColor.textSecondary)
                .wsieRevealStep(.text(.eyebrow), of: timeline, isRevealed: isRevealed)

            VStack(spacing: WSIESpace.s1) {
                WSIEWords(name, style: WSIEType.display)
                if let nativeName {
                    Text(nativeName)
                        .wsieText(WSIEType.callout, color: WSIEColor.textSecondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .wsieRevealStep(.text(.name), of: timeline, isRevealed: isRevealed)

            WSIEReasonLine(reason)
                .wsieRevealStep(.text(.reason), of: timeline, isRevealed: isRevealed)

            if let diet {
                diet
                    .wsieRevealStep(.text(.diet), of: timeline, isRevealed: isRevealed)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
}

/// Why this dish: one `body` line. Never truncated.
public struct WSIEReasonLine: View {
    private let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .wsieText(WSIEType.body)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One "Or maybe" alternative. Tap swaps it with the main dish.
public nonisolated struct WSIEAlternative: Identifiable, Sendable, Hashable {
    public let id: String
    public let art: WSIEDishArt
    public let name: String
    /// The cuisine name, or "Wildcard" for the wildcard tile.
    public let detail: String
    public let isWildcard: Bool

    /// Tells two tiles of one cuisine apart in the audit (DesignDoc.md,
    /// section 9, shared keys).
    var detailID: String { "alternative.detail.\(id)" }

    /// The tile side by side with the others, and as a row across the page:
    /// the tour checks that tiles side by side are one height.
    static let tileID = "alternative.tile"
    static let rowID = "alternative.row"

    public init(id: String, art: WSIEDishArt, name: String, detail: String, isWildcard: Bool = false) {
        self.id = id
        self.art = art
        self.name = name
        self.detail = detail
        self.isWildcard = isWildcard
    }
}

/// An alternative tile: glyph, name, cuisine (or the Wildcard eyebrow).
/// VoiceOver: "Beef pho, Vietnamese. Swap." Built by `WSIEAlternativeTiles`,
/// which says how it is drawn.
public struct WSIEAlternativeTile: View {
    /// `tile`: the glyph above the words, as tall as its row. `row`: the
    /// glyph beside them, across the page.
    nonisolated enum Form: Sendable { case tile, row }

    private let alternative: WSIEAlternative
    private let form: Form
    private let actionLabel: String
    private let action: () -> Void

    /// - Parameter actionLabel: the verb VoiceOver reads last ("Swap").
    init(_ alternative: WSIEAlternative, form: Form, actionLabel: String, action: @escaping () -> Void) {
        self.alternative = alternative
        self.form = form
        self.actionLabel = actionLabel
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Group {
                switch form {
                case .row:
                    HStack(spacing: WSIESpace.s3) {
                        WSIEDishGlyph(alternative.art, size: WSIESize.glyphInline)
                        words(alignment: .leading)
                        Spacer(minLength: 0)
                    }
                case .tile:
                    VStack(spacing: WSIESpace.s1) {
                        WSIEDishGlyph(alternative.art, size: WSIESize.glyphTile)
                        words(alignment: .center)
                    }
                }
            }
            .padding(WSIESpace.s2)
            .frame(
                maxWidth: .infinity, minHeight: WSIESize.minTapTarget, maxHeight: form == .tile ? .infinity : nil,
                alignment: form == .tile ? .top : .center)
        }
        .buttonStyle(WSIEPressStyle(.card(radius: WSIERadius.tile, isSelected: false)))
        .accessibilityLabel("\(alternative.name), \(alternative.detail). \(actionLabel)")
        .accessibilityIdentifier(form == .tile ? WSIEAlternative.tileID : WSIEAlternative.rowID)
    }

    private func words(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            WSIEWords(alternative.name, style: WSIEType.callout, ideal: .piece)
            WSIEWords(
                alternative.detail,
                style: alternative.isWildcard ? WSIEType.eyebrow : WSIEType.footnote,
                color: alternative.isWildcard ? WSIEColor.accentText : WSIEColor.textSecondary,
                ideal: .piece, id: alternative.detailID)
        }
        .multilineTextAlignment(alignment == .center ? .center : .leading)
    }
}

/// The "Or maybe" tiles: side by side at one height, or a list of rows at
/// accessibility sizes and wherever a syllable is wider than its tile
/// (DesignDoc.md, section 2, Alternative tile).
public struct WSIEAlternativeTiles<Tile: View>: View {
    private let alternatives: [WSIEAlternative]
    private let actionLabel: String
    private let onSwap: (WSIEAlternative) -> Void
    private let decorate: (WSIEAlternative, WSIEAlternativeTile) -> Tile
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// - Parameter decorate: what a screen adds to each tile, such as the
    ///   report that it was seen.
    public init(
        _ alternatives: [WSIEAlternative], actionLabel: String, onSwap: @escaping (WSIEAlternative) -> Void,
        @ViewBuilder decorate: @escaping (WSIEAlternative, WSIEAlternativeTile) -> Tile
    ) {
        self.alternatives = alternatives
        self.actionLabel = actionLabel
        self.onSwap = onSwap
        self.decorate = decorate
    }

    public var body: some View {
        if WSIEAdaptive.usesAccessibilityLayout(dynamicTypeSize) {
            rows
        } else {
            ViewThatFits(in: .horizontal) {
                WSIEEqualColumns(spacing: WSIESpace.s3) { tiles(.tile) }
                rows
            }
        }
    }

    private var rows: some View {
        VStack(spacing: WSIESpace.s3) { tiles(.row) }
    }

    private func tiles(_ form: WSIEAlternativeTile.Form) -> some View {
        ForEach(alternatives) { alternative in
            decorate(alternative, WSIEAlternativeTile(alternative, form: form, actionLabel: actionLabel) {
                onSwap(alternative)
            })
        }
    }
}

public extension WSIEAlternativeTiles where Tile == WSIEAlternativeTile {
    init(_ alternatives: [WSIEAlternative], actionLabel: String, onSwap: @escaping (WSIEAlternative) -> Void) {
        self.init(alternatives, actionLabel: actionLabel, onSwap: onSwap) { $1 }
    }
}

/// Views side by side, all as wide as each other and as tall as the tallest.
/// It asks for the width that gives every one its ideal.
nonisolated struct WSIEEqualColumns: Layout {
    let spacing: CGFloat

    /// The width of each of `count` columns across `width`.
    static func column(width: CGFloat, count: Int, spacing: CGFloat) -> CGFloat {
        count == 0 ? 0 : max(0, (width - spacing * CGFloat(count - 1)) / CGFloat(count))
    }

    /// The width at which every column is as wide as the widest of `ideals`.
    static func idealWidth(_ ideals: [CGFloat], spacing: CGFloat) -> CGFloat {
        guard let widest = ideals.max() else { return 0 }
        return widest * CGFloat(ideals.count) + spacing * CGFloat(ideals.count - 1)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? Self.idealWidth(
            subviews.map { $0.sizeThatFits(ProposedViewSize(width: nil, height: nil)).width }, spacing: spacing)
        let offer = ProposedViewSize(width: Self.column(width: width, count: subviews.count, spacing: spacing), height: nil)
        return CGSize(width: width, height: subviews.map { $0.sizeThatFits(offer).height }.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let column = Self.column(width: bounds.width, count: subviews.count, spacing: spacing)
        for (index, subview) in subviews.enumerated() {
            subview.place(
                at: CGPoint(x: bounds.minX + (column + spacing) * CGFloat(index), y: bounds.minY), anchor: .topLeading,
                proposal: ProposedViewSize(width: column, height: bounds.height))
        }
    }
}
