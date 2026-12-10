import Foundation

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
public struct RestaurantSearchCoordinator: Sendable {
    private let providers: [any RestaurantProvider]
    private let location: any LocationProviding
    private let geocoder: any PlaceGeocoding
    private let reachability: any ReachabilityProviding
    private let cache: PlaceCache?

    /// - Parameter providers: most preferred first (the app: Yelp, then
    ///   Apple).
    public init(
        providers: [any RestaurantProvider],
        location: any LocationProviding,
        geocoder: any PlaceGeocoding,
        reachability: any ReachabilityProviding,
        cache: PlaceCache? = PlaceCache()
    ) {
        self.providers = providers
        self.location = location
        self.geocoder = geocoder
        self.reachability = reachability
        self.cache = cache
    }

    /// Throws only `CancellationError`.
    public func search(_ request: NearbyRequest) async throws -> NearbyState {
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
        // The first empty answer, and where its own entry sits in `fallbacks`.
        var firstEmpty: (source: PlaceSource, result: ProviderResult, index: Int)?
        for provider in providers {
            try Task.checkCancellation()
            let key = PlaceCache.Key(query: query, source: provider.source)
            let result: ProviderResult
            if let cached = await cache?.result(for: key) {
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
                await cache?.store(result, for: key)
            }
            let results = Self.results(provider.source, result, origin: origin, request: request,
                                       fallbacks: fallbacks, isFallback: !fallbacks.isEmpty)
            if !results.places.isEmpty { return .results(results) }
            if firstEmpty == nil { firstEmpty = (source: provider.source, result: result, index: fallbacks.count) }
            fallbacks.append(ProviderFallback(source: provider.source, reason: .empty))
        }
        guard let firstEmpty else { return .providerDown(failures: fallbacks) }
        var others = fallbacks
        others.remove(at: firstEmpty.index)
        return .empty(Self.results(firstEmpty.source, firstEmpty.result, origin: origin, request: request,
                                   fallbacks: others, isFallback: firstEmpty.index > 0))
    }

    private static func results(
        _ source: PlaceSource,
        _ result: ProviderResult,
        origin: ResolvedOrigin,
        request: NearbyRequest,
        fallbacks: [ProviderFallback],
        isFallback: Bool
    ) -> PlaceResults {
        PlaceResults(
            source: source,
            places: result.places,
            matchedTerm: result.matchedTerm,
            rung: result.rung,
            attribution: result.attribution,
            unappliedRefinements: result.unappliedRefinements,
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
                switch failure {
                case .notDetermined: return .failure(.need(.notDetermined))
                case .denied: return .failure(.need(.denied))
                case .restricted: return .failure(.need(.restricted))
                case .unavailable: return .failure(.need(.unavailable))
                }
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
