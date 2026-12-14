import Foundation
import MapKit
import Synchronization
import Testing
import WSIEData
@testable import WSIEServices

struct DishSearchTests {
    @Test func theLadderRunsTermThenAlternatesThenFallback() {
        let search = DishSearch(term: "pho", alt: ["beef noodle soup", "bun bo hue"], fallback: "vietnamese")
        #expect(search.ladder == ["pho", "beef noodle soup", "bun bo hue", "vietnamese"])
    }

    @Test func aLongLadderKeepsTheFallbackLast() {
        let search = DishSearch(term: "a1", alt: ["b2", "c3", "d4", "e5"], fallback: "f6")
        #expect(search.ladder == ["a1", "b2", "c3", "f6"])
        #expect(search.ladder.count == DishSearch.maxRungs)
    }

    @Test func theTermStaysFirstWhenItIsAlsoTheFallback() {
        let search = DishSearch(term: "pho", alt: ["b2", "c3", "d4", "e5"], fallback: "pho")
        #expect(search.ladder == ["pho", "b2", "c3", "d4"])
    }

    @Test func theFallbackStaysLastWhenAnAlternateRepeatsIt() {
        let search = DishSearch(term: "pho", alt: ["vietnamese", "bun bo hue"], fallback: "vietnamese")
        #expect(search.ladder == ["pho", "bun bo hue", "vietnamese"])
    }

    @Test func duplicatesGoWhateverTheirCase() {
        let search = DishSearch(term: "Sushi", alt: ["sushi", "maki"], fallback: "SUSHI")
        #expect(search.ladder == ["Sushi", "maki"])
    }

    @Test func qualifiersTheEngineAppendedAreStripped() {
        // The engine's SearchQuery already reads "pho halal".
        let baked = DishSearch(term: "pho halal", alt: ["beef noodle soup halal"], fallback: "vietnamese halal", qualifiers: ["halal"])
        let raw = DishSearch(term: "pho", alt: ["beef noodle soup"], fallback: "vietnamese", qualifiers: ["Halal"])
        #expect(baked == raw)
        #expect(raw.ladder == ["pho", "beef noodle soup", "vietnamese"])
        #expect(raw.edgeQualifiers == ["halal"])
        #expect(raw.appleQueries == ["halal pho", "halal beef noodle soup", "halal vietnamese"])
    }

    @Test func twoQualifiersAreBothKeptInTheOrderGivenAndAppleGetsBoth() {
        // Catalogue preset order: halal before kosher.
        let search = DishSearch(term: "pastrami", fallback: "deli", qualifiers: ["halal", "kosher"])
        #expect(search.qualifiers == ["halal", "kosher"])
        #expect(search.edgeQualifiers == ["halal", "kosher"])
        #expect(search.appleQueries == ["halal kosher pastrami", "halal kosher deli"])
    }

    @Test func edgeQualifiersKeepOnlyTheWordsTheEdgeTakesInOrder() {
        let search = DishSearch(term: "pho", fallback: "vietnamese", qualifiers: ["pescatarian", "vegan", "halal"])
        #expect(search.qualifiers == ["pescatarian", "vegan", "halal"])
        #expect(search.edgeQualifiers == ["vegan", "halal"])
    }

    @Test(arguments: [
        ("crème brûlée", "crème brûlée"),
        ("mac & cheese", "mac & cheese"),
        ("phở", "phở"),
        ("  beef   pho ", "beef pho"),
        ("<script>pho</script>", "scriptphoscript"),
        ("-- spicy tuna", "spicy tuna"),
        ("pad thai!", "pad thai"),
        ("pho / bun", "pho bun"),
    ])
    func termsAreCleanedToTheServersCharacterSet(_ raw: String, _ expected: String) {
        #expect(SearchTermRules.sanitize(raw) == expected)
    }

    @Test func termsAreCutAtSixtyCodePoints() throws {
        let long = String(repeating: "é", count: 70)
        let cleaned = try #require(SearchTermRules.sanitize(long))
        #expect(cleaned.unicodeScalars.count == SearchTermRules.maxLength)
    }

