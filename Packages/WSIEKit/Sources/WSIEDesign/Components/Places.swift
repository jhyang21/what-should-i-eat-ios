import SwiftUI

/// One place on the nearby sheet or a Meals list: number badge (matching its
/// map pin; none where no map shows), name, meta line, "Closed now" when
/// closed, then the bookmark and an icon-only Directions button (primary on
/// the nearest place only; none when there is no route to give). At default
/// sizes the buttons sit at the trailing edge; at accessibility sizes the row
/// stacks, badge above and buttons below, so the name has the row's full
/// width. The provider's rating line comes last at every size, across the
/// whole row (DesignDoc.md, Place row).
public struct WSIEPlaceRow<Rating: View>: View {
    /// At default text sizes the meta line wraps to at most this many lines
    /// (DesignDoc.md, Place row). The name has no cap at any size: it is
    /// what the reader looks for on the street.
    private static var maxMetaLines: Int { 2 }

    private let number: Int?
    private let name: String
    private let meta: [String]
    private let metaAccessibilityLabel: String?
    private let closedLabel: String?
    private let isNearest: Bool
    private let directions: WSIEDirectionsAction?
    private let save: WSIESaveAction?
    private let rating: Rating
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// - Parameters:
    ///   - number: the map pin's number; nil where no map shows (Meals),
    ///     which hides the badge and gives its width to the name.
    ///   - meta: "0.3 mi", "6 min walk", "$$": the line joins them
    ///     (`WSIEMetaLine`), and wraps to a second line rather than cut a
    ///     figure; pass the full words in `metaAccessibilityLabel`. Empty
    ///     where nothing is known, which leaves the line out.
    ///   - closedLabel: "Closed now", or nil when open.
    ///   - directions: nil where there is no route to give, which hides
    ///     the Directions button.
    ///   - rating: the provider's rating line: always a
    ///     `WSIEYelpAttribution` for Yelp; `WSIEProviderAttribution` only for
    ///     a provider other than Yelp.
    public init(
        number: Int?,
        name: String,
        meta: [String],
        metaAccessibilityLabel: String? = nil,
        closedLabel: String? = nil,
        isNearest: Bool,
        directions: WSIEDirectionsAction?,
        save: WSIESaveAction? = nil,
        @ViewBuilder rating: () -> Rating
    ) {
        self.number = number
        self.name = name
        self.meta = meta
        self.metaAccessibilityLabel = metaAccessibilityLabel
        self.closedLabel = closedLabel
        self.isNearest = isNearest
        self.directions = directions
        self.save = save
        self.rating = rating()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s2) {
            WSIEAdaptiveStack(verticalAlignment: .top) {
                if let number {
                    WSIENumberBadge(number: number, id: WSIEPlaceID.rowNumber)
                }
                VStack(alignment: .leading, spacing: WSIESpace.s1) {
                    Text(name)
                        .wsieText(WSIEType.headline)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier(WSIEPlaceID.name)
                    if !meta.isEmpty {
                        Text(WSIEMetaLine.text(meta, stacked: WSIEAdaptive.usesAccessibilityLayout(dynamicTypeSize)))
                            .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
                            .wsieLineLimit(Self.maxMetaLines, id: .placeMeta)
                            .accessibilityLabel(metaAccessibilityLabel ?? meta.joined(separator: ", "))
                    }
                    if let closedLabel {
                        HStack(alignment: .firstTextBaseline, spacing: WSIESpace.s1) {
                            WSIESymbol(WSIEIcon.closed, style: WSIEType.footnote, color: WSIEColor.caution)
                            Text(closedLabel)
                                .wsieText(WSIEType.footnote, color: WSIEColor.caution)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if save != nil || directions != nil {
                    HStack(alignment: .top, spacing: WSIESpace.s2) {
                        if let save {
                            WSIESaveToggle(save)
                        }
                        if let directions {
                            WSIEIconButton(
                                systemImage: WSIEIcon.directions,
                                accessibilityLabel: directions.label,
                                isPrimary: isNearest
                            ) { directions.action() }
                        }
                    }
                }
            }
            rating
        }
        .padding(.vertical, WSIESpace.s3)
        .accessibilityElement(children: .contain)
    }
}

/// Short facts on one line, "0.3 mi · 6 min walk · $$": the one place they
/// are joined. The design lint refuses a spaced dot anywhere else.
public nonisolated enum WSIEMetaLine {
    /// The dot holds on to the fact after it with a no-break space, so a
    /// line that wraps breaks before the dot, and no dot ends a line.
    public static func joined(_ facts: [String]) -> String {
        facts.joined(separator: " ·\u{00A0}")
    }

    /// The answer card's eyebrow, with plain spaces: the tour's audit called
    /// one with a no-break space after the dot clipped (DesignDoc.md,
    /// section 6).
    public static func eyebrow(_ facts: [String]) -> String {
        facts.joined(separator: " · ")
    }

    /// `stacked` at accessibility sizes: each fact on a line of its own, and
    /// no dot.
    static func text(_ facts: [String], stacked: Bool) -> String {
        stacked ? facts.joined(separator: "\n") : joined(facts)
    }
}

/// Accessibility identifiers of a place's name, which the tour measures,
/// and of the numbers that tie a place to its pin. The tour's audit baseline
/// names an element by type, identifier and label, and a pin and a row badge
/// both read "1" (DesignDoc.md, section 9).
public nonisolated enum WSIEPlaceID {
    public static let name = "place.row.name"
    public static let rowNumber = "place.row.number"
    public static let mapPin = "map.pin"
}

/// What the bookmark on a place row shows and does.
public nonisolated struct WSIESaveAction {
    public let isSaved: Bool
    /// VoiceOver label, "Save".
    public let label: String
    public let action: @MainActor () -> Void

    public init(isSaved: Bool, label: String, action: @escaping @MainActor () -> Void) {
        self.isSaved = isSaved
        self.label = label
        self.action = action
    }
}

/// What the Directions button on a place row reads and does. One value, so
/// a row cannot hold a label with no action.
public nonisolated struct WSIEDirectionsAction {
    /// VoiceOver label, "Directions to Thai Basil Kitchen".
    public let label: String
    public let action: @MainActor () -> Void

    public init(label: String, action: @escaping @MainActor () -> Void) {
        self.label = label
        self.action = action
    }
}

/// The bookmark: 44 pt, selected trait when saved.
public struct WSIESaveToggle: View {
    private let save: WSIESaveAction

    public init(_ save: WSIESaveAction) {
        self.save = save
    }

    public var body: some View {
        Button(action: save.action) {
            WSIESymbol(save.isSaved ? WSIEIcon.bookmarkFilled : WSIEIcon.bookmark, style: WSIEType.headline, color: WSIEColor.accentText)
                .frame(minWidth: WSIESize.minTapTarget, minHeight: WSIESize.minTapTarget)
        }
        .buttonStyle(WSIEPressStyle(.plain))
        .accessibilityLabel(save.label)
        .accessibilityAddTraits(save.isSaved ? .isSelected : [])
    }
}

/// The number that ties a place row to its map pin. VoiceOver reads it
/// before the name. Hidden, it failed the element-detection audit as text
/// with no element once a list reached two digits (screenshots run
/// 48873441880, gallery-longPlaces). A circle at one digit, at every text
/// size (`WSIEAtLeastSquare`); past that the capsule grows with its padded
/// text, so two digits at AX3 stay inside the fill (they ran to its edge in
/// screenshots run 48909941868).
struct WSIENumberBadge: View {
    let number: Int
    let id: String

    var body: some View {
        WSIEAtLeastSquare {
            Text(number, format: .number)
                .wsieText(WSIEType.callout, color: WSIEColor.onMapPin)
                .padding(.horizontal, WSIESpace.s2)
                .frame(minWidth: WSIESize.numberBadge, maxWidth: .infinity, minHeight: WSIESize.numberBadge)
                .background(WSIEColor.mapPin, in: Capsule())
                .accessibilityIdentifier(id)
        }
    }
}

/// Gives its one view its ideal size, widened to the height where it is
/// narrower. The view fills the width it is given.
nonisolated struct WSIEAtLeastSquare: Layout {
    static func size(ideal: CGSize) -> CGSize {
        CGSize(width: max(ideal.width, ideal.height), height: ideal.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        Self.size(ideal: subviews[0].sizeThatFits(ProposedViewSize(width: nil, height: nil)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
    }
}

/// A place pin for the map: `mapPin` fill, the number in `onMapPin`, a
/// `surface` ring. VoiceOver reads the place, not the pin; label it with the
/// place name where it sits on the map.
public struct WSIEMapPin: View {
    private let number: Int

    public init(number: Int) {
        self.number = number
    }

    public var body: some View {
        WSIENumberBadge(number: number, id: WSIEPlaceID.mapPin)
            .overlay { Capsule().strokeBorder(WSIEColor.surface, lineWidth: WSIESize.pinRingWidth) }
            .background { Capsule().fill(WSIEColor.surface).wsieShadow(WSIEShadow.card) }
    }
}

/// Still rows in `skeleton` while places load. No shimmer.
public struct WSIEPlaceRowSkeleton: View {
    /// One per place the sheet will show (DesignDoc.md: three places).
    public static let rowCount = 3

    private let accessibilityLabel: String

    /// - Parameter accessibilityLabel: what VoiceOver reads, "Finding places".
    public init(accessibilityLabel: String) {
        self.accessibilityLabel = accessibilityLabel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s4) {
            ForEach(0..<Self.rowCount, id: \.self) { _ in
                HStack(alignment: .top, spacing: WSIESpace.s3) {
                    block(WSIEType.callout, words: "00")
                    VStack(alignment: .leading, spacing: WSIESpace.s1) {
                        block(WSIEType.headline, words: "A place to eat")
                        block(WSIEType.footnote, words: WSIEMetaLine.joined(["0.0\u{00A0}mi", "0\u{00A0}min walk", "$$"]))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, WSIESpace.s3)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    /// A block the size of `words` in `style`, so it scales with Dynamic Type.
    private func block(_ style: WSIETextStyle, words: String) -> some View {
        Text(verbatim: words)
            .wsieText(style) // design-lint: allow hidden text; it only sizes the block
            .hidden()
            .background(WSIEColor.skeleton, in: Capsule())
    }
}

/// The words of a review count. The one place they are written, so no
/// caller words a count of one by hand.
nonisolated enum WSIEReviewCopy {
    /// "1 review", "128 reviews". The figure never splits from its noun
    /// (DesignDoc.md, section 6).
    static func phrase(_ count: Int) -> String {
        "\(count.formatted())\u{00A0}\(count == 1 ? "review" : "reviews")"
    }
}

/// The required attribution of a ratings provider: its rating art with its
/// review count beside it, then on the line below its logo and, where given,
/// a link to the business on the provider. The same two lines in every row
/// at every size, but for a count too wide to stand beside the art
/// (DesignDoc.md, section 2, Rating line, Known limit). A container only:
/// the provider's own artwork comes in as views, and WSIEDesign never draws
/// stars of its own. Show no other rating near it. Yelp's line is
/// `WSIEYelpAttribution`, which builds this with Yelp's ids; a line built
/// here directly carries none.
public struct WSIEProviderAttribution<RatingArt: View, Logo: View>: View {
    private let reviewCount: Int?
    private let link: URL?
    private let linkTitle: String?
    private let yelpIDs: Bool
    private let ratingArt: RatingArt
    private let logo: Logo

    /// - Parameters:
    ///   - reviewCount: the number alone; the line writes the words
    ///     (`WSIEReviewCopy`). Nil leaves the rating art out too: art
    ///     never shows without the count it rests on.
    ///   - link, linkTitle: the business on the provider's site and the
    ///     words of the link to it.
    public init(
        reviewCount: Int?,
        link: URL?,
        linkTitle: String?,
        @ViewBuilder ratingArt: () -> RatingArt,
        @ViewBuilder logo: () -> Logo
    ) {
        self.init(reviewCount: reviewCount, link: link, linkTitle: linkTitle, yelpIDs: false,
                  ratingArt: ratingArt, logo: logo)
    }

    /// `yelpIDs`: the count and the link carry their `WSIEYelpID`s. Only
    /// `WSIEYelpAttribution` passes true, so the ids follow an explicit
    /// value, never the logo's type.
    init(
        reviewCount: Int?,
        link: URL?,
        linkTitle: String?,
        yelpIDs: Bool,
        @ViewBuilder ratingArt: () -> RatingArt,
        @ViewBuilder logo: () -> Logo
    ) {
        self.reviewCount = reviewCount
        self.link = link
        self.linkTitle = linkTitle
        self.yelpIDs = yelpIDs
        self.ratingArt = ratingArt()
        self.logo = logo()
    }

    /// The count keeps its ideal width, so it never wraps, shrinks or loses
    /// a digit. Where it and the art are together wider than the row, the
    /// flow puts it whole on the next line (DesignDoc.md, Rating line).
    public var body: some View {
        VStack(alignment: .leading, spacing: WSIESpace.s1) {
            if let reviewCount {
                line {
                    ratingArt
                    Text(WSIEReviewCopy.phrase(reviewCount))
                        .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
                        .fixedSize()
                        .wsieIdentifier(yelpIDs ? WSIEYelpID.reviewCount.rawValue : nil)
                }
            }
            line {
                logo
                if let link, let linkTitle {
                    Link(destination: link) {
                        Text(linkTitle)
                            .wsieText(WSIEType.footnote, color: WSIEColor.accentText)
                            .frame(minHeight: WSIESize.minTapTarget)
                    }
                    .wsieIdentifier(yelpIDs ? WSIEYelpID.link.rawValue : nil)
                }
            }
        }
    }

    /// Centred: the parts differ in height, and each must sit level with the
    /// one beside it.
    private func line<Parts: View>(@ViewBuilder _ parts: () -> Parts) -> some View {
        WSIEFlowLayout(spacing: WSIESpace.s2, lineSpacing: WSIESpace.s1, alignment: .center) { parts() }
    }
}
