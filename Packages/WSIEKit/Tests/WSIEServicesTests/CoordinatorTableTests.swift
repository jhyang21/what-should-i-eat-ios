import Foundation
import MapKit
import Testing
import WSIEData
@testable import WSIEServices

/// The failure table: every Yelp outcome × every Apple outcome × every way
/// to get an origin × online and offline, through the real
/// `YelpEdgeProvider` over a stub transport, with the recorded Apple set as
/// the next provider.
///
/// This table is the contract for `RestaurantSearchCoordinator`. A change
/// that moves any row must change the row here, on purpose.
struct CoordinatorTableTests {
    enum YelpMode: String, CaseIterable, Sendable {
        case ok
        case empty
        case serverError
        case rateLimited
        case timeout
        case malformed
        case missingKey

        /// Why Yelp was passed over, or nil when it found places.
        var expectedReason: FallbackReason? {
            switch self {
            case .ok: nil
            case .empty: .empty
            case .serverError: .failed(.server(status: 502))
            case .rateLimited: .failed(.rateLimited)
            case .timeout: .failed(.timeout)
            case .malformed: .failed(.malformed)
            case .missingKey: .failed(.notConfigured)
            }
        }

        var responder: StubTransport.Responder {
            switch self {
            case .ok: StubTransport.status(200, json: TestValues.nearbyFixtureJSON)
            case .empty: StubTransport.status(200, json: TestValues.emptyNearbyJSON)
            case .serverError: StubTransport.status(502, json: #"{"error":"upstream"}"#)
            case .rateLimited: StubTransport.status(429, json: #"{"error":"rate_limited"}"#, headers: ["Retry-After": "60"])
            case .timeout: StubTransport.failing(.timedOut)
            case .malformed: StubTransport.status(200, json: #"{"source":"yelp","places":"#)
            // Never called: no config means no request.
            case .missingKey: StubTransport.status(500)
            }
        }
    }

    enum AppleMode: String, CaseIterable, Sendable {
        case ok
        case empty
        case failed

        var outcome: FixtureProvider.Outcome {
            switch self {
            case .ok: .places(PlaceFixtures.apple, rung: 0)
            case .empty: .empty
            case .failed: .failure(.unavailable)
            }
        }

        /// Why Apple was passed over, or nil when it found places.
        var expectedReason: FallbackReason? {
            switch self {
            case .ok: nil
            case .empty: .empty
            case .failed: .failed(.unavailable)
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
        let apple: AppleMode
        let location: LocationMode
        let network: NetworkMode
        var testDescription: String {
            "yelp \(yelp.rawValue) × apple \(apple.rawValue) × \(location.rawValue) × \(network.rawValue)"
        }
    }

    static let rows: [Row] = YelpMode.allCases.flatMap { yelp in
        AppleMode.allCases.flatMap { apple in
            LocationMode.allCases.flatMap { location in
                NetworkMode.allCases.map { Row(yelp: yelp, apple: apple, location: location, network: $0) }
            }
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
        let apple = FixtureProvider.apple(row.apple.outcome)
        let location = FixedLocationService(authorization: row.location == .authorized ? .authorized : .denied)
        let origin: OriginRequest = row.location == .typedPlace ? .typed("San Francisco") : .currentLocation
        let coordinator = RestaurantSearchCoordinator(
            providers: [yelp, apple],
            location: location,
            geocoder: FixedGeocoder(),
            reachability: FixedReachability(online: row.network == .online),
            cache: nil,
            activity: SearchActivity()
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

        #expect(transport.callCount == (row.yelp == .missingKey ? 0 : 1))

        // Yelp found places: it wins and Apple is never asked.
        guard let yelpReason = row.yelp.expectedReason else {
            guard case .results(let results) = state else {
                Issue.record("expected Yelp results, got \(state)")
                return
            }
            #expect(results.source == .yelp)
            #expect(results.fallbacks.isEmpty)
            #expect(!results.isFallback)
            #expect(results.places.map(\.ref.id) == PlaceFixtures.yelp.map(\.ref.id))
            #expect(results.matchedTerm == "pho")
            #expect(results.attribution == .yelpDefault)
            #expect(results.origin.kind == (row.location == .typedPlace ? .typed : .device))
            Self.expectOneSource(results)
            #expect(apple.queries.isEmpty)
            return
        }

        // Yelp was passed over, so Apple is asked once.
        #expect(apple.queries.count == 1)
        let yelpFallback = ProviderFallback(source: .yelp, reason: yelpReason)

        switch (yelpReason, row.apple.expectedReason) {
        case (_, nil):
            // Apple found places.
            guard case .results(let results) = state else {
                Issue.record("expected Apple results, got \(state)")
                return
            }
            #expect(results.source == .apple)
            #expect(results.fallbacks == [yelpFallback])
            #expect(results.isFallback)
            #expect(results.places.allSatisfy { $0.rating == nil })
            #expect(results.attribution == nil)
            #expect(results.origin.kind == (row.location == .typedPlace ? .typed : .device))
            Self.expectOneSource(results)

        case (.empty, let appleReason?):
            // Yelp answered empty and Apple found nothing: the first empty
            // answer stands, even when Apple failed.
            guard case .empty(let results) = state else {
                Issue.record("expected Yelp's empty answer, got \(state)")
                return
            }
            #expect(results.source == .yelp)
            #expect(results.places.isEmpty)
            #expect(results.attribution == .yelpDefault)
            #expect(results.fallbacks == [ProviderFallback(source: .apple, reason: appleReason)])
            #expect(!results.isFallback)

        case (.failed, .empty?):
            // Yelp failed and Apple answered empty.
            guard case .empty(let results) = state else {
                Issue.record("expected Apple's empty answer, got \(state)")
                return
            }
            #expect(results.source == .apple)
            #expect(results.places.isEmpty)
            #expect(results.fallbacks == [yelpFallback])
            #expect(results.isFallback)

        case (.failed, .failed(let appleFailure)?):
            // Nobody answered.
            #expect(state == .providerDown(failures: [
                yelpFallback,
                ProviderFallback(source: .apple, failure: appleFailure),
            ]))
        }
    }

    /// One source per list, ratings included.
    private static func expectOneSource(_ results: PlaceResults) {
        #expect(results.places.allSatisfy { $0.source == results.source })
        #expect(results.places.allSatisfy { $0.rating == nil || $0.rating?.source == results.source })
    }

    /// The rows the empty-fallback rule added stay in the table.
    @Test func theTableCoversEveryYelpAndAppleOutcome() {
        #expect(Self.rows.count == YelpMode.allCases.count * AppleMode.allCases.count
            * LocationMode.allCases.count * NetworkMode.allCases.count)
        for apple in AppleMode.allCases {
            #expect(Self.rows.contains { $0.yelp == .empty && $0.apple == apple && $0.network == .online })
        }
    }
}

/// A geocoder that fails with an error outside `ProviderFailure`.
private struct ThrowingGeocoder: PlaceGeocoding {
    func resolve(_ text: String) async throws -> [ResolvedOrigin] {
        throw URLError(.badServerResponse)
    }
}

/// Rows outside the main table: the other ways a search ends. The time
/// limit bounds the tests that hold a provider open.
@Suite(.timeLimit(.minutes(1)))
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
            cache: cache,
            activity: SearchActivity()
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

    @Test func anEmptyAnswerPassesToTheNextProviderAndIsRecordedAsEmpty() async throws {
        let apple = FixtureProvider.apple()
        let state = try await coordinator(providers: [FixtureProvider.yelp(.empty), apple])
            .search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        guard case .results(let results) = state else {
            Issue.record("expected Apple results, got \(state)")
            return
        }
        #expect(results.source == .apple)
        #expect(results.fallbacks == [ProviderFallback(source: .yelp, reason: .empty)])
        #expect(results.fallbacks.first?.failure == nil)
        #expect(results.isFallback)
        #expect(apple.queries.count == 1)
    }

    @Test func emptyIsTheFirstEmptyAnswerWithEveryOtherProviderRecorded() async throws {
        // Fails, then empty, then empty: the first empty answer stands.
        let first = PlaceSource("first")
        let state = try await coordinator(providers: [
            FixtureProvider(source: first, outcome: .failure(.timeout)),
            FixtureProvider.yelp(.empty),
            FixtureProvider.apple(.empty),
        ]).search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        guard case .empty(let results) = state else {
            Issue.record("expected empty, got \(state)")
            return
        }
        #expect(results.source == .yelp)
        #expect(results.isFallback)
        #expect(results.fallbacks == [
            ProviderFallback(source: first, failure: .timeout),
            ProviderFallback(source: .apple, reason: .empty),
        ])
    }

