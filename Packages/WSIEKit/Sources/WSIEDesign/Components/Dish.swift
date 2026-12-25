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
                Text(name)
                    .wsieText(WSIEType.display)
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

    public init(id: String, art: WSIEDishArt, name: String, detail: String, isWildcard: Bool = false) {
        self.id = id
        self.art = art
        self.name = name
        self.detail = detail
        self.isWildcard = isWildcard
    }
}

/// An alternative tile: glyph, name, cuisine (or the Wildcard eyebrow).
/// A row at accessibility sizes. VoiceOver: "Beef pho, Vietnamese. Swap."
public struct WSIEAlternativeTile: View {
    private let alternative: WSIEAlternative
    private let actionLabel: String
    private let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// - Parameter actionLabel: the verb VoiceOver reads last ("Swap").
    public init(_ alternative: WSIEAlternative, actionLabel: String, action: @escaping () -> Void) {
        self.alternative = alternative
        self.actionLabel = actionLabel
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Group {
                if WSIEAdaptive.usesAccessibilityLayout(dynamicTypeSize) {
                    HStack(spacing: WSIESpace.s3) {
                        WSIEDishGlyph(alternative.art, size: WSIESize.glyphInline)
                        words(alignment: .leading)
                        Spacer(minLength: 0)
                    }
                } else {
                    VStack(spacing: WSIESpace.s1) {
                        WSIEDishGlyph(alternative.art, size: WSIESize.glyphTile)
                        words(alignment: .center)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(WSIESpace.s2)
            .frame(maxWidth: .infinity, minHeight: WSIESize.minTapTarget)
        }
        .buttonStyle(WSIEPressStyle(.card(radius: WSIERadius.tile, isSelected: false)))
        .accessibilityLabel("\(alternative.name), \(alternative.detail). \(actionLabel)")
    }

    private func words(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 0) {
            Text(alternative.name)
                .wsieText(WSIEType.callout)
            if alternative.isWildcard {
                Text(alternative.detail)
                    .wsieText(WSIEType.eyebrow, color: WSIEColor.accentText)
                    .accessibilityIdentifier(alternative.detailID)
            } else {
                Text(alternative.detail)
                    .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
                    .accessibilityIdentifier(alternative.detailID)
            }
        }
        .multilineTextAlignment(alignment == .center ? .center : .leading)
    }
}

/// The three "Or maybe" tiles: a row of three, or a list at accessibility sizes.
public struct WSIEAlternativeTiles: View {
    private let alternatives: [WSIEAlternative]
    private let actionLabel: String
    private let onSwap: (WSIEAlternative) -> Void

    public init(_ alternatives: [WSIEAlternative], actionLabel: String, onSwap: @escaping (WSIEAlternative) -> Void) {
        self.alternatives = alternatives
        self.actionLabel = actionLabel
        self.onSwap = onSwap
    }

    public var body: some View {
        WSIEAdaptiveStack(verticalAlignment: .top) {
            ForEach(alternatives) { alternative in
                WSIEAlternativeTile(alternative, actionLabel: actionLabel) { onSwap(alternative) }
            }
        }
    }
}
