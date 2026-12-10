import Foundation
import Testing
@testable import WSIEServices

/// The failure table: every Yelp outcome × every way to get an origin ×
/// online and offline, through the real `YelpEdgeProvider` over a stub
/// transport, with the recorded Apple set as the fallback.
///
/// This table is the contract for `RestaurantSearchCoordinator`. A change
/// that moves any row must change the row here, on purpose.
struct CoordinatorTableTests {
    enum YelpMode: String, CaseIterable, Sendable {
        case ok
        case serverError
        case rateLimited
        case timeout
        case malformed
        case missingKey

        /// Why Yelp was passed over, or nil when it answered.
        var expectedFailure: ProviderFailure? {
            switch self {
            case .ok: nil
            case .serverError: .server(status: 502)
            case .rateLimited: .rateLimited
            case .timeout: .timeout
            case .malformed: .malformed
            case .missingKey: .notConfigured
            }
        }

        var responder: StubTransport.Responder {
            switch self {
            case .ok: StubTransport.status(200, json: TestValues.nearbyFixtureJSON)
            case .serverError: StubTransport.status(502, json: #"{"error":"upstream"}"#)
            case .rateLimited: StubTransport.status(429, json: #"{"error":"rate_limited"}"#, headers: ["Retry-After": "60"])
            case .timeout: StubTransport.failing(.timedOut)
            case .malformed: StubTransport.status(200, json: #"{"source":"yelp","places":"#)
            // Never called: no config means no request.
            case .missingKey: StubTransport.status(500)
            }
        }
    }

    enum LocationMode: String, CaseIterable, Sendable {
        case authorized
        case denied
        case typedPlace
    }

    enum NetworkMode: String, CaseIterable, Sendable {
        case online
        case offline
    }

    struct Row: Sendable, CustomTestStringConvertible {
        let yelp: YelpMode
        let location: LocationMode
        let network: NetworkMode
        var testDescription: String { "\(yelp.rawValue) × \(location.rawValue) × \(network.rawValue)" }
    }

    static let rows: [Row] = YelpMode.allCases.flatMap { yelp in
        LocationMode.allCases.flatMap { location in
            NetworkMode.allCases.map { Row(yelp: yelp, location: location, network: $0) }
        }
    }

    @Test(arguments: rows)
    func row(_ row: Row) async throws {
        let transport = StubTransport(always: row.yelp.responder)
        let yelp = YelpEdgeProvider(
            config: row.yelp == .missingKey ? nil : TestValues.config,
            installID: TestValues.installID,
            transport: transport
        )
        let apple = FixtureProvider.apple()
        let location = FixedLocationService(authorization: row.location == .authorized ? .authorized : .denied)
        let origin: OriginRequest = row.location == .typedPlace ? .typed("San Francisco") : .currentLocation
        let coordinator = RestaurantSearchCoordinator(
            providers: [yelp, apple],
            location: location,
            geocoder: FixedGeocoder(),
            reachability: FixedReachability(online: row.network == .online),
            cache: nil
        )

        let state = try await coordinator.search(NearbyRequest(search: TestValues.pho, origin: origin))

        // Never prompts, whatever the row.
        #expect(location.promptCount == 0)

        if row.network == .offline {
            #expect(state == .offline)
            #expect(transport.callCount == 0)
            #expect(apple.queries.isEmpty)
            return
        }
        if row.location == .denied {
            #expect(state == .locationNeeded(.denied))
            #expect(transport.callCount == 0)
            #expect(apple.queries.isEmpty)
            return
        }

        guard case .results(let results) = state else {
            Issue.record("expected results, got \(state)")
            return
        }
        #expect(transport.callCount == (row.yelp == .missingKey ? 0 : 1))
        #expect(results.origin.kind == (row.location == .typedPlace ? .typed : .device))
        // One source per list, whichever answered.
        #expect(results.places.allSatisfy { $0.source == results.source })
        #expect(results.places.allSatisfy { $0.rating == nil || $0.rating?.source == results.source })

        if let failure = row.yelp.expectedFailure {
            #expect(results.source == .apple)
            #expect(results.fallbacks == [ProviderFallback(source: .yelp, failure: failure)])
            #expect(results.places.allSatisfy { $0.rating == nil })
            #expect(results.attribution == nil)
            #expect(apple.queries.count == 1)
        } else {
            #expect(results.source == .yelp)
            #expect(results.fallbacks.isEmpty)
            #expect(results.places.map(\.ref.id) == PlaceFixtures.yelp.map(\.ref.id))
            #expect(results.matchedTerm == "pho")
            #expect(results.attribution == .yelpDefault)
            #expect(apple.queries.isEmpty)
        }
    }
}

/// Rows outside the main table: the other ways a search ends.
struct CoordinatorEdgeTests {
    private func coordinator(
        providers: [any RestaurantProvider],
        location: any LocationProviding = FixedLocationService(authorization: .authorized),
        geocoder: any PlaceGeocoding = FixedGeocoder(),
        online: Bool = true,
        cache: PlaceCache? = nil
    ) -> RestaurantSearchCoordinator {
        RestaurantSearchCoordinator(
            providers: providers,
            location: location,
            geocoder: geocoder,
            reachability: FixedReachability(online: online),
            cache: cache
        )
    }

    @Test func everyProviderFailingIsProviderDown() async throws {
        let state = try await coordinator(providers: [
            FixtureProvider.yelp(.failure(.server(status: 502))),
            FixtureProvider.apple(.failure(.unavailable)),
        ]).search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        #expect(state == .providerDown(failures: [
            ProviderFallback(source: .yelp, failure: .server(status: 502)),
            ProviderFallback(source: .apple, failure: .unavailable),
        ]))
    }

