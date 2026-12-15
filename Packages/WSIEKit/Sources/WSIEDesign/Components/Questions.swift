import SwiftUI

/// One answer to a question.
public nonisolated struct WSIEAnswerOption: Identifiable, Sendable, Hashable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let art: WSIEDishArt?

    public init(id: String, title: String, subtitle: String? = nil, art: WSIEDishArt? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.art = art
    }
}

/// An answer card: glyph, `headline` label, `callout` subline. A tile (glyph
/// above) in pairs and grids; a row (glyph beside) when stacked, and always
/// a row at accessibility sizes.
public struct WSIEAnswerCard: View {
    public nonisolated enum Arrangement: Sendable, Hashable { case tile, row }

    private let option: WSIEAnswerOption
    private let arrangement: Arrangement
    private let isSelected: Bool
    private let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(_ option: WSIEAnswerOption, arrangement: Arrangement = .tile, isSelected: Bool = false, action: @escaping () -> Void) {
        self.option = option
        self.arrangement = arrangement
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        let asRow = arrangement == .row || WSIEAdaptive.usesAccessibilityLayout(dynamicTypeSize)
        Button(action: action) {
            Group {
                if asRow {
                    HStack(spacing: WSIESpace.s3) {
                        glyph
                        words(alignment: .leading)
                        Spacer(minLength: 0)
                        check
                    }
                } else {
                    VStack(spacing: WSIESpace.s2) {
                        glyph
                        words(alignment: .center)
                    }
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .topTrailing) { check }
                }
            }
            .padding(WSIESpace.s4)
            .frame(maxWidth: .infinity, minHeight: WSIESize.minTapTarget)
        }
        .buttonStyle(WSIEPressStyle(.card(radius: WSIERadius.card, isSelected: isSelected)))
        .accessibilityLabel([option.title, option.subtitle].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var glyph: some View {
        if let art = option.art {
            WSIEDishGlyph(art, size: WSIEAdaptive.answerGlyphSize(dynamicTypeSize))
        }
    }

    private func words(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: WSIESpace.s1) {
            Text(option.title)
                .wsieText(WSIEType.headline)
            if let subtitle = option.subtitle {
                Text(subtitle)
                    .wsieText(WSIEType.callout, color: WSIEColor.textSecondary)
            }
        }
        .multilineTextAlignment(alignment == .center ? .center : .leading)
    }

    @ViewBuilder private var check: some View {
        if isSelected {
            WSIESymbol(WSIEIcon.pass, style: WSIEType.headline, color: WSIEColor.selected)
        }
    }
}

/// An either/or question: two answer cards side by side (stacked at
/// accessibility sizes), then "Either", and "Not sure" only when the
/// screen asks for it.
public struct WSIEEitherOrQuestion: View {
    private let first: WSIEAnswerOption
    private let second: WSIEAnswerOption
    private let eitherTitle: String
    private let notSureTitle: String?
    private let onPick: (WSIEAnswerOption) -> Void
    private let onEither: () -> Void
    private let onNotSure: (() -> Void)?

    /// - Parameters:
    ///   - notSureTitle, onNotSure: a second quiet button beside
    ///     "Either". Pass both or neither (one alone stops a debug build);
    ///     the Decide pair passes neither.
    public init(
        first: WSIEAnswerOption,
        second: WSIEAnswerOption,
        eitherTitle: String,
        notSureTitle: String? = nil,
        onPick: @escaping (WSIEAnswerOption) -> Void,
        onEither: @escaping () -> Void,
        onNotSure: (() -> Void)? = nil
    ) {
        self.first = first
        self.second = second
        self.eitherTitle = eitherTitle
        self.notSureTitle = notSureTitle
        self.onPick = onPick
        self.onEither = onEither
        self.onNotSure = onNotSure
        assert((notSureTitle == nil) == (onNotSure == nil), "WSIEEitherOrQuestion: pass notSureTitle and onNotSure together")
    }

    public var body: some View {
        VStack(spacing: WSIESpace.s4) {
            WSIEAdaptiveStack(horizontalAlignment: .center, verticalAlignment: .top) {
                WSIEAnswerCard(first) { onPick(first) }
                WSIEAnswerCard(second) { onPick(second) }
            }
            WSIEAdaptiveStack(horizontalAlignment: .center) {
                WSIESecondaryButton(eitherTitle, action: onEither)
                if let notSureTitle, let onNotSure {
                    WSIESecondaryButton(notSureTitle, action: onNotSure)
                }
            }
        }
    }
}

/// A yes / no / not sure question: the same cards, full width, stacked.
public struct WSIEStackedQuestion: View {
    private let options: [WSIEAnswerOption]
    private let onPick: (WSIEAnswerOption) -> Void

    public init(options: [WSIEAnswerOption], onPick: @escaping (WSIEAnswerOption) -> Void) {
        self.options = options
        self.onPick = onPick
    }

    public var body: some View {
        VStack(spacing: WSIESpace.s3) {
            ForEach(options) { option in
                WSIEAnswerCard(option, arrangement: .row) { onPick(option) }
            }
        }
    }
}

