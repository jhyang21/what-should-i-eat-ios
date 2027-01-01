import Foundation
import Synchronization
import WSIEData

/// Recorded places, for tests and the UI tour. Never reaches the network.
///
/// Every name, ID and address here is synthetic. No real Yelp content is
/// stored in this repo.
public final class FixtureProvider: RestaurantProvider {
    public enum Outcome: Sendable {
        /// These places, matched on `rung` of the ladder.
        case places([Place], rung: Int)
        /// Every rung empty.
        case empty
        case failure(ProviderFailure)
        /// No answer until the task is cancelled, then `CancellationError`:
        /// holds the loading state for the tour (`nearby-loading`).
        case waitsUntilCancelled
    }

    public let source: PlaceSource
    private let outcome: Outcome
    public let supportedRefinements: Set<PlaceRefinement>
    private let unappliedQualifiers: @Sendable (ProviderQuery) -> [String]
    private let attribution: Attribution?
    private let log = Mutex<[ProviderQuery]>([])

    /// - Parameters:
    ///   - supportedRefinements: any other refinement filters nothing. By
    ///     default it applies them all.
    ///   - unappliedQualifiers: the diet words it leaves unapplied for a
    ///     query, cut to what the query asked for. By default none.
    public init(
        source: PlaceSource,
        outcome: Outcome,
        supportedRefinements: Set<PlaceRefinement> = Set(PlaceRefinement.allCases),
        unappliedQualifiers: @escaping @Sendable (ProviderQuery) -> [String] = { _ in [] },
        attribution: Attribution? = nil
    ) {
        self.source = source
        self.outcome = outcome
        self.supportedRefinements = supportedRefinements
        self.unappliedQualifiers = unappliedQualifiers
        self.attribution = attribution
    }

    /// The recorded Yelp set, with Yelp's credit line; it leaves unapplied
    /// what `YelpEdgeProvider` does.
    public static func yelp(_ outcome: Outcome = .places(PlaceFixtures.yelp, rung: 0)) -> FixtureProvider {
        FixtureProvider(source: .yelp, outcome: outcome,
                        unappliedQualifiers: { YelpEdgeProvider.unappliedQualifiers($0) }, attribution: .yelpDefault)
    }

    /// The recorded Apple set; it supports and leaves unapplied what
    /// `AppleSearchProvider` does.
    public static func apple(_ outcome: Outcome = .places(PlaceFixtures.apple, rung: 0)) -> FixtureProvider {
        FixtureProvider(source: .apple, outcome: outcome, supportedRefinements: AppleSearchProvider.refinements,
                        unappliedQualifiers: { AppleSearchProvider.unappliedQualifiers($0) })
    }

    /// Every query this provider was asked, in order.
    public var queries: [ProviderQuery] { log.withLock { $0 } }

    public func search(_ query: ProviderQuery) async throws -> ProviderResult {
        log.withLock { $0.append(query) }
        try Task.checkCancellation()
        let filters = query.filters
        // A real provider can leave unapplied only what the query asked for.
        let qualifiers = unappliedQualifiers(query).filter { query.search.qualifiers.contains($0) }
        let none = ProviderResult(places: [], matchedTerm: nil, rung: nil, attribution: attribution,
                                  unappliedQualifiers: qualifiers)

        switch outcome {
        case .failure(let failure):
            throw failure
        case .empty:
            return none
        case .waitsUntilCancelled:
            // Cancelling wakes `Task.sleep` at once and it throws, so the 60
            // seconds is only how often the loop wakes, never when the search
            // ends; any length gives the same behaviour.
            while true {
                try await Task.sleep(for: .seconds(60))
            }
        case .places(let recorded, let recordedRung):
            var places = recorded
            if let cap = filters.priceMax, supportedRefinements.contains(.cheaper) {
                places = places.filter { ($0.priceLevel ?? 1) <= cap }
            }
            if filters.openNow, supportedRefinements.contains(.openNow) {
                places = places.filter { $0.isClosedNow != true }
            }
            if filters.sort == .distance {
                places.sort { ($0.distanceMeters ?? .infinity) < ($1.distanceMeters ?? .infinity) }
            }
            places = Array(places.prefix(filters.limit))
            let ladder = query.search.ladder
            guard !places.isEmpty, !ladder.isEmpty else { return none }
            let rung = min(max(recordedRung, 0), ladder.count - 1)
            return ProviderResult(
                places: places,
                matchedTerm: ladder[rung],
                rung: rung,
                attribution: attribution,
                unappliedQualifiers: qualifiers
            )
        }
    }
}