    @Test func anEmptyYelpAnswerIsAnswerAndAppleIsNotAsked() async throws {
        let apple = FixtureProvider.apple()
        let state = try await coordinator(providers: [FixtureProvider.yelp(.empty), apple])
            .search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        guard case .empty(let results) = state else {
            Issue.record("expected empty, got \(state)")
            return
        }
        #expect(results.source == .yelp)
        #expect(apple.queries.isEmpty)
    }

    @Test func aTransportOfflineFailureEndsTheSearchAsOffline() async throws {
        let transport = StubTransport(always: StubTransport.failing(.notConnectedToInternet))
        let yelp = YelpEdgeProvider(config: TestValues.config, installID: TestValues.installID, transport: transport)
        let apple = FixtureProvider.apple()
        let state = try await coordinator(providers: [yelp, apple])
            .search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        #expect(state == .offline)
        #expect(apple.queries.isEmpty)
    }

    @Test(arguments: [
        (LocationAuthorization.notDetermined, LocationNeed.notDetermined),
        (.restricted, .restricted),
        (.denied, .denied),
    ])
    func noPermissionAsksForALocationWithoutPrompting(_ authorization: LocationAuthorization, _ need: LocationNeed) async throws {
        let location = FixedLocationService(authorization: authorization)
        let yelp = FixtureProvider.yelp()
        let state = try await coordinator(providers: [yelp], location: location)
            .search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        #expect(state == .locationNeeded(need))
        #expect(location.promptCount == 0)
        #expect(yelp.queries.isEmpty)
    }

    @Test func noFixAsksForALocation() async throws {
        let location = FixedLocationService(authorization: .authorized, fix: .failure(.unavailable))
        let state = try await coordinator(providers: [FixtureProvider.yelp()], location: location)
            .search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        #expect(state == .locationNeeded(.unavailable))
    }

    @Test func aTypedPlaceThatMatchesNowhereSaysSo() async throws {
        let yelp = FixtureProvider.yelp()
        let state = try await coordinator(providers: [yelp])
            .search(NearbyRequest(search: TestValues.pho, origin: .typed("  Nowhereville  ")))
        #expect(state == .locationNeeded(.placeNotFound("Nowhereville")))
        #expect(yelp.queries.isEmpty)
    }