/// A multi-choice question: up to 6 cards in a 2-column grid (one column at
/// accessibility sizes). A tap toggles the selected outline and checkmark;
/// the primary "Done" appears once one is chosen.
public struct WSIEMultiChoiceQuestion: View {
    private let options: [WSIEAnswerOption]
    @Binding private var selection: Set<String>
    private let doneTitle: String
    private let onDone: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(options: [WSIEAnswerOption], selection: Binding<Set<String>>, doneTitle: String, onDone: @escaping () -> Void) {
        self.options = options
        self._selection = selection
        self.doneTitle = doneTitle
        self.onDone = onDone
    }

    public var body: some View {
        let columnCount = WSIEAdaptive.usesAccessibilityLayout(dynamicTypeSize) ? 1 : 2
        let columns = Array(repeating: GridItem(.flexible(), spacing: WSIESpace.s3), count: columnCount)
        VStack(spacing: WSIESpace.s4) {
            LazyVGrid(columns: columns, spacing: WSIESpace.s3) {
                ForEach(options) { option in
                    WSIEAnswerCard(option, isSelected: selection.contains(option.id)) {
                        withWSIEAnimation(.tap) {
                            if selection.contains(option.id) {
                                selection.remove(option.id)
                            } else {
                                selection.insert(option.id)
                            }
                        }
                    }
                }
            }
            if !selection.isEmpty {
                WSIEPrimaryButton(doneTitle, action: onDone)
                    .transition(.wsieChipChange)
            }
        }
    }
}

/// One answer given so far.
public nonisolated struct WSIESticker: Identifiable, Sendable, Hashable {
    public let id: String
    public let label: String
    public let art: WSIEDishArt?

    public init(id: String, label: String, art: WSIEDishArt? = nil) {
        self.id = id
        self.label = label
        self.art = art
    }
}

/// The answers given so far, as stickers, not a bar or a score; with Undo
/// to take the last one back. No heading on screen (DesignDoc.md, Copy,
/// rule 4): `label` names the group to VoiceOver only.
public struct WSIESoFarRow: View {
    private let label: String
    private let stickers: [WSIESticker]
    private let undoTitle: String
    private let onUndo: (() -> Void)?

    /// - Parameters:
    ///   - label: what VoiceOver calls the row ("So far"), read before the
    ///     stickers.
    ///   - onUndo: nil hides Undo (nothing to take back).
    public init(label: String, stickers: [WSIESticker], undoTitle: String, onUndo: (() -> Void)?) {
        self.label = label
        self.stickers = stickers
        self.undoTitle = undoTitle
        self.onUndo = onUndo
    }

    public var body: some View {
        // Undo goes under the stickers at accessibility sizes, so the flow
        // keeps the full row (WSIEFlowLayout).
        WSIEAdaptiveStack(spacing: WSIESpace.s2) {
            // The row keeps its height with no stickers, so the first one
            // does not push the question down.
            WSIEFlowLayout() {
                ForEach(Array(stickers.enumerated()), id: \.element.id) { index, sticker in
                    WSIEStickerView(sticker: sticker, tilt: index.isMultiple(of: 2) ? -WSIEMove.stickerTilt : WSIEMove.stickerTilt)
                        .transition(.wsieChipChange)
                }
            }
            .frame(minHeight: WSIESize.minTapTarget)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(([label] + stickers.map(\.label)).joined(separator: ", "))
            .accessibilityHidden(stickers.isEmpty)
            Spacer(minLength: 0)
            if let onUndo {
                WSIETextButton(undoTitle, systemImage: WSIEIcon.undo, action: onUndo)
            }
        }
        .wsieAnimation(.drop, value: stickers)
    }
}

private struct WSIEStickerView: View {
    let sticker: WSIESticker
    let tilt: Double

    var body: some View {
        HStack(spacing: WSIESpace.s1) {
            if let art = sticker.art {
                WSIEDishGlyph(art, size: WSIESize.glyphInline)
            } else {
                WSIESymbol(WSIEIcon.check, style: WSIEType.callout, color: WSIEColor.onSelected)
            }
            Text(sticker.label)
                .wsieText(WSIEType.callout, color: WSIEColor.onSelected)
        }
        .padding(.vertical, WSIESpace.s1)
        .padding(.horizontal, WSIESpace.s3)
        .background(WSIEColor.selected, in: Capsule())
        .rotationEffect(.degrees(tilt))
    }
}

/// The empty plate that is the "Just tell me" button on the decide screen.
/// Primary-button semantics; VoiceOver reads the title, then the subtitle
/// when there is one. The Copy rules give it none (DesignDoc.md, Copy,
/// rule 2).
public struct WSIEPlateButton: View {
    private let title: String
    private let subtitle: String?
    private let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(title: String, subtitle: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            VStack(spacing: WSIESpace.s3) {
                WSIEDishGlyph(.emptyPlate, size: WSIEAdaptive.revealGlyphSize(dynamicTypeSize))
                VStack(spacing: WSIESpace.s1) {
                    Text(title)
                        .wsieText(WSIEType.headline)
                    if let subtitle {
                        Text(subtitle)
                            .wsieText(WSIEType.callout, color: WSIEColor.textSecondary)
                    }
                }
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: WSIESize.minTapTarget)
        }
        .buttonStyle(WSIEPressStyle(.plain))
        .accessibilityLabel(subtitle.map { "\(title). \($0)" } ?? title)
    }
}