    @Test func anEmptyAnswerIsCachedLikeAnyOther() async throws {
        let cache = PlaceCache(lifetime: 600, clock: FixedElapsedClock())
        let yelp = FixtureProvider.yelp(.empty)
        let apple = FixtureProvider.apple(.empty)
        let search = coordinator(providers: [yelp, apple], cache: cache)
        let request = NearbyRequest(search: TestValues.pho, origin: .currentLocation)

        let first = try await search.search(request)
        let second = try await search.search(request)
        #expect(first == second)
        #expect(yelp.queries.count == 1)
        #expect(apple.queries.count == 1)
    }

    @Test func everyDietWordTheProviderLeftOutReachesTheScreen() async throws {
        // halal and pescatarian both active; the edge takes halal only.
        let transport = StubTransport(always: StubTransport.status(200, json: TestValues.nearbyFixtureJSON))
        let yelp = YelpEdgeProvider(config: TestValues.config, installID: TestValues.installID, transport: transport)
        let search = DishSearch(term: "shawarma", fallback: "middle eastern", qualifiers: ["halal", "pescatarian"])
        let state = try await coordinator(providers: [yelp])
            .search(NearbyRequest(search: search, origin: .currentLocation))
        guard case .results(let results) = state else {
            Issue.record("expected results, got \(state)")
            return
        }
        #expect(results.unappliedQualifiers == ["pescatarian"])
    }

