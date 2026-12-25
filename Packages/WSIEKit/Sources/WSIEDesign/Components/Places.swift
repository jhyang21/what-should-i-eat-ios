import SwiftUI

/// One place on the nearby sheet or a Meals list: number badge (matching its
/// map pin; none where no map shows), name, meta line, "Closed now" when
/// closed, the provider's rating line, then the bookmark and an icon-only
/// Directions button (primary on the nearest place only; none when there is
/// no route to give). At default sizes the buttons sit at the trailing edge; at
/// accessibility sizes the row stacks, badge above and buttons below, so the
/// name has the row's full width (DesignDoc.md, Place row).
public struct WSIEPlaceRow<Rating: View>: View {
    /// At default text sizes name and meta wrap to at most this many lines
    /// (DesignDoc.md, Place row): the name then ends in an ellipsis, and
    /// VoiceOver still reads it whole. At accessibility sizes they wrap in full.
    private static var maxTextLines: Int { 2 }

    private let number: Int?
    private let name: String
    private let meta: String?
    private let metaAccessibilityLabel: String?
    private let closedLabel: String?
    private let isNearest: Bool
    private let directions: WSIEDirectionsAction?
    private let save: WSIESaveAction?
    private let rating: Rating

    /// - Parameters:
    ///   - number: the map pin's number; nil where no map shows (Meals),
    ///     which hides the badge and gives its width to the name.
    ///   - meta: "0.3 mi · 6 min walk · $$". Wraps to a second line rather
    ///     than cut a figure; pass the full words in `metaAccessibilityLabel`.
    ///     nil where nothing is known, which leaves the line out.
    ///   - closedLabel: "Closed now", or nil when open.
    ///   - directions: nil where there is no route to give, which hides
    ///     the Directions button.
    ///   - rating: the provider's rating line: always a
    ///     `WSIEYelpAttribution` for Yelp; `WSIEProviderAttribution` only for
    ///     a provider other than Yelp.
    public init(
        number: Int?,
        name: String,
        meta: String?,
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
        WSIEAdaptiveStack(verticalAlignment: .top) {
            if let number {
                WSIENumberBadge(number: number, id: WSIEPlaceID.rowNumber)
            }
            VStack(alignment: .leading, spacing: WSIESpace.s1) {
                Text(name)
                    .wsieText(WSIEType.headline)
                    .wsieLineLimit(Self.maxTextLines, id: .placeName)
                    .accessibilityAddTraits(.isHeader)
                if let meta {
                    Text(meta)
                        .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
                        .wsieLineLimit(Self.maxTextLines, id: .placeMeta)
                        .accessibilityLabel(metaAccessibilityLabel ?? meta)
                }
                if let closedLabel {
                    HStack(alignment: .firstTextBaseline, spacing: WSIESpace.s1) {
                        WSIESymbol(WSIEIcon.closed, style: WSIEType.footnote, color: WSIEColor.caution)
                        Text(closedLabel)
                            .wsieText(WSIEType.footnote, color: WSIEColor.caution)
                    }
                    .accessibilityElement(children: .combine)
                }
                rating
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
        .padding(.vertical, WSIESpace.s3)
        .accessibilityElement(children: .contain)
    }
}

/// Accessibility identifiers of the numbers that tie a place to its pin.
/// The tour's audit baseline names an element by type, identifier and
/// label, and a pin and a row badge both read "1" (DesignDoc.md, section 9).
public nonisolated enum WSIEPlaceID {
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
/// 48873441880, gallery-longPlaces). A circle at one digit; past that the
/// capsule grows with its padded text, so two digits at AX3 stay inside the
/// fill (they ran to its edge in screenshots run 48909941868).
struct WSIENumberBadge: View {
    let number: Int
    let id: String

    var body: some View {
        Text(number, format: .number)
            .wsieText(WSIEType.callout, color: WSIEColor.onMapPin)
            .padding(.horizontal, WSIESpace.s2)
            .frame(minWidth: WSIESize.numberBadge, minHeight: WSIESize.numberBadge)
            .background(WSIEColor.mapPin, in: Capsule())
            .accessibilityIdentifier(id)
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
            .wsieShadow(WSIEShadow.card)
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
                        block(WSIEType.footnote, words: "0.0\u{00A0}mi · 0\u{00A0}min walk · $$")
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

/// The required attribution of a ratings provider, laid out as one line:
/// its rating art, its review count, its logo, and a link to the business
/// on the provider. A container only: the provider's own artwork comes in
/// as views, and WSIEDesign never draws stars of its own. Show no other
/// rating near it. Yelp's line is `WSIEYelpAttribution`, which builds this
/// with Yelp's ids; a line built here directly carries none.
public struct WSIEProviderAttribution<RatingArt: View, Logo: View>: View {
    private let reviewCount: Int?
    private let link: URL?
    private let linkTitle: String?
    private let yelpIDs: Bool
    private let ratingArt: RatingArt
    private let logo: Logo

    /// - Parameters:
    ///   - reviewCount: the number alone; the line writes the words
    ///     (`WSIEReviewCopy`).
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

    public var body: some View {
        // Centred: the logo's tap area is taller than the stars and the
        // count, and its art must sit on their line (screenshots run
        // 49195459523 showed it below them).
        WSIEFlowLayout(spacing: WSIESpace.s2, lineSpacing: WSIESpace.s1, alignment: .center) {
            ratingArt
            if let reviewCount {
                Text(WSIEReviewCopy.phrase(reviewCount))
                    .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
                    .wsieIdentifier(yelpIDs ? WSIEYelpID.reviewCount.rawValue : nil)
            }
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

/// The header over a list from one source, "From Apple Maps". Places from
/// different sources never share a list.
public struct WSIESourceHeader: View {
    private let title: String

    public init(_ title: String) {
        self.title = title
    }

    public var body: some View {
        Text(title)
            .wsieText(WSIEType.eyebrow, color: WSIEColor.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}
