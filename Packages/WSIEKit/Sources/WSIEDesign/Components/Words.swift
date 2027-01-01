import SwiftUI

/// Text that never breaks a word in the wrong place (DesignDoc.md, section
/// 6): it wraps between words while its longest word fits, and breaks a word
/// at a syllable, with a hyphen, only where one is wider than the column
/// (`WSIEWordBreaks`). VoiceOver reads the plain text. Every title and dish
/// name goes through it; the design lint refuses `title` and `display` text
/// set another way.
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
        switch ideal {
        case .word:
            fitted
        case .piece, .line:
            WSIEWidestWordLayout {
                fitted
                measure(ideal == .piece ? WSIEWordBreaks.pieces(text) : [text])
            }
        }
    }

    @ViewBuilder private var fitted: some View {
        let drawn = WSIEWordBreaks.drawn(text)
        if drawn == text {
            whole
        } else {
            ViewThatFits(in: .horizontal) {
                whole
                label(drawn)
            }
        }
    }

    private var whole: some View {
        WSIEWidestWordLayout {
            label(text)
            measure(WSIEWordBreaks.words(text))
        }
    }

    private func label(_ shown: String) -> some View {
        Text(shown)
            .wsieText(style, color: color)
            .fixedSize(horizontal: false, vertical: true)
            .wsieSpoken(spoken ?? text, over: shown)
            .accessibilityAddTraits(isHeader ? .isHeader : [])
            .wsieIdentifier(id)
    }

    /// Hidden text as wide as the widest of `parts`.
    private func measure(_ parts: [String]) -> some View {
        Text(verbatim: parts.joined(separator: "\n"))
            .wsieText(style) // design-lint: allow hidden text; it only measures
            .hidden()
    }
}

private extension View {
    /// `accessibilityLabel` where VoiceOver must read something other than
    /// `shown`; otherwise the text keeps its own label. A label set on every
    /// text hid it from the tour's contrast audit.
    @ViewBuilder func wsieSpoken(_ spoken: String, over shown: String) -> some View {
        if spoken == shown {
            self
        } else {
            accessibilityLabel(spoken)
        }
    }
}

/// Lays out its first view, and asks for the ideal width of its second, a
/// hidden measure, where the parent offers any width. A width that is offered
/// goes to the first view as it is.
nonisolated struct WSIEWidestWordLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard proposal.width == nil else { return subviews[0].sizeThatFits(proposal) }
        let width = subviews[1].sizeThatFits(ProposedViewSize(width: nil, height: nil)).width
        return CGSize(width: width, height: subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let offered = ProposedViewSize(width: proposal.width ?? bounds.width, height: nil)
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: offered)
        subviews[1].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: nil, height: nil))
    }

    /// The first view's own baselines, so a row can align on them. Any other
    /// guide stays implicit: a value here would make a stack or frame around
    /// the text line up on the text's own top or centre.
    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? {
        guard guide == .firstTextBaseline || guide == .lastTextBaseline else { return nil }
        let offered = ProposedViewSize(width: proposal.width ?? bounds.width, height: nil)
        return bounds.minY + subviews[0].dimensions(in: offered)[guide]
    }
}
