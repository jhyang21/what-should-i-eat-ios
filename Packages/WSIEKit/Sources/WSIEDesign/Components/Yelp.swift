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

/// The accessibility identifiers of Yelp's required attribution. Only
/// `WSIEYelpAttribution` builds Yelp's parts, and it sets every id itself,
/// so no caller passes, drops or replaces one: the screenshot tour finds
/// each part by these ids on the gallery places pages (its `TourID.yelp…`
/// constants mirror them, and `scripts/lint_design.py` checks the copy and
/// refuses an `.accessibilityIdentifier` chained onto the attribution).
/// The same id repeats on every place row; the label tells rows apart.
public nonisolated enum WSIEYelpID: String, Sendable, CaseIterable {
    case logo = "yelp.logo"
    case stars = "yelp.stars"
    case reviewCount = "yelp.reviewCount"
    case link = "yelp.link"
}

/// Yelp's required attribution for one place (DesignDoc.md, section 2,
/// Rating line), in its two legal forms and no others. It builds Yelp's
/// stars and logo itself and sets every part's `WSIEYelpID`, so a feature
/// cannot wrap, drop or re-identify a part. Put `.environment(\.openURL, …)`
/// on the whole view to observe the links.
public struct WSIEYelpAttribution: View {
    private enum Kind {
        case full(rating: Double, reviewCount: Int)
        case linkOnly(linkTitle: String)
    }

    private let kind: Kind
    private let business: WSIEYelpBusinessLink

    /// The full line: Yelp's stars, the review count and the logo, which
    /// links to the business. A Yelp place shows all three together.
    /// - Parameters:
    ///   - rating: Yelp's rating, 0 to 5.
    ///   - reviewCount: the number alone; the line writes "1 review" or
    ///     "128 reviews".
    public init(rating: Double, reviewCount: Int, business: WSIEYelpBusinessLink) {
        self.kind = .full(rating: rating, reviewCount: reviewCount)
        self.business = business
    }

    /// The logo and a text link alone, for a place Yelp gives without a
    /// rating or a review count: no stars and no count, never one without
    /// the other. A saved meal whose lookup fails shows no Yelp line
    /// (app-spec D9).
    /// - Parameter linkTitle: "View on Yelp".
    public init(business: WSIEYelpBusinessLink, linkTitle: String) {
        self.kind = .linkOnly(linkTitle: linkTitle)
        self.business = business
    }

    public var body: some View {
        switch kind {
        case let .full(rating, reviewCount):
            WSIEProviderAttribution(reviewCount: reviewCount, link: nil, linkTitle: nil, yelpIDs: true) {
                WSIEYelpStars(rating: rating)
            } logo: {
                WSIEYelpLogo(business: business)
            }
        case let .linkOnly(linkTitle):
            WSIEProviderAttribution(reviewCount: nil, link: business.url, linkTitle: linkTitle, yelpIDs: true) {
                EmptyView()
            } logo: {
                WSIEYelpLogo(business: business)
            }
        }
    }
}

/// Yelp's star image for a rating, 20 pt tall like Yelp's medium stars.
/// VoiceOver reads the rating itself, "Rated 4.3 of 5 on Yelp", not the
/// rounded image. Internal on purpose: Yelp's rules show stars only with
/// the count and the logo, so a feature gets them only through
/// `WSIEYelpAttribution`'s full form. Making it public lets a feature break
/// that rule with nothing to catch it.
struct WSIEYelpStars: View {
    private let rating: Double

    init(rating: Double) {
        self.rating = rating
    }

    var body: some View {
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
/// without one. Its tap area is at least `minTapTarget` tall. Internal on
/// purpose: a feature shows it only through `WSIEYelpAttribution`, in one
/// of the two forms Yelp's rules allow. Making it public lets a feature
/// break that rule with nothing to catch it.
struct WSIEYelpLogo: View {
    private let business: WSIEYelpBusinessLink

    init(business: WSIEYelpBusinessLink) {
        self.business = business
    }

    var body: some View {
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
