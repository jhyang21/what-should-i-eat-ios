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

    /// Every image the fetch script writes. A test loads each one.
    public static var allAssetNames: [String] {
        (0..<halfStepCount).map(starsAssetName(halfStars:)) + [logoAssetName]
    }

    /// The star image for a rating. A rating between steps rounds down to
    /// the half star below it, so the image never shows more than Yelp
    /// gave. Out of range clamps to 0...5; NaN shows no stars.
    public static func starsAssetName(rating: Double) -> String {
        guard !rating.isNaN else { return starsAssetName(halfStars: 0) }
        let top = Double(halfStepCount - 1)
        return starsAssetName(halfStars: Int(min(max((rating * Double(stepsPerStar)).rounded(.down), 0), top)))
    }

    static func starsAssetName(halfStars: Int) -> String {
        "yelp-stars-\(halfStars)"
    }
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
            .accessibilityLabel(Text("Rated \(rating.formatted(.number.precision(.fractionLength(0...1)))) of 5 on Yelp"))
    }
}

/// Yelp's logo, with its dark-background version in dark mode.
public struct WSIEYelpLogo: View {
    public init() {}

    public var body: some View {
        Image(WSIEYelpArt.logoAssetName, bundle: .module)
            .resizable()
            .scaledToFit()
            .frame(height: WSIESize.providerArtHeight)
            .accessibilityLabel(Text("Yelp"))
    }
}
