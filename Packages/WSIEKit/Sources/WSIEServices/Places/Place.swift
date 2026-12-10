import Foundation

/// Who a place came from. Every result set has exactly one, and the UI picks
/// its badge, rating display and link from it.
///
/// An open set: a new provider declares its own value next to its
/// `RestaurantProvider`, with no edit here, in the coordinator or in the UI
/// states.
public struct PlaceSource: RawRepresentable, Sendable, Hashable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }

    /// Yelp, through the `wsie_nearby` edge function.
    public static let yelp = PlaceSource("yelp")
    /// Apple Maps, through MapKit.
    public static let apple = PlaceSource("apple")
}

/// The only part of a place the app may keep: who it came from and their ID
/// for it (a Yelp business ID or an Apple Maps place ID). Yelp's terms allow
/// storing business IDs; everything else is refetched when needed.
public struct PlaceRef: Sendable, Hashable, Codable {
    public let source: PlaceSource
    public let id: String

    public init(source: PlaceSource, id: String) {
        self.source = source
        self.id = id
    }
}

/// A provider's star rating. Only `Place` can make one, and it stamps its own
/// source on it, so a rating can never be shown under another provider's
/// name. `PlaceResults` holds one source, so ratings from two providers never
/// sit in one list.
public struct SourcedRating: Sendable, Hashable {
    public let source: PlaceSource
    /// The provider's stars, as given (Yelp: 1–5 in halves).
    public let stars: Double
    public let reviewCount: Int?

    fileprivate init(source: PlaceSource, stars: Double, reviewCount: Int?) {
        self.source = source
        self.stars = stars
        self.reviewCount = reviewCount
    }
}

/// One nearby place, held in memory only.
///
/// Not `Codable`, and a test fails if it becomes so: provider content (a
/// Yelp rating, review count, price, URL) must not reach disk. Save
/// `savableRef` instead.
public struct Place: Sendable, Hashable, Identifiable {
    public let ref: PlaceRef
    public let name: String
    /// Metres from the search origin, when known.
    public let distanceMeters: Double?
    public let coordinate: GeoPoint?
    /// One line, as the provider formats it.
    public let address: String?
    /// Nil when the provider has no ratings (Apple) or gave none.
    public let rating: SourcedRating?
    /// 1–4 ($ to $$$$), nil when unknown.
    public let priceLevel: Int?
    /// The provider's category names, for display.
    public let categories: [String]
    /// The provider's page for the place (Yelp) or the place's own website
    /// (Apple). Show it with the provider's branding.
    public let link: URL?
    /// Nil when the provider sent no hours: unknown, not open.
    public let isClosedNow: Bool?
    /// False when `ref.id` was made up because the provider gave no ID.
    public let hasStableID: Bool

    public init(
        ref: PlaceRef,
        name: String,
        distanceMeters: Double? = nil,
        coordinate: GeoPoint? = nil,
        address: String? = nil,
        rating: Double? = nil,
        reviewCount: Int? = nil,
        priceLevel: Int? = nil,
        categories: [String] = [],
        link: URL? = nil,
        isClosedNow: Bool? = nil,
        hasStableID: Bool = true
    ) {
        self.ref = ref
        self.name = name
        self.distanceMeters = distanceMeters.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.coordinate = coordinate?.isValid == true ? coordinate : nil
        self.address = address
        self.rating = rating.flatMap { stars in
            stars.isFinite ? SourcedRating(source: ref.source, stars: stars, reviewCount: reviewCount) : nil
        }
        self.priceLevel = priceLevel.flatMap { (1...4).contains($0) ? $0 : nil }
        self.categories = categories
        self.link = link
        self.isClosedNow = isClosedNow
        self.hasStableID = hasStableID
    }

    public var id: PlaceRef { ref }
    public var source: PlaceSource { ref.source }

    /// The reference to store with a saved meal, or nil when the provider gave
    /// no stable ID and there is nothing the app could refetch later.
    public var savableRef: PlaceRef? { hasStableID ? ref : nil }

    /// "$" to "$$$$", or nil.
    public var priceText: String? { priceLevel.map { String(repeating: "$", count: $0) } }

    /// 1–4 from "$"–"$$$$", nil for anything else.
    public static func priceLevel(fromDollars text: String?) -> Int? {
        guard let text, (1...4).contains(text.count), text.allSatisfy({ $0 == "$" }) else { return nil }
        return text.count
    }
}

/// The credit line a provider asks for. Yelp's comes from the server.
public struct Attribution: Sendable, Hashable {
    public let text: String
    public let url: URL?

    public init(text: String, url: URL?) {
        self.text = text
        self.url = url
    }

    public static let yelpDefault = Attribution(text: "Results from Yelp", url: URL(string: "https://www.yelp.com"))
}