    @Test(arguments: ["", "   ", "<>", "!!!", "&&"])
    func nothingUsableIsNil(_ raw: String) {
        #expect(SearchTermRules.sanitize(raw) == nil)
    }

    @Test func everyCleanedTermMatchesTheServersPattern() throws {
        // TERM_PATTERN in wsie_nearby/index.ts, counted in code points.
        let letterOrNumber: [Unicode.GeneralCategory] = [
            .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
            .decimalNumber, .letterNumber, .otherNumber,
        ]
        let samples = ["crème brûlée", "  beef   pho ", "<b>pho</b>", "-- x", "a—b", "食べ物", "Ñandú", "5 spice"]
        for raw in samples {
            let term = try #require(SearchTermRules.sanitize(raw))
            let scalars = Array(term.unicodeScalars)
            #expect(scalars.count <= 60)
            let first = scalars[0].properties.generalCategory
            #expect(letterOrNumber.contains(first), "\(raw)")
        }
    }
}

struct PlaceFiltersTests {
    @Test func closerHalvesTheRadiusDownToAFloor() {
        var filters = PlaceFilters.default
        filters = filters.refined(.closer)
        #expect(filters.radiusMeters == 1_500)
        #expect(filters.sort == .distance)
        for _ in 0..<5 { filters = filters.refined(.closer) }
        #expect(filters.radiusMeters == PlaceFilters.minimumRadiusMeters)
    }

    @Test func closerNeverWidensASmallRadius() {
        let small = PlaceFilters(radiusMeters: 300, sort: .bestMatch, priceMax: nil, openNow: false, limit: 10)
        #expect(small.refined(.closer).radiusMeters == 300)
    }

    @Test func requestedRefinementsFollowTheFilters() {
        #expect(PlaceFilters.default.requestedRefinements.isEmpty)
        #expect(PlaceFilters.default.refined(.cheaper).refined(.openNow).requestedRefinements == [.cheaper, .openNow])
    }

    @Test func cheaperStepsBelowTheShownPlace() {
        let pricey = PlaceFixtures.yelp[0] // "$$"
        #expect(PlaceFilters.default.refined(.cheaper, current: pricey).priceMax == 1)
        #expect(PlaceFilters.default.refined(.cheaper).priceMax == 2)
        #expect(PlaceFilters.default.refined(.cheaper).refined(.cheaper).priceMax == 1)
        #expect(PlaceFilters.default.refined(.cheaper).refined(.cheaper).refined(.cheaper).priceMax == 1)
    }

    @Test func withOpenNowChangesOnlyTheFlag() {
        let filters = PlaceFilters.default.refined(.closer).refined(.cheaper).refined(.openNow)
        let off = filters.withOpenNow(false)
        #expect(!off.openNow)
        #expect(off.radiusMeters == filters.radiusMeters)
        #expect(off.sort == filters.sort)
        #expect(off.priceMax == filters.priceMax)
        #expect(off.limit == filters.limit)
        #expect(off.withOpenNow(true) == filters)
    }

    @Test func openNowSetsTheFlag() {
        #expect(PlaceFilters.default.refined(.openNow).openNow)
    }

    @Test func anotherPlaceWalksTheListAndWraps() throws {
        let origin = ResolvedOrigin(point: PlaceFixtures.origin, kind: .device, label: nil)
        let results = PlaceResults(source: .yelp, places: PlaceFixtures.yelp, matchedTerm: "pho", rung: 0,
                                   attribution: .yelpDefault, origin: origin, filters: .default)
        let first = try #require(results.places.first)
        let second = try #require(results.place(after: first))
        #expect(second.id == results.places[1].id)
        let last = try #require(results.places.last)
        #expect(results.place(after: last)?.id == first.id)

        let single = PlaceResults(source: .yelp, places: [first], matchedTerm: "pho", rung: 0,
                                  attribution: nil, origin: origin, filters: .default)
        #expect(single.place(after: first) == nil)
    }
}

