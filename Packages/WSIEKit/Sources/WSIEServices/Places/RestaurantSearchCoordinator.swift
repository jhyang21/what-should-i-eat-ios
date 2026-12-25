import Foundation
import WSIEData

/// One search, as the places screen asks for it.
public struct NearbyRequest: Sendable, Hashable {
    public let search: DishSearch
    public let origin: OriginRequest
    public let filters: PlaceFilters

    public init(search: DishSearch, origin: OriginRequest, filters: PlaceFilters = .default) {
        self.search = search
        self.origin = origin
        self.filters = filters
    }

    /// The same search with one refinement applied.
    public func refined(_ refinement: PlaceRefinement, current: Place? = nil) -> NearbyRequest {
        NearbyRequest(search: search, origin: origin, filters: filters.refined(refinement, current: current))
    }

    /// The same search with one refinement taken off.
    public func without(_ refinement: PlaceRefinement) -> NearbyRequest {
        NearbyRequest(search: search, origin: origin, filters: filters.without(refinement))
    }
}

/// Finds places for a dish: resolves where to search from, then asks each
/// provider in order until one finds a place.
///
/// Provider-neutral: it knows providers only through `RestaurantProvider`
/// and `ProviderFailure`. Adding one is a new entry in `providers`.
///
/// Rules, in order:
/// 1. Offline (by `reachability`) → `.offline`; nothing is asked.
/// 2. No origin → `.locationNeeded`. It never prompts and never makes up a
///    location. A typed place the geocoder could not look up is
///    `.placeLookupFailed`, kept apart from `.placeNotFound` (no match).
/// 3. A cached answer from a provider, while fresh, stands in for asking it.
///    Every answer is cached per provider, empty ones too.
/// 4. The first provider that finds a place wins. One that answers empty
///    (after its whole ladder) or fails is passed over and recorded in
///    `fallbacks` with its reason, except a `.offline` failure, which ends
///    the search as `.offline`. Results always hold one provider's places.
/// 5. None found a place but at least one answered → `.empty`, holding the
///    first empty answer. All failed → `.providerDown`.
/// 6. Each search is marked on `activity` from start to end, so lookups by
///    ref wait for it (`LivePlaceLookup`).
public struct RestaurantSearchCoordinator: Sendable {
    private let providers: [any RestaurantProvider]
    private let location: any LocationProviding
    private let geocoder: any PlaceGeocoding
    private let reachability: any ReachabilityProviding
    /// The sources it asks, in order. The features' Yelp copy follows it
    /// (`FeatureDependencies.asksYelp`).
    public var sources: [PlaceSource] { providers.map { $0.source } }
    /// Public so the composition root's test can check that the root's
    /// `LivePlaceLookup` holds the same cache and search mark (app spec 6.3).
    public let cache: PlaceCache?
    public let activity: SearchActivity

    /// - Parameters:
    ///   - providers: most preferred first (the app: Yelp, when the build's
    ///     switch is on, then Apple).
    ///   - cache: the one `LivePlaceLookup` reads, so places a search showed
    ///     need no lookup; nil keeps nothing. No default, so every caller
    ///     chooses it.
    ///   - activity: the one `LivePlaceLookup` waits on. No default either:
    ///     the app root passes the same pair to both (app spec section 5,
    ///     R3 and R4).
    public init(
        providers: [any RestaurantProvider],
        location: any LocationProviding,
        geocoder: any PlaceGeocoding,
        reachability: any ReachabilityProviding,
        cache: PlaceCache?,
        activity: SearchActivity
    ) {
        self.providers = providers
        self.location = location
        self.geocoder = geocoder
        self.reachability = reachability
        self.cache = cache
        self.activity = activity
    }

    /// Throws only `CancellationError`.
    public func search(_ request: NearbyRequest) async throws -> NearbyState {
        try await activity.marking { try await run(request) }
    }