/// Synthetic places around a fixed point in San Francisco.
public enum PlaceFixtures {
    public static let origin = GeoPoint(latitude: 37.78373, longitude: -122.41721)

    /// The three places `wsie_nearby` returns for its own Yelp test fixture
    /// (`fixtures/yelp_search_pho.json`; the permanently closed one is
    /// dropped there).
    public static let yelp: [Place] = yelpEntries.compactMap { $0 }
    /// The first two have Apple place IDs; the third has none, so it
    /// shows under a synthetic ID and cannot be saved.
    public static let apple: [Place] = [
        applePlace(id: "I0000000000000A01", name: "Sample Noodle House", distance: 380, lat: 37.78440, lng: -122.41580,
                   address: "10 Example St"),
        applePlace(id: "I0000000000000A02", name: "Fixture Pho Bar", distance: 720, lat: 37.78100, lng: -122.41200,
                   address: "20 Sample Ave"),
        applePlace(id: nil, name: "Test Street Cafe", distance: 990, lat: 37.79050, lng: -122.41900,
                   address: "30 Test Blvd"),
    ]

    /// What the App Store shots show (`docs/store/screenshot-plan.md`,
    /// Names): made-up names and streets, each searched for online and
    /// matching no real place.
    public static let storeApple: [Place] = [
        applePlace(id: "I0000000000000B01", name: "Lanternfield Noodles", distance: 380, lat: 37.78440, lng: -122.41580,
                   address: "214 Marrowbell St"),
        applePlace(id: "I0000000000000B02", name: "Ninth Kettle Noodle Bar", distance: 720, lat: 37.78100, lng: -122.41200,
                   address: "88 Quillfern St"),
        applePlace(id: "I0000000000000B03", name: "Tin Magpie Kitchen", distance: 990, lat: 37.79050, lng: -122.41900,
                   address: "1460 Osierway St"),
    ]

    /// Every place a fixture lookup can find.
    static let all: [Place] = yelp + apple + storeApple

    /// Nil for an entry `PlaceRef` refuses; `fixturesKeepEveryEntry` fails
    /// if any is.
    static let yelpEntries: [Place?] = [
        yelpPlace(
            id: "synthPho0000000000001a", name: "Pho Synthetic One", rating: 4.5, reviews: 812, price: 2,
            distance: 413, lat: 37.78412, lng: -122.41893, address: "100 Example St, San Francisco, CA 94102",
            categories: ["Vietnamese", "Noodles"], closed: false
        ),
        yelpPlace(
            id: "synthPho0000000000002b", name: "Synthetic Noodle House", rating: 4.0, reviews: 233, price: 1,
            distance: 890, lat: 37.78201, lng: -122.41511, address: "250 Sample Ave, San Francisco, CA 94103",
            categories: ["Vietnamese"], closed: true
        ),
        yelpPlace(
            id: "synthPho0000000000004d", name: "Synthetic Bánh Mì & Phở", rating: 4.0, reviews: 61, price: nil,
            distance: 1_534, lat: 37.7861, lng: -122.4102, address: "7 Placeholder Plz, San Francisco, CA 94108",
            categories: ["Vietnamese", "Sandwiches"], closed: nil
        ),
    ]

    private static func yelpPlace(
        id: String, name: String, rating: Double, reviews: Int, price: Int?, distance: Double,
        lat: Double, lng: Double, address: String, categories: [String], closed: Bool?
    ) -> Place? {
        guard let ref = try? PlaceRef(source: .yelp, id: id) else { return nil }
        return Place(
            ref: ref,
            name: name,
            distanceMeters: distance,
            coordinate: GeoPoint(latitude: lat, longitude: lng),
            address: address,
            rating: rating,
            reviewCount: reviews,
            priceLevel: price,
            categories: categories,
            link: URL(string: "https://www.yelp.com/biz/\(id)"),
            isClosedNow: closed
        )
    }

    private static func applePlace(
        id: String?, name: String, distance: Double, lat: Double, lng: Double, address: String
    ) -> Place {
        let point = GeoPoint(latitude: lat, longitude: lng)
        return Place(
            ref: AppleSearchProvider.ref(placeID: id, name: name, at: point),
            name: name,
            distanceMeters: distance,
            coordinate: point,
            address: address
        )
    }
}