struct AppleSearchProviderTests {
    private func query(limit: Int = 10, radius: Int = 3_000, sort: PlaceSort = .bestMatch,
                       priceMax: Int? = nil, openNow: Bool = false) -> ProviderQuery {
        ProviderQuery(
            search: DishSearch(term: "pho", alt: ["beef noodle soup"], fallback: "vietnamese", qualifiers: ["halal"]),
            origin: TestValues.origin,
            filters: PlaceFilters(radiusMeters: radius, sort: sort, priceMax: priceMax, openNow: openNow, limit: limit)
        )
    }

    private static func hit(_ name: String, dLat: Double, id: String? = nil) -> LocalSearchHit {
        LocalSearchHit(
            name: name,
            coordinate: GeoPoint(latitude: TestValues.origin.latitude + dLat, longitude: TestValues.origin.longitude),
            address: "1 Test St", website: nil, placeID: id
        )
    }

    @Test func itWalksTheLadderUntilARungHasEnough() async throws {
        let asked = AskedLog()
        let local = StubLocalSearch { text in
            asked.append(text)
            switch text {
            case "halal pho": return [Self.hit("One", dLat: 0.001, id: "a")]
            case "halal beef noodle soup": return (1...3).map { Self.hit("Soup \($0)", dLat: 0.001 * Double($0), id: "s\($0)") }
            default: return []
            }
        }
        let result = try await AppleSearchProvider(local: local).search(query())
        #expect(asked.values == ["halal pho", "halal beef noodle soup"])
        #expect(result.rung == 1)
        #expect(result.matchedTerm == "beef noodle soup")
        #expect(result.places.count == 3)
        #expect(result.places.allSatisfy { $0.source == .apple && $0.rating == nil && $0.priceLevel == nil })
        #expect(result.attribution == nil)
    }

    @Test func withNoRungFullEnoughTheFullestWins() async throws {
        let local = StubLocalSearch { text in
            text == "halal vietnamese" ? [Self.hit("A", dLat: 0.001, id: "a"), Self.hit("B", dLat: 0.002, id: "b")] : []
        }
        let result = try await AppleSearchProvider(local: local).search(query())
        #expect(result.rung == 2)
        #expect(result.places.count == 2)
    }

    @Test func farHitsAreDroppedAndDistanceSortWorks() async throws {
        let local = StubLocalSearch { _ in
            [Self.hit("Far", dLat: 0.5, id: "far"), Self.hit("Mid", dLat: 0.01, id: "mid"), Self.hit("Near", dLat: 0.001, id: "near")]
        }
        let result = try await AppleSearchProvider(local: local).search(query(sort: .distance))
        #expect(result.places.map(\.name) == ["Near", "Mid"])
        let near = try #require(result.places.first?.distanceMeters)
        #expect(abs(near - 111) < 2)
    }

    @Test func aHitWithoutAPlaceIDCannotBeSaved() async throws {
        let local = StubLocalSearch { _ in
            [Self.hit("Kept", dLat: 0.001, id: "I1"), Self.hit("Loose", dLat: 0.002), Self.hit("Also", dLat: 0.003, id: "I2")]
        }
        let result = try await AppleSearchProvider(local: local).search(query())
        #expect(result.places.map { $0.savableRef != nil } == [true, false, true])
    }

    /// `AppleSearchProvider.ref` force-tries the synthetic `PlaceRef`; this
    /// holds that it cannot throw, even for a name with nothing in it.
    @Test func aSyntheticIDIsNeverBlank() {
        for name in ["", " ", " \u{3000}"] {
            let ref = AppleSearchProvider.ref(placeID: nil, name: name, at: TestValues.origin)
            #expect(ref.isSynthetic)
        }
    }

    /// A place ID that is only spaces counts as none: the place still shows,
    /// under a synthetic ID, and cannot be saved.
    @Test func aBlankPlaceIDCountsAsNone() async throws {
        let local = StubLocalSearch { _ in [Self.hit("Blank", dLat: 0.001, id: " \u{3000}")] }
        let result = try await AppleSearchProvider(local: local).search(query())
        let place = try #require(result.places.first)
        #expect(place.savableRef == nil)
        #expect(place.ref.isSynthetic)
    }

