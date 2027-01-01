import Foundation
import Testing
import WSIEData
@testable import WSIEServices

/// Yelp's display and storage terms, held by types. Each test fails if the
/// type that carries the rule is loosened.
struct YelpTermsTests {
    // MARK: Store nothing from Yelp but business IDs

    @Test func onlyThePlaceReferenceCanBeEncoded() {
        // Cast through Any so the compiler cannot fold the checks away.
        func encodable(_ type: Any.Type) -> Bool { type is any Encodable.Type }
        func decodable(_ type: Any.Type) -> Bool { type is any Decodable.Type }

        #expect(encodable(PlaceRef.self) && decodable(PlaceRef.self))
        for type in [Place.self, SourcedRating.self, ProviderResult.self, PlaceResults.self, NearbyState.self] as [Any.Type] {
            #expect(!encodable(type), "\(type)")
            #expect(!decodable(type), "\(type)")
        }
    }

    @Test func aSavedReferenceHoldsOnlySourceAndID() throws {
        let ref = try #require(PlaceFixtures.yelp[0].savableRef)
        let data = try JSONEncoder().encode(ref)
        let object = try TestValues.jsonObject(data)
        #expect(Set(object.keys) == ["source", "id"])
        #expect(object["source"] as? String == "yelp")
        #expect(object["id"] as? String == "synthPho0000000000001a")
        #expect(try JSONDecoder().decode(PlaceRef.self, from: data) == PlaceFixtures.yelp[0].ref)
    }

    @Test func theCacheCannotHoldAnythingPastADay() {
        #expect(PlaceCache.maximumLifetime == 86_400)
        #expect(PlaceCache(lifetime: 7 * 86_400).lifetime == PlaceCache.maximumLifetime)
        #expect(PlaceCache(lifetime: .infinity).lifetime == PlaceCache.maximumLifetime)
        #expect(PlaceCache(lifetime: -5).lifetime == 0)
        #expect(PlaceCache.defaultLifetime <= PlaceCache.maximumLifetime)
    }

    private static let yelpAnswer = ProviderResult(places: PlaceFixtures.yelp, matchedTerm: "pho", rung: 0, attribution: .yelpDefault)

    private static func query(at origin: GeoPoint = TestValues.origin, filters: PlaceFilters = .default) -> ProviderQuery {
        ProviderQuery(search: TestValues.pho, origin: origin, filters: filters)
    }

    @Test func aCachedResultIsGoneAtItsLifetime() async {
        // Elapsed time, not the wall clock: setting the phone's clock back
        // cannot keep an entry alive.
        let clock = FixedElapsedClock()
        let cache = PlaceCache(lifetime: 10 * 86_400, clock: clock)
        await cache.store(Self.yelpAnswer, for: Self.query(), source: .yelp)

        clock.advance(by: 86_399)
        #expect(await cache.result(for: Self.query(), source: .yelp) != nil)
        clock.advance(by: 1)
        #expect(await cache.result(for: Self.query(), source: .yelp) == nil)
        #expect(await cache.count == 0)
    }

    @Test func theCacheIsBounded() async {
        let clock = FixedElapsedClock()
        let cache = PlaceCache(clock: clock)
        for index in 0..<(PlaceCache.capacity + 5) {
            clock.advance(by: 1)
            let search = DishSearch(term: "dish \(index)", fallback: "food")
            let query = ProviderQuery(search: search, origin: TestValues.origin, filters: .default)
            await cache.store(ProviderResult(places: [], matchedTerm: nil, rung: nil, attribution: nil), for: query, source: .yelp)
        }
        #expect(await cache.count == PlaceCache.capacity)
    }

    @Test func aHitFromANearbyPointMeasuresFromThatPoint() async throws {
        let cache = PlaceCache(clock: FixedElapsedClock())
        await cache.store(Self.yelpAnswer, for: Self.query(), source: .yelp)

        // About 30 m north: the same rounded key, other distances.
        let moved = GeoPoint(latitude: 37.784, longitude: TestValues.origin.longitude)
        let hit = try #require(await cache.result(for: Self.query(at: moved), source: .yelp))
        #expect(hit.places.map(\.ref) == PlaceFixtures.yelp.map(\.ref))
        for place in hit.places {
            let coordinate = try #require(place.coordinate)
            #expect(place.distanceMeters == moved.distance(to: coordinate).rounded(), "\(place.name)")
        }
        #expect(hit.places.map(\.distanceMeters) != PlaceFixtures.yelp.map(\.distanceMeters))
    }

    @Test func aDistanceThatCannotBeMeasuredAgainIsAMiss() async throws {
        let cache = PlaceCache(clock: FixedElapsedClock())
        let noPoint = try Place(ref: PlaceRef(source: .yelp, id: "no-point"), name: "No Point", distanceMeters: 400)
        let answer = ProviderResult(places: [noPoint], matchedTerm: "pho", rung: 0, attribution: .yelpDefault)
        await cache.store(answer, for: Self.query(), source: .yelp)

        #expect(await cache.result(for: Self.query(), source: .yelp) != nil, "same point: as stored")
        let moved = GeoPoint(latitude: 37.784, longitude: TestValues.origin.longitude)
        #expect(await cache.result(for: Self.query(at: moved), source: .yelp) == nil)
    }

