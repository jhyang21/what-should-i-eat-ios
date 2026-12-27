import SwiftUI

/// Two or three views of one screen: Saved and History on Meals
/// (DesignDoc.md, Segmented control). Each segment is a 44 pt button; the
/// selected one carries the `selected` fill, an `onSelected` label and a
/// leading checkmark, so color is never alone, and VoiceOver hears a button
/// with the selected trait and its place, "1 of 2", as the system segmented
/// picker reads. The segments sit side by side at equal widths while the
/// widest label fits its share on one line; otherwise they stack, full
/// width, and labels wrap between words (`WSIESegmentLayout`). A change of
/// selection fades the fill over `tap`.
public struct WSIESegmentedControl<Value: Hashable>: View {
    private let selection: Binding<Value>
    private let options: [(value: Value, label: String)]
    private let identifier: String
    @Environment(\.displayScale) private var displayScale

    /// - Parameters:
    ///   - options: two or three, in reading order; any other count stops
    ///     the app (DesignDoc.md, Segmented control).
    ///   - identifier: set on the group; each segment gets
    ///     `WSIESegmentState.identifier(identifier, position:)`, counted from 1.
    public init(selection: Binding<Value>, options: [(value: Value, label: String)], identifier: String) {
        precondition(WSIESegmentState.counts.contains(options.count),
                     "WSIESegmentedControl takes \(WSIESegmentState.counts) options, not \(options.count)")
        self.selection = selection
        self.options = options
        self.identifier = identifier
    }

    public var body: some View {
        WSIESegmentLayout(spacing: WSIESpace.s2, scale: displayScale) {
            ForEach(Array(options.enumerated()), id: \.offset) { entry in
                WSIESegment(
                    label: entry.element.label,
                    isSelected: entry.element.value == selection.wrappedValue,
                    position: WSIESegmentState.position(entry.offset + 1, of: options.count)
                ) {
                    selection.wrappedValue = entry.element.value
                }
                .accessibilityIdentifier(WSIESegmentState.identifier(identifier, position: entry.offset + 1))
            }
        }
        .padding(WSIESpace.s1)
        .background(WSIEColor.surfaceSunken, in: RoundedRectangle(cornerRadius: WSIERadius.button, style: .continuous))
        .wsieAnimation(.tap, value: selection.wrappedValue)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }
}

private struct WSIESegment: View {
    let label: String
    let isSelected: Bool
    let position: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: WSIESpace.s1) {
                // Every segment keeps the check's room on both sides, so its
                // width, and with it the row-or-stack choice, stays the same
                // when the selection moves, and every label sits centred.
                WSIESymbol(WSIEIcon.check, style: WSIEType.callout, color: WSIEColor.onSelected)
                    .opacity(isSelected ? 1 : 0)
                Text(label)
                    .wsieText(WSIEType.callout, color: isSelected ? WSIEColor.onSelected : WSIEColor.textPrimary)
                    .multilineTextAlignment(.center)
                WSIESymbol(WSIEIcon.check, style: WSIEType.callout, color: WSIEColor.onSelected)
                    .opacity(0)
            }
            .padding(.horizontal, WSIESpace.s3)
            .frame(maxWidth: .infinity, minHeight: WSIESize.minTapTarget)
        }
        .buttonStyle(WSIEPressStyle(.segment(isSelected: isSelected)))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(Text(position))
    }
}

/// Segments side by side at equal widths while the widest one's one-line
/// width fits its share of the row (`WSIESegmentSolver`); otherwise one
/// above another at the full width, where a label wraps between words.
/// A fit rule, not the size switch of `WSIEAdaptive`. Equal shares sized
/// from the widest label keep any label from wrapping, or breaking inside
/// a word, in the row. With no width proposed it asks for the row's
/// width; given one, it takes all of it.
nonisolated struct WSIESegmentLayout: Layout {
    let spacing: CGFloat
    /// The display scale, to round widths up to whole pixels.
    let scale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = idealWidths(subviews)
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
            ?? WSIESegmentSolver.rowWidth(ideal, spacing: spacing)
        return frames(width: width, ideal: ideal, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let plan = frames(width: bounds.width, ideal: idealWidths(subviews), subviews: subviews)
        for (subview, frame) in zip(subviews, plan.frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func idealWidths(_ subviews: Subviews) -> [CGFloat] {
        subviews.map { WSIESegmentSolver.roundedUp($0.sizeThatFits(.unspecified).width, scale: scale) }
    }

    private func frames(width: CGFloat, ideal: [CGFloat], subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        if WSIESegmentSolver.fitsInRow(ideal, spacing: spacing, width: width) {
            let share = WSIESegmentSolver.share(count: subviews.count, spacing: spacing, width: width)
            let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: share, height: nil)).height }.max() ?? 0
            let frames = subviews.indices.map { index in
                CGRect(x: CGFloat(index) * (share + spacing), y: 0, width: share, height: height)
            }
            return (frames, CGSize(width: width, height: height))
        }
        var frames: [CGRect] = []
        var y: CGFloat = 0
        for subview in subviews {
            let height = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            frames.append(CGRect(x: 0, y: y, width: width, height: height))
            y += height + spacing
        }
        return (frames, CGSize(width: width, height: max(0, y - spacing)))
    }
}

/// The row-or-stack choice of `WSIESegmentLayout`. Pure, for tests.
nonisolated enum WSIESegmentSolver {
    /// The narrowest row in which every segment gets the widest one's width.
    static func rowWidth(_ ideal: [CGFloat], spacing: CGFloat) -> CGFloat {
        (ideal.max() ?? 0) * CGFloat(ideal.count) + spacing * CGFloat(ideal.count - 1)
    }

    static func fitsInRow(_ ideal: [CGFloat], spacing: CGFloat, width: CGFloat) -> Bool {
        rowWidth(ideal, spacing: spacing) <= width
    }

    /// `width` rounded up to whole pixels, so a share equal to the widest
    /// segment cannot fall a fraction short and wrap its label.
    static func roundedUp(_ width: CGFloat, scale: CGFloat) -> CGFloat {
        (width * scale).rounded(.up) / scale
    }

    /// Each segment's width in a row of `width`.
    static func share(count: Int, spacing: CGFloat, width: CGFloat) -> CGFloat {
        (width - spacing * CGFloat(count - 1)) / CGFloat(count)
    }
}

/// What the tour and VoiceOver read on a segmented control. The tour's
/// `TourChecks.mealsParts` checks these on the gallery's meals page.
public nonisolated enum WSIESegmentState {
    /// How many segments a control may have (DesignDoc.md, Segmented
    /// control): one is not a choice, and Meals needs two. No gallery
    /// state shows four, so none is allowed. Owner: the design module;
    /// widen it only with a gallery state that shows the new count.
    public static let counts = 2...3 // design-lint: allow a count of segments, not a size
    public static let positionJoin = " of "
    public static let identifierJoin = "."

    /// A segment's place, "1 of 2", read as its accessibility value.
    public static func position(_ position: Int, of count: Int) -> String {
        "\(position)\(positionJoin)\(count)"
    }

    /// A segment's accessibility identifier: the control's, then its place.
    public static func identifier(_ control: String, position: Int) -> String {
        "\(control)\(identifierJoin)\(position)"
    }
}
