import Foundation
import WSIEData

/// A source of nearby places: Yelp through `wsie_nearby`, Apple Maps, or
/// recorded fixtures.
public protocol RestaurantProvider: Sendable {
    var source: PlaceSource { get }

    /// Walks `query.search.ladder` and returns the first rung with enough
    /// places (or the fullest rung). Every place in the result has
    /// `source == self.source`.
    ///
    /// Throws `ProviderFailure`, or `CancellationError` when the task was
    /// cancelled.
    func search(_ query: ProviderQuery) async throws -> ProviderResult
}

/// One search, provider-neutral.
public struct ProviderQuery: Sendable, Hashable {
    public let search: DishSearch
    public let origin: GeoPoint
    public let filters: PlaceFilters

    public init(search: DishSearch, origin: GeoPoint, filters: PlaceFilters) {
        self.search = search
        self.origin = origin
        self.filters = filters
    }
}

/// What a provider found.
public struct ProviderResult: Sendable, Hashable {
    public internal(set) var places: [Place]
    /// The ladder term that produced `places`, without qualifiers; nil when
    /// every rung was empty.
    public let matchedTerm: String?
    /// Zero-based index of `matchedTerm` in the ladder; nil with it.
    public let rung: Int?
    public let attribution: Attribution?
    /// Filters this provider cannot apply (Apple Maps has no price or
    /// opening-hours filter). The UI says so rather than pretending.
    public let unappliedRefinements: Set<PlaceRefinement>
    /// Diet words from `query.search.qualifiers` this provider did not apply,
    /// in the search's order. Empty when it applied all of them.
    public let unappliedQualifiers: [String]

    public init(
        places: [Place],
        matchedTerm: String?,
        rung: Int?,
        attribution: Attribution?,
        unappliedRefinements: Set<PlaceRefinement> = [],
        unappliedQualifiers: [String] = []
    ) {
        self.places = places
        self.matchedTerm = matchedTerm
        self.rung = rung
        self.attribution = attribution
        self.unappliedRefinements = unappliedRefinements
        self.unappliedQualifiers = unappliedQualifiers
    }
}

/// Why a provider gave no answer. The coordinator decides what each means
/// for the screen.
public enum ProviderFailure: Error, Sendable, Hashable {
    /// No network path.
    case offline
    /// No answer in time; on a lookup, also Yelp not answering the function
    /// (`UpstreamReason.yelpUnreachable`).
    case timeout
    /// 429; the server asked us to wait. On a lookup, also Yelp's own 429
    /// or a spent Yelp budget (`UpstreamReason.yelpRateLimited`).
    case rateLimited
    /// 5xx, or `upstream` (Yelp failed or its day budget is spent).
    case server(status: Int)
    /// A body that is not the documented shape.
    case malformed
    /// No Supabase URL or anon key in this build, the gateway refused the
    /// key (a 401 that is not `attest_failed`), or the server says
    /// `not_configured` (no Yelp key). On a lookup, also Yelp refusing the
    /// function's key (`UpstreamReason.yelpKeyRefused`).
    case notConfigured
    /// 401 `attest_failed`, even after retrying without attestation.
    case attestRejected
    /// 400 `bad_request`: a client bug. Treated like an outage; the search's
    /// `fallbacks` keep it apart from one.
    case badRequest
    /// Anything else the provider could not get past (DNS, TLS, an Apple
    /// search error).
    case unavailable
}
