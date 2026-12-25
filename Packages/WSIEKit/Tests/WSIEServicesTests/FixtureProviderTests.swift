import Foundation
import Testing
import WSIEData
@testable import WSIEServices

/// Each fixture supports what its real provider supports. Each provider's
/// `search` reports its own `unappliedQualifiers` rule on every path
/// (places found, none found, an empty ladder), and each fixture reports the
/// same, so a fixture cannot show a "not applied" state the app never
/// reaches or miss one it does. `theRulesLeaveUnappliedWhatEachProviderCannotDo`
/// pins the rules themselves.
struct FixtureProviderTests {
    static let searches = [
        DishSearch(term: "pho", fallback: "vietnamese"),
        DishSearch(term: "shawarma", fallback: "middle eastern", qualifiers: ["halal"]),
        DishSearch(term: "shawarma", fallback: "middle eastern", qualifiers: ["halal", "pescatarian", "kosher"]),
        // No term survives cleaning, so the ladder is empty: no place, and
        // the diet words still go unapplied.
        DishSearch(term: "<>", fallback: "  ", qualifiers: ["halal", "pescatarian"]),
    ]
    static let filters = [
        PlaceFilters.default,
        PlaceFilters.default.refined(.cheaper),
        PlaceFilters.default.refined(.openNow),
        PlaceFilters.default.refined(.closer).refined(.cheaper).refined(.openNow),
    ]
    static let queries = searches.flatMap { search in
        filters.map { ProviderQuery(search: search, origin: TestValues.origin, filters: $0) }
    }

    @Test func theRulesLeaveUnappliedWhatEachProviderCannotDo() {
        let query = ProviderQuery(
            search: DishSearch(term: "shawarma", fallback: "middle eastern", qualifiers: ["halal", "pescatarian", "kosher"]),
            origin: TestValues.origin,
            filters: .default
        )
        #expect(AppleSearchProvider.unappliedQualifiers(query) == ["halal", "pescatarian", "kosher"])
        #expect(YelpEdgeProvider.unappliedQualifiers(query) == ["pescatarian"])
    }

    /// Apple has no price or opening-hours filter; `wsie_nearby` has both.
    @Test func eachProviderSupportsWhatItCanApply() {
        #expect(AppleSearchProvider().supportedRefinements == [.closer])
        #expect(FixtureProvider.apple().supportedRefinements == [.closer])
        let yelp = YelpEdgeProvider(config: nil, installID: TestValues.installID, transport: StubTransport(always: StubTransport.failing(.timedOut)))
        #expect(yelp.supportedRefinements == [.closer, .cheaper, .openNow])
        #expect(FixtureProvider.yelp().supportedRefinements == yelp.supportedRefinements)
    }

    /// The recorded Yelp set holds a place over the price cap and a closed
    /// one. A fixture that supports neither filter shows both.
    @Test func aRefinementAFixtureDoesNotSupportFiltersNothing() async throws {
        let filters = PlaceFilters(radiusMeters: 3_000, sort: .bestMatch, priceMax: 1, openNow: true, limit: 10)
        let query = ProviderQuery(search: Self.searches[0], origin: TestValues.origin, filters: filters)
        let counts: [(supported: Set<PlaceRefinement>, shown: Int)] = [
            ([.closer, .cheaper, .openNow], 1), ([.cheaper], 2), ([.openNow], 2), ([.closer], 3),
        ]
        for (supported, shown) in counts {
            let fixture = FixtureProvider(source: .yelp, outcome: .places(PlaceFixtures.yelp, rung: 0), supportedRefinements: supported)
            #expect(try await fixture.search(query).places.count == shown, "\(supported)")
        }
    }

    /// A fixture reports only what the query asked for, whatever its rule
    /// says, as a real provider can.
    @Test func aFixtureLeavesUnappliedOnlyWhatTheQueryAskedFor() async throws {
        // Default filters and no diet words: nothing asked for.
        let query = ProviderQuery(search: DishSearch(term: "pho", fallback: "vietnamese"),
                                  origin: TestValues.origin, filters: .default)
        let outcomes: [FixtureProvider.Outcome] = [.places(PlaceFixtures.apple, rung: 0), .empty]
        for outcome in outcomes {
            let fixture = FixtureProvider(source: .apple, outcome: outcome,
                                          unappliedQualifiers: { _ in ["halal"] })
            let result = try await fixture.search(query)
            #expect(result.unappliedQualifiers.isEmpty)
        }
    }

    @Test func theAppleFixtureLeavesUnappliedWhatAppleDoes() async throws {
        let found = StubLocalSearch { _ in
            [LocalSearchHit(name: "P", coordinate: TestValues.origin, address: "1 Test St", website: nil, placeID: "p")]
        }
        let pairs: [(AppleSearchProvider, FixtureProvider)] = [
            (AppleSearchProvider(local: found), FixtureProvider.apple()),
            (AppleSearchProvider(local: StubLocalSearch { _ in [] }), FixtureProvider.apple(.empty)),
        ]
        for (real, fixture) in pairs {
            for query in Self.queries {
                try await Self.expectSameUnapplied(real, fixture, query)
            }
        }
    }

    @Test func theYelpFixtureLeavesUnappliedWhatYelpDoes() async throws {
        let pairs: [(String, FixtureProvider)] = [
            (TestValues.nearbyFixtureJSON, FixtureProvider.yelp()),
            (TestValues.emptyNearbyJSON, FixtureProvider.yelp(.empty)),
        ]
        for (json, fixture) in pairs {
            let real = YelpEdgeProvider(
                config: TestValues.config, installID: TestValues.installID,
                transport: StubTransport(always: StubTransport.status(200, json: json))
            )
            for query in Self.queries {
                try await Self.expectSameUnapplied(real, fixture, query)
            }
        }
    }

    private static func expectSameUnapplied(
        _ real: any RestaurantProvider, _ fixture: FixtureProvider, _ query: ProviderQuery,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let want = try await real.search(query)
        let got = try await fixture.search(query)
        #expect(got.places.isEmpty == want.places.isEmpty, "\(query)", sourceLocation: sourceLocation)
        #expect(got.unappliedQualifiers == want.unappliedQualifiers, "\(query)", sourceLocation: sourceLocation)
    }
}