    /// The results offer what the provider that answered can apply, and name
    /// what else was asked for: "cheaper" and "open now", asked of Yelp, are
    /// said to be left out once Apple answers. Empty results do the same.
    @Test(arguments: [false, true])
    func theResultsCarryTheAnsweringProvidersRefinements(empty: Bool) async throws {
        let filters = PlaceFilters.default.refined(.cheaper).refined(.openNow)
        let request = NearbyRequest(search: TestValues.pho, origin: .currentLocation, filters: filters)
        func results(_ providers: [any RestaurantProvider]) async throws -> PlaceResults {
            switch try await coordinator(providers: providers).search(request) {
            case .results(let results) where !empty: return results
            case .empty(let results) where empty: return results
            case let state: throw UnexpectedState(state: state)
            }
        }
        let yelp = try await results([empty ? FixtureProvider.yelp(.empty) : FixtureProvider.yelp()])
        #expect(yelp.supportedRefinements == [.closer, .cheaper, .openNow])
        #expect(yelp.unappliedRefinements.isEmpty)

        let apple = try await results([
            FixtureProvider.yelp(.failure(.timeout)), empty ? FixtureProvider.apple(.empty) : FixtureProvider.apple(),
        ])
        #expect(apple.supportedRefinements == [.closer])
        #expect(apple.unappliedRefinements == [.cheaper, .openNow])
    }

    private struct UnexpectedState: Error { let state: NearbyState }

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

    @Test(arguments: [
        ProviderFailure.unavailable,
        .rateLimited,
        .timeout,
        .server(status: 503),
    ])
    func aGeocoderOutageIsALookupFailureNotNoMatch(_ failure: ProviderFailure) async throws {
        let yelp = FixtureProvider.yelp()
        let state = try await coordinator(providers: [yelp], geocoder: FixedGeocoder(failure: failure))
            .search(NearbyRequest(search: TestValues.pho, origin: .typed(" 94102 ")))
        #expect(state == .locationNeeded(.placeLookupFailed("94102")))
        #expect(yelp.queries.isEmpty)
    }

    @Test func aNonProviderGeocoderErrorIsALookupFailure() async throws {
        let state = try await coordinator(providers: [FixtureProvider.yelp()], geocoder: ThrowingGeocoder())
            .search(NearbyRequest(search: TestValues.pho, origin: .typed("94102")))
        #expect(state == .locationNeeded(.placeLookupFailed("94102")))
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
        let place = try Place(ref: PlaceRef(source: source, id: "e1"), name: "Example Place", rating: 9.1)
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
        let clock = FixedElapsedClock()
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
        let cache = PlaceCache(lifetime: 600, clock: FixedElapsedClock())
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

    // MARK: App Attest through the coordinator

    @Test func theAttestedPathSignsTheSearchAndShowsYelp() async throws {
        let transport = StubTransport(always: AppAttestClientTests.edge(attestStatus: 204))
        let attestor = AppAttestClient(
            config: TestValues.config, transport: transport, clock: FixedClock(AppAttestClientTests.now),
            keys: StubAttestKeys(), store: InMemoryAttestStateStore()
        )
        await attestor.prepare(installID: TestValues.installID)
        let yelp = YelpEdgeProvider(config: TestValues.config, installID: TestValues.installID, transport: transport, attestor: attestor)
        let apple = FixtureProvider.apple()

        let state = try await coordinator(providers: [yelp, apple])
            .search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        guard case .results(let results) = state else {
            Issue.record("expected Yelp results, got \(state)")
            return
        }
        #expect(results.source == .yelp)
        #expect(apple.queries.isEmpty)
        let sent = try #require(transport.requests.last)
        #expect(!AppAttestClientTests.isRegistration(sent))
        #expect(sent.value(forHTTPHeaderField: AttestHeaders.keyID) == "key-1")
        #expect(sent.value(forHTTPHeaderField: AttestHeaders.assertion) == Data("key-1".utf8).base64EncodedString())
    }

    struct AttestRow: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let answers: [StubTransport.Responder]
        let source: PlaceSource
        let fallbacks: [ProviderFallback]
        let calls: Int
    }

