import SwiftUI

/// Text that never breaks a word in the wrong place (DesignDoc.md, section
/// 6): it wraps between words while its longest word fits, and breaks a word
/// at a syllable, with a hyphen, only where one is wider than the column
/// (`WSIEWordBreaks`). VoiceOver reads the plain text. Every title and dish
/// name goes through it; the design lint refuses `title` and `display` text
/// set another way.
///
/// It is one `Text` at every size, and only its string changes. The tour's
/// audit changes the text size while it looks, and says of a text swapped
/// for another that it cannot change size. The view learns the answer only
/// after the layout has placed the text, so a word too wide may be drawn
/// plain for a frame first. Its label is on only where VoiceOver must read
/// something other than the text drawn: a label on every text hid it from
/// the tour's contrast audit.
public struct WSIEWords: View {
    /// The width it asks for where its parent offers any.
    public nonisolated enum Ideal: Sendable {
        /// Its longest whole word: a neighbour gives way before a word breaks.
        case word
        /// Its longest syllable: it breaks words before a neighbour gives way.
        case piece
        /// All of it on one line, as plain text asks.
        case line
    }

    private let text: String
    private let style: WSIETextStyle
    private let color: Color
    private let ideal: Ideal
    private let isHeader: Bool
    private let spoken: String?
    private let id: String?
    @State private var breaks = false

    /// - Parameters:
    ///   - spoken: what VoiceOver reads where it needs more than `text`
    ///     ("Question 2. Hot or cold?").
    ///   - id: the accessibility identifier.
    public init(
        _ text: String,
        style: WSIETextStyle,
        color: Color = WSIEColor.textPrimary, // design-lint: allow the lint counts a call with no color as this one
        ideal: Ideal = .word,
        isHeader: Bool = false,
        spoken: String? = nil,
        id: String? = nil
    ) {
        self.text = text
        self.style = style
        self.color = color
        self.ideal = ideal
        self.isHeader = isHeader
        self.spoken = spoken
        self.id = id
    }

    public var body: some View {
        let shown = breaks ? WSIEWordBreaks.drawn(text) : text
        WSIEWordsLayout {
            Text(shown)
                .wsieText(style, color: color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(Text(verbatim: spoken ?? text), isEnabled: (spoken ?? text) != shown)
                .accessibilityAddTraits(isHeader ? .isHeader : [])
                .wsieIdentifier(id)
            measure(WSIEWordBreaks.words(text))
            switch ideal {
            case .word: EmptyView()
            case .piece: measure(WSIEWordBreaks.pieces(text))
            case .line: measure([text])
            }
            Color.clear
                .onGeometryChange(for: Bool.self) { $0.size.width > 0 } action: { breaks = $0 }
        }
    }

    /// Hidden text as wide as the widest of `parts`.
    private func measure(_ parts: [String]) -> some View {
        Text(verbatim: parts.joined(separator: "\n"))
            .wsieText(style) // design-lint: allow hidden text; it only measures
            .hidden()
    }
}

/// Whether a text must break a word. Pure, for tests.
nonisolated enum WSIEWordsSolver {
    /// Less than a pixel: a column as wide as the word, less what the
    /// arithmetic of a row loses, still holds it.
    private static let roundingError: CGFloat = 0.1

    static func breaks(longestWord: CGFloat, width: CGFloat) -> Bool {
        longestWord > width + roundingError
    }
}

/// Lays out `WSIEWords`: the text first, then hidden text it measures, then a
/// flag.
/// - The first hidden text is as wide as the longest whole word. The last is
///   as wide as the view asks to be when its parent offers any width; it may
///   be the same one.
/// - The flag is a point wide where the longest word is wider than the offered
///   width, and has no width where it fits. The string drawn does not change
///   the word's width, and no parent here offers a width that depends on it,
///   so the answer cannot flip back.
///
/// A width that is offered goes to the text as it is.
nonisolated struct WSIEWordsLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard proposal.width == nil else { return subviews[0].sizeThatFits(proposal) }
        let width = subviews[subviews.count - 2].sizeThatFits(.unspecified).width // design-lint: allow an index, not a size; owner design, until each child carries a LayoutValueKey role
        return CGSize(width: width, height: subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = proposal.width ?? bounds.width
        let breaks = WSIEWordsSolver.breaks(longestWord: subviews[1].sizeThatFits(.unspecified).width, width: width)
        for measure in subviews.dropFirst().dropLast() {
            measure.place(at: bounds.origin, anchor: .topLeading, proposal: .unspecified)
        }
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: width, height: nil))
        subviews[subviews.count - 1].place(
            at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: breaks ? 1 : 0, height: 1))
    }

    /// The text's own baselines, so a row can align on them. Any other guide
    /// stays implicit: a value here would make a stack or frame around the
    /// text line up on the text's own top or centre.
    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? {
        guard guide == .firstTextBaseline || guide == .lastTextBaseline else { return nil }
        let offered = ProposedViewSize(width: proposal.width ?? bounds.width, height: nil)
        return bounds.minY + subviews[0].dimensions(in: offered)[guide]
    }
}