    @Test func aHitSortedByDistanceIsSortedFromTheNewPoint() async throws {
        let filters = PlaceFilters.default.refined(.closer)
        #expect(filters.sort == .distance)
        let origin = TestValues.origin
        func place(_ id: String, north offset: Double) throws -> Place {
            let point = GeoPoint(latitude: origin.latitude + offset, longitude: origin.longitude)
            return try Place(ref: PlaceRef(source: .yelp, id: id), name: id,
                         distanceMeters: origin.distance(to: point).rounded(), coordinate: point)
        }
        // About 33 m south and 66 m north of the stored point.
        let answer = try [place("south", north: -0.0003), place("north", north: 0.0006)]
        let cache = PlaceCache(clock: FixedElapsedClock())
        await cache.store(ProviderResult(places: answer, matchedTerm: "pho", rung: 0, attribution: .yelpDefault),
                          for: Self.query(filters: filters), source: .yelp)

        // 44 m north, in the same rounded cell: now "north" is nearer.
        let moved = GeoPoint(latitude: origin.latitude + 0.0004, longitude: origin.longitude)
        try #require(moved.rounded(toPlaces: 3) == origin.rounded(toPlaces: 3))
        let hit = try #require(await cache.result(for: Self.query(at: moved, filters: filters), source: .yelp))
        #expect(hit.places.map(\.ref.id) == ["north", "south"])
    }

    // MARK: Never mix Yelp ratings with others

    @Test func aRatingCarriesThePlacesOwnSource() throws {
        let yelp = try Place(ref: PlaceRef(source: .yelp, id: "y"), name: "Y", rating: 4, reviewCount: 10)
        let other = try Place(ref: PlaceRef(source: PlaceSource("other"), id: "o"), name: "O", rating: 4)
        #expect(yelp.rating?.source == .yelp)
        #expect(other.rating?.source == PlaceSource("other"))
        #expect(yelp.rating != other.rating)
    }

    @Test func aResultListHoldsOneSourceOnly() {
        let origin = ResolvedOrigin(point: PlaceFixtures.origin, kind: .device, label: nil)
        let mixed = PlaceResults(
            source: .yelp,
            places: PlaceFixtures.apple + PlaceFixtures.yelp,
            matchedTerm: "pho", rung: 0, attribution: .yelpDefault,
            supportedRefinements: [], origin: origin, filters: .default
        )
        #expect(mixed.places.map(\.ref) == PlaceFixtures.yelp.map(\.ref))

        let apple = PlaceResults(
            source: .apple, places: PlaceFixtures.apple + PlaceFixtures.yelp,
            matchedTerm: "pho", rung: 0, attribution: nil,
            supportedRefinements: [], origin: origin, filters: .default
        )
        #expect(apple.places.allSatisfy { $0.rating == nil })
    }

    /// The Yelp list drops an entry `PlaceRef` refuses, so this catches a
    /// blank Yelp id. A blank Apple id is not dropped: the place shows under
    /// a synthetic ID and cannot be saved, so the Apple list's savable
    /// pattern is pinned instead.
    @Test func fixturesKeepEveryEntry() {
        #expect(PlaceFixtures.yelpEntries.allSatisfy { $0 != nil })
        #expect(PlaceFixtures.apple.map { $0.savableRef != nil } == [true, true, false])
        #expect(PlaceFixtures.storeApple.allSatisfy { $0.savableRef != nil })
    }

    @Test func appleFixturesCarryNoRatings() {
        #expect((PlaceFixtures.apple + PlaceFixtures.storeApple).allSatisfy { $0.rating == nil && $0.source == .apple })
        #expect(PlaceFixtures.yelp.allSatisfy { $0.rating?.source == .yelp })
    }

    @Test func badProviderValuesAreDroppedNotShown() throws {
        let place = try Place(
            ref: PlaceRef(source: .yelp, id: "x"), name: "X",
            distanceMeters: -4, coordinate: GeoPoint(latitude: 91, longitude: 0),
            rating: .nan, priceLevel: 7
        )
        #expect(place.distanceMeters == nil)
        #expect(place.coordinate == nil)
        #expect(place.rating == nil)
        #expect(place.priceLevel == nil)
        #expect(Place.priceLevel(fromDollars: "$$$") == 3)
        #expect(Place.priceLevel(fromDollars: "$$$$$") == nil)
        #expect(Place.priceLevel(fromDollars: "€€") == nil)
    }

    @Test func aPriceNeverBreaksBetweenItsSigns() throws {
        let shown = try (1...4).map { level in
            try Place(ref: PlaceRef(source: .yelp, id: "x"), name: "X", priceLevel: level).priceText
        }
        #expect(shown == ["$", "$\u{2060}$", "$\u{2060}$\u{2060}$", "$\u{2060}$\u{2060}$\u{2060}$"])
        #expect(try Place(ref: PlaceRef(source: .yelp, id: "x"), name: "X").priceText == nil)
    }
}