    private func run(_ request: NearbyRequest) async throws -> NearbyState {
        guard await reachability.isOnline() else { return .offline }
        try Task.checkCancellation()

        let origin: ResolvedOrigin
        switch try await resolveOrigin(request.origin) {
        case .success(let resolved): origin = resolved
        case .failure(.offline): return .offline
        case .failure(.need(let need)): return .locationNeeded(need)
        }

        let query = ProviderQuery(search: request.search, origin: origin.point, filters: request.filters)
        var fallbacks: [ProviderFallback] = []
        // The first empty answer; its own `.empty` entry is the first one in
        // `fallbacks`.
        var firstEmpty: (provider: any RestaurantProvider, result: ProviderResult)?
        for provider in providers {
            try Task.checkCancellation()
            let result: ProviderResult
            if let cached = await cache?.result(for: query, source: provider.source) {
                result = cached
            } else {
                do {
                    result = try await provider.search(query)
                } catch is CancellationError {
                    throw CancellationError()
                } catch let failure as ProviderFailure {
                    if failure == .offline { return .offline }
                    fallbacks.append(ProviderFallback(source: provider.source, failure: failure))
                    continue
                } catch {
                    fallbacks.append(ProviderFallback(source: provider.source, failure: .unavailable))
                    continue
                }
                await cache?.store(result, for: query, source: provider.source)
            }
            let results = Self.results(provider, result, origin: origin, request: request,
                                       fallbacks: fallbacks, isFallback: !fallbacks.isEmpty)
            if !results.places.isEmpty { return .results(results) }
            if firstEmpty == nil { firstEmpty = (provider: provider, result: result) }
            fallbacks.append(ProviderFallback(source: provider.source, reason: .empty))
        }
        guard let firstEmpty, let index = fallbacks.firstIndex(where: { $0.reason == .empty }) else {
            return .providerDown(failures: fallbacks)
        }
        var others = fallbacks
        others.remove(at: index)
        return .empty(Self.results(firstEmpty.provider, firstEmpty.result, origin: origin, request: request,
                                   fallbacks: others, isFallback: index > 0))
    }

    private static func results(
        _ provider: any RestaurantProvider,
        _ result: ProviderResult,
        origin: ResolvedOrigin,
        request: NearbyRequest,
        fallbacks: [ProviderFallback],
        isFallback: Bool
    ) -> PlaceResults {
        PlaceResults(
            source: provider.source,
            places: result.places,
            matchedTerm: result.matchedTerm,
            rung: result.rung,
            attribution: result.attribution,
            supportedRefinements: provider.supportedRefinements,
            unappliedQualifiers: result.unappliedQualifiers,
            origin: origin,
            filters: request.filters,
            fallbacks: fallbacks,
            isFallback: isFallback
        )
    }

    enum OriginFailure: Error, Hashable {
        case offline
        case need(LocationNeed)
    }

    func resolveOrigin(_ request: OriginRequest) async throws -> Result<ResolvedOrigin, OriginFailure> {
        switch request {
        case .resolved(let origin):
            return origin.point.isValid ? .success(origin) : .failure(.need(.unavailable))

        case .currentLocation:
            // Checked here as well as in `currentLocation()`, so rule 2 holds
            // for any `LocationProviding`.
            switch await location.authorization() {
            case .notDetermined: return .failure(.need(.notDetermined))
            case .denied: return .failure(.need(.denied))
            case .restricted: return .failure(.need(.restricted))
            case .authorized: break
            }
            do {
                let point = try await location.currentLocation()
                guard point.isValid else { return .failure(.need(.unavailable)) }
                return .success(ResolvedOrigin(point: point, kind: .device, label: nil))
            } catch is CancellationError {
                throw CancellationError()
            } catch let failure as LocationFailure {
                return .failure(.need(LocationNeed(failure)))
            } catch {
                return .failure(.need(.unavailable))
            }

        case .typed(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .failure(.need(.placeNotFound(text))) }
            do {
                guard let first = try await geocoder.resolve(trimmed).first(where: { $0.point.isValid }) else {
                    return .failure(.need(.placeNotFound(trimmed)))
                }
                return .success(first)
            } catch is CancellationError {
                throw CancellationError()
            } catch ProviderFailure.offline {
                return .failure(.offline)
            } catch {
                // The geocoder gave no answer: an outage is not "no match".
                return .failure(.need(.placeLookupFailed(trimmed)))
            }
        }
    }
}
