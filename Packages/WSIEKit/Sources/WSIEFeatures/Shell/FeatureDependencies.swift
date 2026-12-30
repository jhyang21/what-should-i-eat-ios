import DishCatalogue
import DishEngine
import Foundation
import WSIEData
import WSIEServices

/// Everything the features use from the layers below, as one value
/// (docs/app-spec.md, 2.1). `AppEnvironment.live()` builds it from live
/// objects; `FeatureDependencies.fixture(_:)` builds it from fakes, so a
/// fixture needs no App target.
public struct FeatureDependencies {
    let catalogue: Catalogue
    let engine: Engine
    let store: DataStore
    /// Dish ids reach telemetry only through `knownDishIDs.id(_:)`.
    let knownDishIDs: KnownDishIDs
    let places: RestaurantSearchCoordinator
    /// Whether this build may ask Yelp (docs/app-spec.md, 2.1, "The Yelp
    /// switch"). Read from the list that search asks, so copy that names
    /// or credits Yelp cannot differ from what the app does.
    var asksYelp: Bool { places.sources.contains(.yelp) }
    /// Finds a saved meal's place again by its ref (D9). Install-bound:
    /// PR 2b's Yelp lookup holds the install id.
    let placeLookup: any PlaceLookup
    /// For `authorization()` and `requestAuthorization()`; the coordinator
    /// reads the fix itself.
    let location: any LocationProviding
    let directions: any DirectionsOpening
    /// What Nearby draws its pins on. No default: the app names Apple's map,
    /// a fixture the plain one.
    let map: MapSurface
    let telemetry: any TelemetryRecording
    /// The store's clock. Features never call `Date()`.
    let clock: WallClock
    let timeZone: TimeZone
    /// A fresh engine seed. Live: the system generator; fixtures: fixed.
    let seed: () -> UInt64

    public init(
        catalogue: Catalogue,
        engine: Engine,
        store: DataStore,
        knownDishIDs: KnownDishIDs,
        places: RestaurantSearchCoordinator,
        placeLookup: any PlaceLookup,
        location: any LocationProviding,
        directions: any DirectionsOpening,
        map: MapSurface,
        telemetry: any TelemetryRecording,
        clock: WallClock,
        timeZone: TimeZone,
        seed: @escaping () -> UInt64
    ) {
        self.catalogue = catalogue
        self.engine = engine
        self.store = store
        self.knownDishIDs = knownDishIDs
        self.places = places
        self.placeLookup = placeLookup
        self.location = location
        self.directions = directions
        self.map = map
        self.telemetry = telemetry
        self.clock = clock
        self.timeZone = timeZone
        self.seed = seed
    }

    /// The same dependencies with the parts that hold the install id
    /// replaced: step 8's place lookup, and steps 9 and 10
    /// (docs/app-spec.md, 2.1). The composition root calls it after a wipe;
    /// the fields stay internal, so the root never reads what it hands the
    /// features.
    public func replacingInstallBound(
        places: RestaurantSearchCoordinator,
        placeLookup: any PlaceLookup,
        telemetry: any TelemetryRecording
    ) -> FeatureDependencies {
        FeatureDependencies(
            catalogue: catalogue, engine: engine, store: store, knownDishIDs: knownDishIDs,
            places: places, placeLookup: placeLookup, location: location, directions: directions, map: map,
            telemetry: telemetry, clock: clock, timeZone: timeZone, seed: seed)
    }
}

/// What Settings may ask of the shell (docs/app-spec.md, 3.2).
struct ShellHooks {
    /// "Delete everything": sending stops, then the wipe, then the rebuild
    /// of everything that holds the install id. Settings shows each outcome
    /// in its own words.
    let deleteEverything: @MainActor () async -> WipeOutcome
    /// The data-sharing switch, the only way a feature changes the setting
    /// (`check_feature_rules`): it writes the setting and turns the live
    /// telemetry client with it; off drops every event not yet sent. Off
    /// always holds: if the write fails, the shell keeps "off" outside the
    /// store and the call returns. On throws when the write fails, and
    /// sending stays off (docs/app-spec.md, 2.1).
    let setTelemetryEnabled: @MainActor (Bool) async throws -> Void
    /// Data sharing as Settings shows it, the only way a feature reads the
    /// setting (`check_feature_rules`): off while an "off" waits for the
    /// store.
    let telemetryEnabled: @MainActor () -> Bool
}

/// How "Delete everything" ended (docs/app-spec.md, 3.2).
nonisolated enum WipeOutcome: Equatable, Sendable {
    /// Everything deleted; the app runs on the new install id.
    case deleted
    /// The wipe threw inside its one transaction, so nothing was removed.
    /// Settings says so; sending resumes and the app goes on as before.
    case nothingRemoved
    /// Everything deleted, but the rebuild threw. The shell closes every
    /// sheet and shows only the restart screen (`AppShell.restartNeeded`);
    /// telemetry stays off.
    case deletedRestartNeeded
}