    static let attestFailed = StubTransport.status(401, json: #"{"error":"attest_failed"}"#)
    static let yelpAnswer = StubTransport.status(200, json: TestValues.nearbyFixtureJSON)

    static let attestRows: [AttestRow] = [
        AttestRow(testDescription: "grace: a refused key retries without and shows Yelp",
                  answers: [attestFailed, yelpAnswer], source: .yelp, fallbacks: [], calls: 2),
        AttestRow(testDescription: "enforce: refused twice falls back to Apple",
                  answers: [attestFailed, attestFailed], source: .apple,
                  fallbacks: [ProviderFallback(source: .yelp, failure: .attestRejected)], calls: 2),
    ]

    @Test(arguments: attestRows)
    func aRefusedKeyThroughTheCoordinator(_ row: AttestRow) async throws {
        let transport = StubTransport(row.answers)
        let attestor = StubAttestor(headers: ["x-wsie-key-id": "key-1", "x-wsie-assertion": "c2lnbmF0dXJl"])
        let yelp = YelpEdgeProvider(config: TestValues.config, installID: TestValues.installID, transport: transport, attestor: attestor)

        let state = try await coordinator(providers: [yelp, FixtureProvider.apple()])
            .search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        guard case .results(let results) = state else {
            Issue.record("expected results, got \(state)")
            return
        }
        #expect(results.source == row.source)
        #expect(results.fallbacks == row.fallbacks)
        #expect(transport.callCount == row.calls)
        #expect(transport.requests.last?.value(forHTTPHeaderField: AttestHeaders.keyID) == nil)
    }

    // MARK: Apple's own errors through the coordinator

    @Test func appleOfflineBehindMapKitsWrapperIsOffline() async throws {
        let local = StubLocalSearch { _ in
            throw MKError(.serverFailure, userInfo: [NSUnderlyingErrorKey: URLError(.notConnectedToInternet)])
        }
        let state = try await coordinator(providers: [FixtureProvider.yelp(.failure(.unavailable)), AppleSearchProvider(local: local)])
            .search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        #expect(state == .offline)
    }

    @Test func anAppleOutageIsProviderDown() async throws {
        let local = StubLocalSearch { _ in throw MKError(.serverFailure) }
        let state = try await coordinator(providers: [FixtureProvider.yelp(.failure(.unavailable)), AppleSearchProvider(local: local)])
            .search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        #expect(state == .providerDown(failures: [
            ProviderFallback(source: .yelp, failure: .unavailable),
            ProviderFallback(source: .apple, failure: .unavailable),
        ]))
    }

    @Test func cancellationIsThrownNotReported() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await coordinator(providers: [FixtureProvider.yelp()])
                .search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// How long the search must still be running after Yelp's query lands.
    /// A provider that gives up at once ends the search within a few
    /// scheduler turns, far inside this. Too short only lets such a
    /// provider slip through on a slow runner; it can never fail a waiting
    /// one. Owner: services tests; change it if CI shows the window missing
    /// a known-bad mutant.
    static let stillRunningWindow = Duration.milliseconds(200)

    /// G6, the tour's `nearby-loading` state: the search is still running
    /// a while after Yelp's query lands, never falls back to Apple, and
    /// ends only when cancelled.
    @Test func aWaitingProviderHoldsTheSearchWithoutFallback() async throws {
        let yelp = FixtureProvider.yelp(.waitsUntilCancelled)
        let apple = FixtureProvider.apple()
        let ended = Latch()
        let task = Task {
            defer { ended.open() }
            return try await coordinator(providers: [yelp, apple])
                .search(NearbyRequest(search: TestValues.pho, origin: .currentLocation))
        }
        try await Wait.until("Yelp queried") { !yelp.queries.isEmpty }
        try #require(yelp.queries.count == 1)
        // A provider that gave up at once, even by throwing
        // `CancellationError`, would have ended the search by now; the
        // expectation on `task.value` below cannot tell that apart.
        try await Task.sleep(for: Self.stillRunningWindow)
        #expect(!ended.isOpen)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(apple.queries.isEmpty)
    }
}
