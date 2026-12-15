import SwiftUI

/// One chip in a row.
public nonisolated struct WSIEChipItem: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    /// nil for a one-shot chip ("Lighter"); true or false for a toggle ("Open now").
    public let isSelected: Bool?
    /// What VoiceOver adds when the last search left this chip's words out
    /// ("not applied to this search"); the chip shows it struck through.
    /// nil when it applied.
    public let notApplied: String?

    public init(id: String, title: String, isSelected: Bool? = nil, notApplied: String? = nil) {
        self.id = id
        self.title = title
        self.isSelected = isSelected
        self.notApplied = notApplied
    }
}

/// A refine chip. A one-shot chip keeps its label after a tap and never
/// spins; the result area shows the change. A selected toggle chip shows a
/// checkmark as well as the `selected` fill, so color is never alone, and
/// VoiceOver hears a toggle with its state, "On" or "Off". A chip the last
/// search left out is struck through and says so to VoiceOver
/// (`WSIEChipItem.notApplied`; DesignDoc.md, Copy, rule 5).
public struct WSIEChip: View {
    private let item: WSIEChipItem
    private let action: () -> Void

    public init(_ item: WSIEChipItem, action: @escaping () -> Void) {
        self.item = item
        self.action = action
    }

    public var body: some View {
        let selected = item.isSelected == true
        let struck = item.notApplied != nil
        Button(action: action) {
            HStack(spacing: WSIESpace.s1) {
                if selected {
                    WSIESymbol(WSIEIcon.check, style: WSIEType.callout, color: WSIEColor.onSelected)
                }
                Text(item.title)
                    .strikethrough(struck)
                    .wsieText(WSIEType.callout, color: selected ? WSIEColor.onSelected
                              : struck ? WSIEColor.textSecondary : WSIEColor.textPrimary)
            }
            .padding(.horizontal, WSIESpace.s4)
            .frame(minHeight: WSIESize.chipHeight)
        }
        .buttonStyle(WSIEPressStyle(.chip(isSelected: selected)))
        .accessibilityAddTraits(item.isSelected == nil ? [] : .isToggle)
        .wsieAccessibilityValue(WSIEChipState.value(isOn: item.isSelected, notApplied: item.notApplied))
    }
}

extension View {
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

    /// A chip's accessibility value: a toggle's state, then the words for
    /// a chip the last search left out; nil for a one-shot chip that
    /// applied, so it stays a plain button.
    public static func value(isOn: Bool?, notApplied: String?) -> String? {
        let parts = [isOn.map { $0 ? on : off }, notApplied].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// One spoken label from a name and its parts: "So far, Noodles,
    /// Spicy"; the name alone when there are no parts.
    public static func spoken(_ name: String, _ parts: [String], separator: String = ", ") -> String {
        ([name] + parts).joined(separator: separator)
    }
}

/// A short label on a place or a dish: a source ("Apple Maps"), a diet or
/// refine word. Struck through in `textSecondary` when the search left it
/// out, with the words in `accessibilityValue` ("not applied to this
/// search"), so state is a mark plus few words (DesignDoc.md, Copy,
/// rule 5). Not a button.
public struct WSIETag: View {
    private let title: String
    private let isStruck: Bool
    private let accessibilityValue: String?

    public init(_ title: String, isStruck: Bool = false, accessibilityValue: String? = nil) {
        self.title = title
        self.isStruck = isStruck
        self.accessibilityValue = accessibilityValue
    }

    public var body: some View {
        Text(title)
            .strikethrough(isStruck)
            .wsieText(WSIEType.footnote, color: isStruck ? WSIEColor.textSecondary : WSIEColor.textPrimary)
            .padding(.vertical, WSIESpace.s1)
            .padding(.horizontal, WSIESpace.s2)
            .background(WSIEColor.surfaceSunken, in: Capsule())
            .wsieAccessibilityValue(accessibilityValue)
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
