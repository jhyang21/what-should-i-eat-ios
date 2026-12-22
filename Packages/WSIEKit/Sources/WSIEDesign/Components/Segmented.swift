import SwiftUI

/// Two or three views of one screen: Saved and History on Meals
/// (DesignDoc.md, Segmented control). Each segment is a 44 pt button; the
/// selected one carries the `selected` fill, an `onSelected` label and a
/// leading checkmark, so color is never alone, and VoiceOver hears a button
/// with the selected trait and its place, "1 of 2", as the system segmented
/// picker reads. The segments sit side by side while every label fits on
/// one line; otherwise they stack, full width, and labels wrap between
/// words, never truncate. A change of selection fades the fill over `tap`.
public struct WSIESegmentedControl<Value: Hashable>: View {
    private let selection: Binding<Value>
    private let options: [(value: Value, label: String)]
    private let identifier: String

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
        ViewThatFits(in: .horizontal) {
            HStack(spacing: WSIESpace.s1) { segments }
            VStack(spacing: WSIESpace.s1) { segments }
        }
        .padding(WSIESpace.s1)
        .background(WSIEColor.surfaceSunken, in: RoundedRectangle(cornerRadius: WSIERadius.button, style: .continuous))
        .wsieAnimation(.tap, value: selection.wrappedValue)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }

    private var segments: some View {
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
}

private struct WSIESegment: View {
    let label: String
    let isSelected: Bool
    let position: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: WSIESpace.s1) {
                if isSelected {
                    WSIESymbol(WSIEIcon.check, style: WSIEType.callout, color: WSIEColor.onSelected)
                }
                Text(label)
                    .wsieText(WSIEType.callout, color: isSelected ? WSIEColor.onSelected : WSIEColor.textPrimary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, WSIESpace.s3)
            .frame(maxWidth: .infinity, minHeight: WSIESize.minTapTarget)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: WSIERadius.button, style: .continuous)
                        .fill(WSIEColor.selected)
                }
            }
        }
        .buttonStyle(WSIEPressStyle(.plain))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(Text(position))
    }
}

/// What the tour and VoiceOver read on a segmented control. The tour's
/// `TourChecks.segmentedControls` checks these on the gallery's meals page.
public nonisolated enum WSIESegmentState {
    /// How many segments a control may have (DesignDoc.md, Segmented
    /// control): one is not a choice, and Meals needs two. No gallery
    /// state shows four, so none is allowed. Owner: the design module;
    /// widen it only with a gallery state that shows the new count.
    public static let counts = 2...3 // design-lint: allow a count of segments, not a size
    public static let positionJoin = " of "

    /// A segment's place, "1 of 2", read as its accessibility value.
    public static func position(_ position: Int, of count: Int) -> String {
        "\(position)\(positionJoin)\(count)"
    }

    /// A segment's accessibility identifier: the control's, then its place.
    public static func identifier(_ control: String, position: Int) -> String {
        "\(control).\(position)"
    }
}
