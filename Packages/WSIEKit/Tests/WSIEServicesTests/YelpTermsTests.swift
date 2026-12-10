import Foundation
import Testing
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

    @Test func aCachedResultIsGoneAtItsLifetime() async {
        let clock = FixedClock(Date(timeIntervalSince1970: 1_800_000_000))
        let cache = PlaceCache(lifetime: 10 * 86_400, clock: clock)
        let query = ProviderQuery(search: TestValues.pho, origin: TestValues.origin, filters: .default)
        let key = PlaceCache.Key(query: query, source: .yelp)
        await cache.store(ProviderResult(places: PlaceFixtures.yelp, matchedTerm: "pho", rung: 0, attribution: .yelpDefault), for: key)

        clock.advance(by: 86_399)
        #expect(await cache.result(for: key) != nil)
        clock.advance(by: 1)
        #expect(await cache.result(for: key) == nil)
        #expect(await cache.count == 0)
    }

    @Test func theCacheIsBounded() async {
        let clock = FixedClock(Date(timeIntervalSince1970: 1_800_000_000))
        let cache = PlaceCache(clock: clock)
        for index in 0..<(PlaceCache.capacity + 5) {
            clock.advance(by: 1)
            let search = DishSearch(term: "dish \(index)", fallback: "food")
            let key = PlaceCache.Key(query: ProviderQuery(search: search, origin: TestValues.origin, filters: .default), source: .yelp)
            await cache.store(ProviderResult(places: [], matchedTerm: nil, rung: nil, attribution: nil), for: key)
        }
        #expect(await cache.count == PlaceCache.capacity)
    }

    // MARK: Never mix Yelp ratings with others

    @Test func aRatingCarriesThePlacesOwnSource() {
        let yelp = Place(ref: PlaceRef(source: .yelp, id: "y"), name: "Y", rating: 4, reviewCount: 10)
        let other = Place(ref: PlaceRef(source: PlaceSource("other"), id: "o"), name: "O", rating: 4)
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
            origin: origin, filters: .default
        )
        #expect(mixed.places.map(\.ref) == PlaceFixtures.yelp.map(\.ref))

        let apple = PlaceResults(
            source: .apple, places: PlaceFixtures.apple + PlaceFixtures.yelp,
            matchedTerm: "pho", rung: 0, attribution: nil, origin: origin, filters: .default
        )
        #expect(apple.places.allSatisfy { $0.rating == nil })
    }

    @Test func appleFixturesCarryNoRatings() {
        #expect(PlaceFixtures.apple.allSatisfy { $0.rating == nil && $0.source == .apple })
        #expect(PlaceFixtures.yelp.allSatisfy { $0.rating?.source == .yelp })
    }

    @Test func badProviderValuesAreDroppedNotShown() {
        let place = Place(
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
}