    @Test func aTypedPlaceWhileTheGeocoderIsOfflineIsOffline() async throws {
        let state = try await coordinator(providers: [FixtureProvider.yelp()], geocoder: FixedGeocoder(failure: .offline))
            .search(NearbyRequest(search: TestValues.pho, origin: .typed("94102")))
        #expect(state == .offline)
    }

    @Test func aTypedPlaceSearchesFromTheGeocodedPoint() async throws {
        let yelp = FixtureProvider.yelp()
        let state = try await coordinator(providers: [yelp], location: FixedLocationService(authorization: .denied))
            .search(NearbyRequest(search: TestValues.pho, origin: .typed("94102")))
        guard case .results(let results) = state else {
            Issue.record("expected results, got \(state)")
            return
        }
        #expect(results.origin.label == "94102")
        #expect(yelp.queries.first?.origin == PlaceFixtures.origin)
    }

    @Test func aProviderThatSlipsInAnotherSourcesPlacesHasThemDropped() async throws {
        // A broken provider: labelled Yelp, returning an Apple place too.
        let mixed = FixtureProvider(
            source: .yelp,
            outcome: .places(PlaceFixtures.yelp + PlaceFixtures.apple, rung: 0)
        )
        let state = try await coordinator(providers: [mixed])
            .search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        guard case .results(let results) = state else {
            Issue.record("expected results, got \(state)")
            return
        }
        #expect(results.places.count == PlaceFixtures.yelp.count)
        #expect(results.places.allSatisfy { $0.source == .yelp })
    }

    @Test func aNewProviderSlotsInWithNoOtherChange() async throws {
        // A provider this module has never heard of, ahead of the others.
        let source = PlaceSource("example-provider")
        let place = Place(ref: PlaceRef(source: source, id: "e1"), name: "Example Place", rating: 9.1)
        let newcomer = FixtureProvider(source: source, outcome: .places([place], rung: 0))
        let state = try await coordinator(providers: [newcomer, FixtureProvider.yelp(), FixtureProvider.apple()])
            .search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        guard case .results(let results) = state else {
            Issue.record("expected results, got \(state)")
            return
        }
        #expect(results.source == source)
        #expect(results.places.first?.rating?.source == source)

        // And when it fails, the next in line answers.
        let failing = FixtureProvider(source: source, outcome: .failure(.timeout))
        let fallback = try await coordinator(providers: [failing, FixtureProvider.yelp()])
            .search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        guard case .results(let next) = fallback else {
            Issue.record("expected results, got \(fallback)")
            return
        }
        #expect(next.source == .yelp)
        #expect(next.fallbacks == [ProviderFallback(source: source, failure: .timeout)])
    }

    @Test func aCachedAnswerSavesACallUntilItExpires() async throws {
        let clock = FixedClock(Date(timeIntervalSince1970: 1_800_000_000))
        let cache = PlaceCache(lifetime: 60, clock: clock)
        let yelp = FixtureProvider.yelp()
        let search = coordinator(providers: [yelp], cache: cache)
        let request = NearbyRequest(search: TestValues.pho, origin: .currentLocation)

        _ = try await search.search(request)
        _ = try await search.search(request)
        #expect(yelp.queries.count == 1)

        clock.advance(by: 61)
        _ = try await search.search(request)
        #expect(yelp.queries.count == 2)
    }

    @Test func aFailedProviderIsAskedAgainNextTime() async throws {
        let cache = PlaceCache(lifetime: 600, clock: FixedClock(Date(timeIntervalSince1970: 1_800_000_000)))
        let yelp = FixtureProvider.yelp(.failure(.rateLimited))
        let apple = FixtureProvider.apple()
        let search = coordinator(providers: [yelp, apple], cache: cache)
        let request = NearbyRequest(search: TestValues.pho, origin: .currentLocation)

        _ = try await search.search(request)
        _ = try await search.search(request)
        #expect(yelp.queries.count == 2)
        // Apple's answer was cached.
        #expect(apple.queries.count == 1)
    }

    @Test func cancellationIsThrownNotReported() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await coordinator(providers: [FixtureProvider.yelp()])
                .search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
