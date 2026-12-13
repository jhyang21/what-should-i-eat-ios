import Foundation
import Testing
import WSIEData
@testable import WSIEServices

struct PlaceLookupTests {
    private static let stableFixtures = (PlaceFixtures.yelp + PlaceFixtures.apple).filter(\.hasStableID)

    @Test func noLookupNeverFindsAPlace() async throws {
        for place in Self.stableFixtures {
            #expect(try await NoPlaceLookup().place(place.ref) == nil)
        }
    }

    /// The protocol's rules: an answer is the place itself, with no
    /// distance, because a lookup by id has no origin.
    @Test func theFixtureLookupFindsEveryStablePlaceWithoutDistance() async throws {
        #expect(Self.stableFixtures.contains { $0.source == .yelp })
        #expect(Self.stableFixtures.contains { $0.source == .apple })
        let lookup = FixturePlaceLookup()
        for fixture in Self.stableFixtures {
            let found = try #require(try await lookup.place(fixture.ref))
            #expect(found.distanceMeters == nil)
            #expect(found == fixture.withoutDistance())
        }
    }

    /// A made-up id was never saved, and no live lookup can find it.
    @Test func theFixtureLookupDoesNotFindAMadeUpID() async throws {
        let madeUp = try #require(PlaceFixtures.apple.first { !$0.hasStableID })
        #expect(try await FixturePlaceLookup().place(madeUp.ref) == nil)
    }

    @Test func theFixtureLookupDoesNotFindAnUnknownRef() async throws {
        #expect(try await FixturePlaceLookup().place(PlaceRef(source: .yelp, id: "unknownPlace")) == nil)
    }

    @Test func theFixtureLookupThrowsItsFailure() async throws {
        let ref = try #require(Self.stableFixtures.first).ref
        await #expect(throws: ProviderFailure.offline) {
            try await FixturePlaceLookup(.failure(.offline)).place(ref)
        }
    }

    @Test func theFixtureLookupLogsEveryRefInOrder() async throws {
        let refs = Self.stableFixtures.map(\.ref).reversed()
        let lookup = FixturePlaceLookup()
        for ref in refs { _ = try await lookup.place(ref) }
        #expect(lookup.lookups == Array(refs))
    }

    @Test func theFixtureLookupHonoursCancellation() async throws {
        let ref = try #require(Self.stableFixtures.first).ref
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await FixturePlaceLookup().place(ref)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

/// G6: the provider that holds the tour's loading state.
struct WaitsUntilCancelledTests {
    /// Polls until `provider` has a query. The cap only turns a hang into a
    /// failure; the wait ends as soon as the query lands.
    private func waitForQuery(_ provider: FixtureProvider) async throws {
        var tries = 0
        while provider.queries.isEmpty, tries < 1_000 {
            try await Task.sleep(for: .milliseconds(10))
            tries += 1
        }
        try #require(provider.queries.count == 1)
    }

    /// Had the search answered, `task.value` would return instead of
    /// throwing.
    @Test func itAnswersOnlyWithCancellation() async throws {
        let yelp = FixtureProvider.yelp(.waitsUntilCancelled)
        let query = ProviderQuery(
            search: TestValues.pho,
            origin: TestValues.origin,
            filters: PlaceFilters(radiusMeters: PlaceFilters.defaultRadiusMeters, sort: .bestMatch, priceMax: nil,
                                  openNow: false, limit: PlaceFilters.defaultLimit)
        )
        let task = Task { try await yelp.search(query) }
        try await waitForQuery(yelp)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// The tour's `nearby-loading` state: the coordinator waits on Yelp and
    /// never falls back to Apple, so the screen stays on `.searching`.
    @Test func theCoordinatorWaitsAndNeverFallsBack() async throws {
        let yelp = FixtureProvider.yelp(.waitsUntilCancelled)
        let apple = FixtureProvider.apple()
        let coordinator = RestaurantSearchCoordinator(
            providers: [yelp, apple],
            location: FixedLocationService(authorization: .authorized),
            geocoder: FixedGeocoder(),
            reachability: FixedReachability(online: true),
            cache: nil
        )
        let task = Task { try await coordinator.search(NearbyRequest(search: TestValues.pho, origin: .currentLocation)) }
        try await waitForQuery(yelp)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(apple.queries.isEmpty)
    }
}
