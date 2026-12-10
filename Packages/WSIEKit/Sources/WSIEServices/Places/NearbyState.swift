import Foundation

/// What the places screen shows after a search. Every case names a provider
/// by `PlaceSource` value, never by a case of its own, so a new provider adds
/// no case here.
public enum NearbyState: Sendable, Hashable {
    /// At least one place, all from one provider.
    case results(PlaceResults)
    /// The provider answered and found nothing on any rung.
    case empty(PlaceResults)
    /// No network: nothing to search with. Retry when back online.
    case offline
    /// The search needs a place to start from.
    case locationNeeded(LocationNeed)
    /// Every provider failed. `failures` holds why, in the order tried.
    case providerDown(failures: [ProviderFallback])
}

/// Why no origin could be found.
public enum LocationNeed: Sendable, Hashable {
    /// Never asked; the UI explains, then asks.
    case notDetermined
    /// Said no; offer Settings or a typed place.
    case denied
    /// Not allowed on this device; offer a typed place.
    case restricted
    /// Allowed, but no fix came; offer a retry or a typed place.
    case unavailable
    /// The typed text matched nowhere.
    case placeNotFound(String)
}

/// A provider that failed and was passed over.
public struct ProviderFallback: Sendable, Hashable {
    public let source: PlaceSource
    public let failure: ProviderFailure

    public init(source: PlaceSource, failure: ProviderFailure) {
        self.source = source
        self.failure = failure
    }
}

/// One provider's places for one search.
///
/// Holds a single `source`, and drops any place from another: Yelp ratings
/// can never share a list with anyone else's.
public struct PlaceResults: Sendable, Hashable {
    public let source: PlaceSource
    public let places: [Place]
    /// The ladder term these places are for; show "places for <term>".
    public let matchedTerm: String?
    public let rung: Int?
    public let attribution: Attribution?
    /// Refinements in `filters` the provider could not apply.
    public let unappliedRefinements: Set<PlaceRefinement>
    public let origin: ResolvedOrigin
    public let filters: PlaceFilters
    /// Providers tried first that failed, in order. Empty when the first
    /// choice answered.
    public let fallbacks: [ProviderFallback]

    public init(
        source: PlaceSource,
        places: [Place],
        matchedTerm: String?,
        rung: Int?,
        attribution: Attribution?,
        unappliedRefinements: Set<PlaceRefinement> = [],
        origin: ResolvedOrigin,
        filters: PlaceFilters,
        fallbacks: [ProviderFallback] = []
    ) {
        self.source = source
        self.places = places.filter { $0.source == source }
        self.matchedTerm = matchedTerm
        self.rung = rung
        self.attribution = attribution
        self.unappliedRefinements = unappliedRefinements
        self.origin = origin
        self.filters = filters
        self.fallbacks = fallbacks
    }

    /// True when a provider other than the first choice answered.
    public var isFallback: Bool { !fallbacks.isEmpty }

    /// "Another place": the place after `current`, wrapping to the first.
    /// Nil when there is no other place.
    public func place(after current: Place) -> Place? {
        guard places.count > 1, let index = places.firstIndex(where: { $0.id == current.id }) else {
            return places.first { $0.id != current.id }
        }
        return places[(index + 1) % places.count]
    }
}
