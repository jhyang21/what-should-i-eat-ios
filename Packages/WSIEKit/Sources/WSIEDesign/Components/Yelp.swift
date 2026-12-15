import SwiftUI

/// Yelp's own star and logo images. scripts/fetch_yelp_assets.py writes
/// them into Resources/Yelp.xcassets before each build; Yelp's licence keeps
/// them out of the repo (DesignDoc.md, section 2, Yelp assets). Yelp allows
/// no stars but its own, so WSIEDesign draws none.
public nonisolated enum WSIEYelpArt {
    /// Yelp's star images step by half stars from 0 to 5: 11 images.
    public static let stepsPerStar = 2 // design-lint: allow half stars per star, not a size
    public static let halfStepCount = 11 // design-lint: allow a count of Yelp's images, not a size
    public static let logoAssetName = "yelp-logo"

    /// The Yelp line for the acknowledgements screen, the one place it is
    /// written (DesignDoc.md, section 2, Yelp assets).
    public static let acknowledgement = """
        Ratings, review counts, the star images and the Yelp logo come from \
        Yelp and appear under Yelp's API Terms of Use \
        (terms.yelp.com/developers/api_terms) and Display Requirements \
        (terms.yelp.com/developers/display_requirements).
        """

    /// Every image the fetch script writes. A test loads each one.
    public static var allAssetNames: [String] {
        (0..<halfStepCount).map(starsAssetName(halfStars:)) + [logoAssetName]
    }

    /// The rating the stars and VoiceOver show: clamped to 0...5, NaN as 0.
    static func shownRating(_ rating: Double) -> Double {
        rating.isNaN ? 0 : min(max(rating, 0), Double(halfStepCount - 1) / Double(stepsPerStar))
    }

    /// The star image for a rating. A rating between steps rounds down to
    /// the half star below it, so the image never shows more than Yelp
    /// gave. Out of range clamps to 0...5; NaN shows no stars.
    public static func starsAssetName(rating: Double) -> String {
        starsAssetName(halfStars: Int((shownRating(rating) * Double(stepsPerStar)).rounded(.down)))
    }

    static func starsAssetName(halfStars: Int) -> String {
        "yelp-stars-\(halfStars)"
    }
}

/// The accessibility identifiers of Yelp's required attribution. The views
/// set them themselves, so no caller passes or replaces one: the screenshot
/// tour finds each part by these ids on every screen that shows Yelp (its
/// `TourID.yelp…` constants mirror them, and `scripts/lint_design.py` checks the copy
/// and refuses an `.accessibilityIdentifier` chained onto these views).
/// The same id repeats on every place row; the label tells rows apart.
public nonisolated enum WSIEYelpID: String, Sendable, CaseIterable {
    case logo = "yelp.logo"
    case stars = "yelp.stars"
    case reviewCount = "yelp.reviewCount"
    case link = "yelp.link"
}

/// Yelp's star image for a rating, 20 pt tall like Yelp's medium stars.
/// VoiceOver reads the rating itself, "Rated 4.3 of 5 on Yelp", not the
/// rounded image. Put the review count beside it (WSIEProviderAttribution).
public struct WSIEYelpStars: View {
    private let rating: Double

    public init(rating: Double) {
        self.rating = rating
    }

    public var body: some View {
        Image(WSIEYelpArt.starsAssetName(rating: rating), bundle: .module)
            .resizable()
            .scaledToFit()
            .frame(height: WSIESize.providerArtHeight)
            .accessibilityLabel(Text("Rated \(WSIEYelpArt.shownRating(rating).formatted(.number.precision(.fractionLength(0...1)))) of 5 on Yelp"))
            .accessibilityIdentifier(WSIEYelpID.stars.rawValue)
    }
}

/// A business's page on Yelp: an https URL on yelp.com or one of its
/// subdomains, such as the `url` of a Yelp search result. Any other URL
/// gives nil, so the Yelp logo never links anywhere else.
public nonisolated struct WSIEYelpBusinessLink: Sendable, Hashable {
    public let url: URL

    public init?(_ url: URL) {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased(),
              host == "yelp.com" || host.hasSuffix(".yelp.com") else { return nil }
        self.url = url
    }
}

/// Yelp's logo, with its dark-background version in dark mode. The logo
/// is itself the link to the business's Yelp page, and it cannot be built
/// without one. Its tap area is at least `minTapTarget` tall.
public struct WSIEYelpLogo: View {
    private let business: WSIEYelpBusinessLink

    public init(business: WSIEYelpBusinessLink) {
        self.business = business
    }

    public var body: some View {
        Link(destination: business.url) {
            Image(WSIEYelpArt.logoAssetName, bundle: .module)
                .resizable()
                .scaledToFit()
                .frame(height: WSIESize.providerArtHeight)
                .frame(minHeight: WSIESize.minTapTarget)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("Yelp"))
        .accessibilityIdentifier(WSIEYelpID.logo.rawValue)
    }
}
