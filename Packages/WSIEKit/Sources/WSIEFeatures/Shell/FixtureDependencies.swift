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

    /// The bundled catalogue and its engine, built once for every fixture:
    /// an engine takes about a quarter second to build (debug), and one per
    /// fixture held the main actor so long, with the tests side by side,
    /// that a test waiting there for another task ran past `Wait.deadline`.
    static let bundled = Result {
        let catalogue = try Catalogue.bundled()
        return (catalogue: catalogue, engine: Engine(catalogue: catalogue))
    }

    /// nil: the bundled catalogue.
    var catalogue: Catalogue?
    var seed: UInt64 = 1
    /// False: search and `placeLookup` ask Apple alone, as with the Yelp
    /// switch off (docs/app-spec.md, 2.1).
    var asksYelp = true
    var yelp = FixtureProvider.yelp()
    var apple = FixtureProvider.apple()
    var location = FixedLocationService(authorization: .authorized)
    var geocoder = FixedGeocoder()
    var reachability = FixedReachability(online: true)
    let directions = RecordingURLOpener()
    let telemetry = RecordingTelemetry()
    /// Apple's map only where the fixture's row in docs/app-spec.md, 4.2
    /// says so.
    var map = MapSurface.plain
    var placeLookup = FixturePlaceLookup()
    /// The first-launch card answered (D11), so Decide behind every sheet
    /// and cover shows its plain home; `decide-first-launch` turns it off.
    var introDone = true
}

extension FeatureDependencies {
    /// Dependencies built from fakes, with an empty store in memory. No
    /// network, no GPS, no system clock.
    static func fixture(_ parts: FixtureParts = FixtureParts()) throws -> FeatureDependencies {
        let (catalogue, engine) = try parts.catalogue.map { ($0, Engine(catalogue: $0)) }
            ?? FixtureParts.bundled.get()
        let clock = WallClock.fixed(FixtureParts.now)
        let installId = FixtureParts.installId
        let store = try DataStore.inMemory(clock: clock, config: engine.config, makeInstallId: { installId })
        if parts.introDone { try store.settings.setIntroDone() }
        let places = RestaurantSearchCoordinator(
            providers: parts.asksYelp ? [parts.yelp, parts.apple] : [parts.apple],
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
            placeLookup: parts.asksYelp ? parts.placeLookup : parts.placeLookup.asking([.apple]),
            location: parts.location,
            directions: parts.directions,
            map: parts.map,
            telemetry: parts.telemetry,
            clock: clock,
            timeZone: FixtureParts.timeZone,
            seed: { seed }
        )
    }
}
#endif
