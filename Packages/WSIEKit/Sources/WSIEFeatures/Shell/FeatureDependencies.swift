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
    /// For `authorization()` and `requestAuthorization()`; the coordinator
    /// reads the fix itself.
    let location: any LocationProviding
    let directions: any DirectionsOpening
    let telemetry: any TelemetryRecording
    // G3: `placeLookup: any PlaceLookup` joins here when services PR 2a
    // lands the protocol (docs/app-spec.md, 6.3).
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
        location: any LocationProviding,
        directions: any DirectionsOpening,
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
        self.location = location
        self.directions = directions
        self.telemetry = telemetry
        self.clock = clock
        self.timeZone = timeZone
        self.seed = seed
    }

    /// The same dependencies with the two parts that hold the install id
    /// (steps 9 and 10 of docs/app-spec.md 2.1) replaced. The composition
    /// root calls it after a wipe; the fields stay internal, so the root
    /// never reads what it hands the features.
    public func replacingInstallBound(
        places: RestaurantSearchCoordinator,
        telemetry: any TelemetryRecording
    ) -> FeatureDependencies {
        FeatureDependencies(
            catalogue: catalogue, engine: engine, store: store, knownDishIDs: knownDishIDs,
            places: places, location: location, directions: directions, telemetry: telemetry,
            clock: clock, timeZone: timeZone, seed: seed)
    }
}

/// What Settings may ask of the composition root (docs/app-spec.md, 3.2).
struct ShellHooks {
    /// Call after `DataStore.deleteEverything()`: the install id changed,
    /// so everything that holds it is built again.
    let rebuildAfterWipe: () -> Void
}
