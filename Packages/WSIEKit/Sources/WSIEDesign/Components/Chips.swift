import SwiftUI

/// One chip in a row.
public nonisolated struct WSIEChipItem: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    /// nil for a one-shot chip ("Lighter"); true or false for a toggle ("Open now").
    public let isSelected: Bool?

    public init(id: String, title: String, isSelected: Bool? = nil) {
        self.id = id
        self.title = title
        self.isSelected = isSelected
    }
}

/// A refine chip. A one-shot chip keeps its label after a tap and never
/// spins; the result area shows the change. A selected toggle chip shows a
/// checkmark as well as the `selected` fill, so color is never alone, and
/// VoiceOver hears a toggle with its state, "On" or "Off".
public struct WSIEChip: View {
    private let item: WSIEChipItem
    private let action: () -> Void

    public init(_ item: WSIEChipItem, action: @escaping () -> Void) {
        self.item = item
        self.action = action
    }

    public var body: some View {
        let selected = item.isSelected == true
        Button(action: action) {
            WSIEChipLabelLayout() {
                HStack(spacing: WSIESpace.s1) {
                    if selected {
                        WSIESymbol(WSIEIcon.check, style: WSIEType.callout, color: WSIEColor.onSelected)
                    }
                    Text(item.title)
                        .wsieText(WSIEType.callout, color: selected ? WSIEColor.onSelected : WSIEColor.textPrimary)
                }
            }
            .padding(.horizontal, WSIESpace.s4)
            .frame(minHeight: WSIESize.chipHeight)
        }
        .buttonStyle(WSIEPressStyle(.chip(isSelected: selected)))
        .accessibilityAddTraits(WSIEChipState.traits(isOn: item.isSelected))
        .wsieAccessibilityValue(WSIEChipState.value(isOn: item.isSelected))
    }
}

/// The space above and below a chip's label. Pure, for tests.
nonisolated enum WSIEChipLabelInset {
    /// None on one line, so `chipHeight`, or the line where it is taller,
    /// sets the chip's height; `s2` once the label wraps, so its lines stay
    /// clear of the chip's edges.
    static func vertical(height: CGFloat, oneLine: CGFloat) -> CGFloat {
        height > oneLine ? WSIESpace.s2 : 0
    }
}

/// A chip's label with `WSIEChipLabelInset` above and below it. Takes one
/// subview.
nonisolated struct WSIEChipLabelLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let label = subviews.first else { return .zero }
        let size = label.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let inset = WSIEChipLabelInset.vertical(height: size.height, oneLine: label.sizeThatFits(.unspecified).height)
        return CGSize(width: size.width, height: size.height + inset + inset)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

private extension View {
    /// Sets the accessibility value only when there is one, so a view with
    /// none reads as before.
    @ViewBuilder func wsieAccessibilityValue(_ value: String?) -> some View {
        if let value {
            accessibilityValue(Text(value))
        } else {
            self
        }
    }
}

/// What VoiceOver reads as a toggle chip's state. The tour's
/// `TourChecks.toggleChips` checks these values on the chips page.
public nonisolated enum WSIEChipState {
    public static let on = "On"
    public static let off = "Off"

    /// A chip's accessibility value: a toggle's state; nil for a one-shot
    /// chip, so it stays a plain button.
    public static func value(isOn: Bool?) -> String? {
        isOn.map { $0 ? on : off }
    }

    /// The traits a chip adds: the toggle trait for a toggle chip, none for
    /// a one-shot chip, so it stays a plain button.
    static func traits(isOn: Bool?) -> AccessibilityTraits {
        isOn == nil ? [] : .isToggle
    }
}

/// A short label on a place or a dish: a source ("Apple Maps"), a diet or
/// refine word. Struck through in `textSecondary` when the search left it
/// out, with `notApplied` ("not applied to this search") as VoiceOver's
/// value, so the mark never comes without the words (DesignDoc.md, Copy,
/// rule 5). Not a button; `WSIERemovableTag` is.
public struct WSIETag: View {
    private let title: String
    private let notApplied: String?