    @Test func aHitWithABlankNameIsDropped() async throws {
        let local = StubLocalSearch { _ in
            [Self.hit(" \u{3000}", dLat: 0.001, id: "I1"), Self.hit("Kept", dLat: 0.002, id: "I2")]
        }
        let result = try await AppleSearchProvider(local: local).search(query())
        #expect(result.places.map(\.name) == ["Kept"])
    }

    @Test func priceAndHoursComeBackUnapplied() async throws {
        let local = StubLocalSearch { _ in (1...3).map { Self.hit("P\($0)", dLat: 0.001, id: "p\($0)") } }
        let result = try await AppleSearchProvider(local: local).search(query(priceMax: 2, openNow: true))
        #expect(result.unappliedRefinements == [.cheaper, .openNow])
    }

    @Test func dietWordsComeBackUnappliedWithOrWithoutPlaces() async throws {
        // Apple ranks by the words in the text; it filters by none of them.
        let found = StubLocalSearch { _ in (1...3).map { Self.hit("P\($0)", dLat: 0.001, id: "p\($0)") } }
        let result = try await AppleSearchProvider(local: found).search(query())
        #expect(result.unappliedQualifiers == ["halal"])

        let none = try await AppleSearchProvider(local: StubLocalSearch { _ in [] }).search(query())
        #expect(none.unappliedQualifiers == ["halal"])
    }

    static let mapKitErrors: [(@Sendable () -> any Error, ProviderFailure?)] = [
        // No network: MapKit wraps the URL error.
        ({ MKError(.serverFailure, userInfo: [NSUnderlyingErrorKey: URLError(.notConnectedToInternet)]) }, .offline),
        ({ MKError(.unknown, userInfo: [NSUnderlyingErrorKey: URLError(.timedOut)]) }, .timeout),
        ({ URLError(.notConnectedToInternet) }, .offline),
        ({ MKError(.serverFailure) }, .unavailable),
        ({ MKError(.loadingThrottled) }, .rateLimited),
        // Found nothing on any rung: an empty answer, not a failure.
        ({ MKError(.placemarkNotFound) }, nil),
    ]

    @Test(arguments: mapKitErrors.indices)
    func mapKitsOwnErrorsMapToTheirKind(_ index: Int) async throws {
        let (error, expected) = Self.mapKitErrors[index]
        let local = StubLocalSearch { _ in throw error() }
        if let expected {
            await #expect(throws: expected) { try await AppleSearchProvider(local: local).search(query()) }
        } else {
            let result = try await AppleSearchProvider(local: local).search(query())
            #expect(result.places.isEmpty)
        }
    }

    @Test func aFailureOnTheFirstRungIsAFailure() async {
        let local = StubLocalSearch { _ in throw ProviderFailure.offline }
        await #expect(throws: ProviderFailure.offline) {
            try await AppleSearchProvider(local: local).search(query())
        }
    }

    @Test func aFailureAfterPlacesWereFoundKeepsThem() async throws {
        let local = StubLocalSearch { text in
            if text == "halal pho" { return [Self.hit("One", dLat: 0.001, id: "a")] }
            throw ProviderFailure.rateLimited
        }
        let result = try await AppleSearchProvider(local: local).search(query())
        #expect(result.places.count == 1)
        #expect(result.rung == 0)
    }

    @Test func aCancelAfterPlacesWereFoundIsStillACancel() async {
        let local = StubLocalSearch { text in
            if text == "halal pho" { return [Self.hit("One", dLat: 0.001, id: "a")] }
            throw URLError(.cancelled)
        }
        await #expect(throws: CancellationError.self) {
            try await AppleSearchProvider(local: local).search(query())
        }
    }
}

/// A thread-safe list for stubs to write into.
final class AskedLog: Sendable {
    private let log = Mutex<[String]>([])
    func append(_ value: String) { log.withLock { $0.append(value) } }
    var values: [String] { log.withLock { $0 } }
}
