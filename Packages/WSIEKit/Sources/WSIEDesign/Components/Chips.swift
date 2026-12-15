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
            HStack(spacing: WSIESpace.s1) {
                if selected {
                    WSIESymbol(WSIEIcon.check, style: WSIEType.callout, color: WSIEColor.onSelected)
                }
                Text(item.title)
                    .wsieText(WSIEType.callout, color: selected ? WSIEColor.onSelected : WSIEColor.textPrimary)
            }
            .padding(.horizontal, WSIESpace.s4)
            .frame(minHeight: WSIESize.chipHeight)
        }
        .buttonStyle(WSIEPressStyle(.chip(isSelected: selected)))
        .wsieToggleState(item.isSelected)
    }
}

private extension View {
    /// A toggle chip carries the toggle trait and says its state; a one-shot
    /// chip stays a plain button.
    @ViewBuilder func wsieToggleState(_ isOn: Bool?) -> some View {
        if let isOn {
            accessibilityAddTraits(.isToggle)
                .accessibilityValue(Text(isOn ? WSIEChipState.on : WSIEChipState.off))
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