    public init(_ title: String, notApplied: String? = nil) {
        self.title = title
        self.notApplied = notApplied
    }

    public var body: some View {
        WSIETagFace(title: title, isStruck: notApplied != nil)
            .wsieAccessibilityValue(notApplied)
    }
}

/// A tag the user can take off: a word they chose. It looks like a
/// `WSIETag` with a cross after the word, struck with `notApplied` as
/// VoiceOver's value when the search left the word out, and the whole tag
/// is the button, `minTapTarget` tall. VoiceOver reads `accessibilityLabel`
/// ("Remove Open now"), then the value if any.
public struct WSIERemovableTag: View {
    private let title: String
    private let notApplied: String?
    private let accessibilityLabel: String
    private let action: () -> Void

    public init(
        _ title: String, notApplied: String? = nil, accessibilityLabel: String, action: @escaping () -> Void
    ) {
        self.title = title
        self.notApplied = notApplied
        self.accessibilityLabel = accessibilityLabel
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            WSIETagFace(title: title, isStruck: notApplied != nil, symbol: WSIEIcon.dismiss)
                .frame(minWidth: WSIESize.minTapTarget, minHeight: WSIESize.minTapTarget)
        }
        .buttonStyle(WSIEPressStyle(.plain))
        .accessibilityLabel(accessibilityLabel)
        .wsieAccessibilityValue(notApplied)
    }
}

/// How a tag looks, a button or not.
private struct WSIETagFace: View {
    let title: String
    let isStruck: Bool
    var symbol: String?

    var body: some View {
        let color = isStruck ? WSIEColor.textSecondary : WSIEColor.textPrimary
        HStack(spacing: WSIESpace.s1) {
            Text(title)
                .strikethrough(isStruck)
                .wsieText(WSIEType.footnote, color: color)
            if let symbol {
                WSIESymbol(symbol, style: WSIEType.footnote, color: color)
            }
        }
        .padding(.vertical, WSIESpace.s1)
        .padding(.horizontal, WSIESpace.s2)
        .background(WSIEColor.surfaceSunken, in: Capsule())
    }
}

/// A row of refine chips with an optional Undo at its start. One scrolling
/// line at normal sizes; wrapped lines at accessibility sizes.
public struct WSIEChipRow: View {
    private let label: String
    private let items: [WSIEChipItem]
    private let undoTitle: String?
    private let onUndo: (() -> Void)?
    private let onTap: (WSIEChipItem) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// - Parameters:
    ///   - label: what VoiceOver calls the group ("Refine").
    ///   - undoTitle, onUndo: show Undo before the chips when both are set.
    public init(
        label: String,
        items: [WSIEChipItem],
        undoTitle: String? = nil,
        onUndo: (() -> Void)? = nil,
        onTap: @escaping (WSIEChipItem) -> Void
    ) {
        self.label = label
        self.items = items
        self.undoTitle = undoTitle
        self.onUndo = onUndo
        self.onTap = onTap
    }

    public var body: some View {
        Group {
            if WSIEAdaptive.usesAccessibilityLayout(dynamicTypeSize) {
                WSIEFlowLayout() {
                    rowContent
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, WSIESize.screenMargin)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: WSIESpace.s2) {
                        rowContent
                    }
                    .padding(.horizontal, WSIESize.screenMargin)
                }
                .scrollIndicators(.hidden)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var rowContent: some View {
        if let undoTitle, let onUndo {
            WSIETextButton(undoTitle, systemImage: WSIEIcon.undo, action: onUndo)
                .transition(.wsieChipChange)
        }
        ForEach(items) { item in
            WSIEChip(item) { onTap(item) }
                .transition(.wsieChipChange)
        }
    }
}
