import Foundation
import WSIEData

/// What the places screen shows after a search. Every case names a provider
/// by `PlaceSource` value, never by a case of its own, so a new provider adds
/// no case here.
public enum NearbyState: Sendable, Hashable {
    /// At least one place, all from one provider.
    case results(PlaceResults)
    /// No provider found a place: at least one answered empty on every rung,
    /// and any others failed. Holds the first empty answer in provider
    /// order; its `fallbacks` say what the others did.
    case empty(PlaceResults)
    /// No network: nothing to search with. Retry when back online.
    case offline
    /// The search needs a place to start from.
    case locationNeeded(LocationNeed)
    /// Every provider failed; none answered, not even empty. `failures` holds
    /// why, in the order tried; every reason is `.failed`.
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
    /// The geocoder answered and the typed text matched nowhere; offer to
    /// type it again.
    case placeNotFound(String)
    /// The geocoder could not answer (an outage or throttling, not "no
    /// match"); offer a retry with the same text, or the current location.
    case placeLookupFailed(String)

    init(_ failure: LocationFailure) {
        switch failure {
        case .notDetermined: self = .notDetermined
        case .denied: self = .denied
        case .restricted: self = .restricted
        case .unavailable: self = .unavailable
        }
    }
}

/// Why a provider's answer is not the one shown.
public enum FallbackReason: Sendable, Hashable {
    /// It answered, with no places on any rung.
    case empty
    /// It gave no answer.
    case failed(ProviderFailure)
}

/// Another provider asked in the same search, and why its answer is not the
/// one shown.
public struct ProviderFallback: Sendable, Hashable {
    public let source: PlaceSource
    public let reason: FallbackReason

    public init(source: PlaceSource, reason: FallbackReason) {
        self.source = source
        self.reason = reason
    }

    public init(source: PlaceSource, failure: ProviderFailure) {
        self.init(source: source, reason: .failed(failure))
    }

    /// The failure, or nil when the provider answered empty.
    public var failure: ProviderFailure? {
        if case .failed(let failure) = reason { failure } else { nil }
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
    /// The refinements `source` can apply
    /// (`RestaurantProvider.supportedRefinements`): the only ones to offer
    /// on these results.
    public let supportedRefinements: Set<PlaceRefinement>
    /// Diet words the provider could not apply to this search, in the
    /// search's order. The screen says "not applied to this search".
    public let unappliedQualifiers: [String]
    public let origin: ResolvedOrigin
    public let filters: PlaceFilters
    /// Every other provider asked in this search, in the order asked, and
    /// why its answer is not this one.
    public let fallbacks: [ProviderFallback]
    /// True when a provider asked before this one was passed over: this is
    /// not the first choice's answer.
    public let isFallback: Bool

    public init(
        source: PlaceSource,
        places: [Place],
        matchedTerm: String?,
        rung: Int?,
        attribution: Attribution?,
        supportedRefinements: Set<PlaceRefinement>,
        unappliedQualifiers: [String] = [],
        origin: ResolvedOrigin,
        filters: PlaceFilters,
        fallbacks: [ProviderFallback] = [],
        isFallback: Bool = false
    ) {
        self.source = source
        self.places = places.filter { $0.source == source }
        self.matchedTerm = matchedTerm
        self.rung = rung
        self.attribution = attribution
        self.supportedRefinements = supportedRefinements
        self.unappliedQualifiers = unappliedQualifiers
        self.origin = origin
        self.filters = filters
        self.fallbacks = fallbacks
        self.isFallback = isFallback
    }

    /// Refinements in `filters` the provider could not apply. The screen
    /// says so rather than pretending: a search can ask Yelp for "cheaper"
    /// and get Apple's answer.
    public var unappliedRefinements: Set<PlaceRefinement> {
        filters.requestedRefinements.subtracting(supportedRefinements)
    }

    /// "Another place": the place after `current`, wrapping to the first.
    /// Nil when there is no other place.
    public func place(after current: Place) -> Place? {
        guard places.count > 1, let index = places.firstIndex(where: { $0.id == current.id }) else {
            return places.first { $0.id != current.id }
        }
        return places[(index + 1) % places.count]
    }
}
