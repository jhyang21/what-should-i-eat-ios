#if DEBUG
import DishCatalogue
import DishEngine
import Foundation
import WSIEData
import WSIEServices

/// The fakes a fixture starts from (docs/app-spec.md, 4.1). A fixture
/// changes only what its row of 4.2 names, then keeps the parts it wants
/// to read back (the queries a provider saw, the events telemetry got).
struct FixtureParts {
    /// Tuesday 15 December 2026, 12:30 in New York: a weekday lunch, so the
    /// engine's meal slot and the reasons match every fixture's screenshot.
    /// Owner: app shell; changes only with every fixture's screenshot.
    static let now: Date = {
        guard let date = try? Date("2026-12-15T12:30:00-05:00", strategy: .iso8601) else {
            preconditionFailure("fixture date does not parse")
        }
        return date
    }()

    static let timeZone: TimeZone = {
        guard let zone = TimeZone(identifier: "America/New_York") else { preconditionFailure("no New York zone") }
        return zone
    }()

    /// A lowercase UUID, the shape the data layer mints and `InstallID`
    /// accepts.
    static let installId = "00000000-0000-4000-8000-000000000001"

    /// nil: the bundled catalogue.
    var catalogue: Catalogue?
    var seed: UInt64 = 1
    var yelp = FixtureProvider.yelp()
    var apple = FixtureProvider.apple()
    var location = FixedLocationService(authorization: .authorized)
    var geocoder = FixedGeocoder()
    var reachability = FixedReachability(online: true)
    let directions = RecordingURLOpener()
    let telemetry = RecordingTelemetry()
    var placeLookup = FixturePlaceLookup()
    /// The first-launch card answered (D11), so Decide behind every sheet
    /// and cover shows its plain home; `decide-first-launch` turns it off.
    var introDone = true
}

extension FeatureDependencies {
    /// The bundled catalogue and the engine over it, decoded and indexed
    /// once a process: neither changes, and most fixtures and tests want
    /// this pair.
    private static let bundled = Result {
        let catalogue = try Catalogue.bundled()
        return (catalogue, Engine(catalogue: catalogue))
    }

    /// Dependencies built from fakes, with an empty store in memory. No
    /// network, no GPS, no system clock.
    static func fixture(_ parts: FixtureParts = FixtureParts()) throws -> FeatureDependencies {
        let (catalogue, engine) = try parts.catalogue.map { ($0, Engine(catalogue: $0)) } ?? bundled.get()
        let clock = WallClock.fixed(FixtureParts.now)
        let installId = FixtureParts.installId
        let store = try DataStore.inMemory(clock: clock, config: engine.config, makeInstallId: { installId })
        if parts.introDone { try store.settings.setIntroDone() }
        let places = RestaurantSearchCoordinator(
            providers: [parts.yelp, parts.apple],
            location: parts.location,
            geocoder: parts.geocoder,
            reachability: parts.reachability,
            cache: PlaceCache(),
            activity: SearchActivity()
        )
        let seed = parts.seed
        return FeatureDependencies(
            catalogue: catalogue,
            engine: engine,
            store: store,
            knownDishIDs: KnownDishIDs(catalogue.dishes.map(\.id)),
            places: places,
            placeLookup: parts.placeLookup,
            location: parts.location,
            directions: parts.directions,
            telemetry: parts.telemetry,
            clock: clock,
            timeZone: FixtureParts.timeZone,
            seed: { seed }
        )
    }
}
#endif
